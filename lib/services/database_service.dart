import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:hive_ce_flutter/hive_flutter.dart';

import '../models/activity.dart';
import '../models/activity_summary.dart';
import '../models/challenge.dart';
import '../models/gear.dart';

/// Local persistence, backed by Hive CE. No cloud, no accounts.
///
/// Records are stored as JSON strings rather than Hive type adapters:
/// - no codegen / adapter registration to maintain,
/// - the on-disk format IS the export format, so export/import is a
///   straight dump/load with zero mapping code.
///
/// Two-box layout for activities:
/// - [_activities] is a *lazy* box holding full activities including GPS
///   tracks. Values stay on disk until explicitly read.
/// - [_index] is a regular (in-memory) box of [ActivitySummary] records.
///   All list/stats/challenge queries run against this, so scanning years of
///   history never touches track-point data.
class DatabaseService {
  DatabaseService._();

  static final DatabaseService instance = DatabaseService._();

  static const _activitiesBoxName = 'activities';
  static const _indexBoxName = 'activity_index';
  static const _challengesBoxName = 'challenges';
  static const _gearBoxName = 'gear';
  static const _settingsBoxName = 'settings';
  static const _draftBoxName = 'draft';
  static const _draftKey = 'current';

  /// Bumped when the export schema changes; import can migrate on it.
  /// v2: activities may hold a `gearIds` list. Records not saved since v1 still
  /// carry a single `gearId`; see [gearIdsFromJson].
  /// v3: `indoor` activities, whose distance isn't derived from a track.
  static const exportSchemaVersion = 3;

  late LazyBox<String> _activities;
  late Box<String> _index;
  late Box<String> _challenges;
  late Box<String> _gear;
  late Box<String> _settings;
  late Box<String> _draft;

  bool _initialized = false;

  /// Call once before runApp.
  Future<void> init() async {
    if (_initialized) return;
    await Hive.initFlutter();
    _activities = await Hive.openLazyBox<String>(_activitiesBoxName);
    _index = await Hive.openBox<String>(_indexBoxName);
    _challenges = await Hive.openBox<String>(_challengesBoxName);
    _gear = await Hive.openBox<String>(_gearBoxName);
    _settings = await Hive.openBox<String>(_settingsBoxName);
    _draft = await Hive.openBox<String>(
      _draftBoxName,
      // Rewritten every few seconds while recording, and Hive only appends:
      // compact early so a long workout doesn't pile up stale copies.
      compactionStrategy: (_, deletedEntries) => deletedEntries > 10,
    );
    _seedDefaultChallenges();
    await _repairIndex();
    _initialized = true;
  }

  /// The two activity boxes are written one after the other, so a crash in
  /// between leaves an activity without a summary (or the reverse).
  Future<void> _repairIndex() async {
    for (final key in _activities.keys.toList()) {
      if (_index.containsKey(key)) continue;
      final activity = await getActivity(key as String);
      if (activity == null) continue;
      await _index.put(key, jsonEncode(activity.toSummary().toJson()));
    }
    await _index.deleteAll(
      _index.keys.where((key) => !_activities.containsKey(key)).toList(),
    );
  }

  // ---------------------------------------------------------------- activities

  /// Notifies on every summary or challenge write or delete, i.e. any save,
  /// edit, delete or import. One shared instance so listeners can detach.
  late final Listenable dataChanged =
      Listenable.merge([_index.listenable(), _challenges.listenable()]);

  /// Persists the full activity and refreshes its summary in the index.
  Future<void> saveActivity(Activity activity) async {
    activity.recalculateStats();
    await _activities.put(activity.id, jsonEncode(activity.toJson()));
    await _index.put(activity.id, jsonEncode(activity.toSummary().toJson()));
  }

  /// Loads one full activity (with GPS track) from disk.
  Future<Activity?> getActivity(String id) async {
    final raw = await _activities.get(id);
    if (raw == null) return null;
    return Activity.fromJson(jsonDecode(raw) as Map<String, dynamic>);
  }

  Future<void> deleteActivity(String id) async {
    await _activities.delete(id);
    await _index.delete(id);
  }

  // --------------------------------------------------------- recording in progress

  /// Snapshots the recording in progress so it survives the app being killed.
  ///
  /// An outdoor recording stops when the app does, so anything still open is
  /// closed as of now. An indoor one is only a start time: it is stored open
  /// and [loadDraft] returns it unfinished, ready to be continued.
  Future<void> saveDraft(Activity activity) {
    final json = activity.toJson();
    if (!activity.indoor) {
      final now = DateTime.now().toUtc().millisecondsSinceEpoch;
      json['endTime'] ??= now;
      for (final segment in json['segments'] as List<Map<String, dynamic>>) {
        segment['end'] ??= now;
      }
    }
    return _draft.put(_draftKey, jsonEncode(json));
  }

  Future<void> clearDraft() => _draft.delete(_draftKey);

  /// The recording that was interrupted by the app being killed, if any.
  Activity? loadDraft() {
    final raw = _draft.get(_draftKey);
    if (raw == null) return null;
    return Activity.fromJson(jsonDecode(raw) as Map<String, dynamic>)
      ..recalculateStats();
  }

  /// All summaries, newest first.
  List<ActivitySummary> get allSummaries {
    final summaries = _index.values
        .map((raw) =>
            ActivitySummary.fromJson(jsonDecode(raw) as Map<String, dynamic>))
        .toList();
    summaries.sort((a, b) => b.startTime.compareTo(a.startTime));
    return summaries;
  }

  /// Summaries with startTime in [start, end), newest first. This is the
  /// workhorse for the stats tab's month/year pagination and for challenge
  /// progress.
  List<ActivitySummary> summariesInRange(DateTime start, DateTime end) =>
      allSummaries
          .where((s) =>
              !s.startTime.toLocal().isBefore(start) &&
              s.startTime.toLocal().isBefore(end))
          .toList();

  List<ActivitySummary> summariesForMonth(int year, int month) =>
      summariesInRange(DateTime(year, month), DateTime(year, month + 1));

  List<ActivitySummary> summariesForYear(int year) =>
      summariesInRange(DateTime(year), DateTime(year + 1));

  // ---------------------------------------------------------------- challenges

  List<Challenge> get challenges => _challenges.values
      .map((raw) => Challenge.fromJson(jsonDecode(raw) as Map<String, dynamic>))
      .toList();

  Future<void> saveChallenge(Challenge challenge) =>
      _challenges.put(challenge.id, jsonEncode(challenge.toJson()));

  /// Built-in defaults are archived instead of deleted so they never get
  /// re-seeded on next launch.
  Future<void> deleteChallenge(Challenge challenge) async {
    if (challenge.isCustom) {
      await _challenges.delete(challenge.id);
    } else {
      challenge.archived = true;
      await saveChallenge(challenge);
    }
  }

  void _seedDefaultChallenges() {
    for (final challenge in Challenge.defaults()) {
      if (!_challenges.containsKey(challenge.id)) {
        _challenges.put(challenge.id, jsonEncode(challenge.toJson()));
      }
    }
  }

  // ---------------------------------------------------------------------- gear

  /// All gear, alphabetically.
  List<Gear> get allGear => _gear.values
      .map((raw) => Gear.fromJson(jsonDecode(raw) as Map<String, dynamic>))
      .toList()
    ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

  Future<void> saveGear(Gear gear) =>
      _gear.put(gear.id, jsonEncode(gear.toJson()));

  Future<void> deleteGear(String id) => _gear.delete(id);

  // ------------------------------------------------------------------ settings

  bool get healthSyncEnabled => _settings.get('healthSync') == 'true';

  Future<void> setHealthSyncEnabled(bool value) =>
      _settings.put('healthSync', value.toString());

  /// On unless switched off.
  bool get autoPauseEnabled => _settings.get('autoPause') != 'false';

  Future<void> setAutoPauseEnabled(bool value) =>
      _settings.put('autoPause', value.toString());

  // ------------------------------------------------------------- export/import

  /// Serializes the entire database into one JSON-encodable map.
  Future<Map<String, dynamic>> exportData() async {
    final activities = <Map<String, dynamic>>[];
    for (final key in _activities.keys) {
      final raw = await _activities.get(key);
      if (raw != null) {
        activities.add(jsonDecode(raw) as Map<String, dynamic>);
      }
    }
    return {
      'schemaVersion': exportSchemaVersion,
      'exportedAt': DateTime.now().toUtc().toIso8601String(),
      'activities': activities,
      'challenges': challenges.map((c) => c.toJson()).toList(),
      'gear': allGear.map((g) => g.toJson()).toList(),
    };
  }

  /// Merges an export back in. Records win by id (imported data overwrites
  /// local records with the same id, everything else is untouched), so
  /// importing the same file twice is harmless.
  ///
  /// Everything is parsed before anything is written, so a damaged file
  /// throws [FormatException] and leaves the database as it was.
  Future<ImportResult> importData(Map<String, dynamic> data) async {
    if (!data.containsKey('activities') &&
        !data.containsKey('challenges') &&
        !data.containsKey('gear')) {
      throw const FormatException('Not a CoreFit export file.');
    }

    final List<Activity> activities;
    final List<Challenge> challenges;
    final List<Gear> gear;
    try {
      final version = data['schemaVersion'] as int? ?? 1;
      if (version > exportSchemaVersion) {
        throw FormatException(
          'Export schema v$version is newer than this app supports '
          '(v$exportSchemaVersion).',
        );
      }
      activities = _parseAll(data['activities'], Activity.fromJson);
      challenges = _parseAll(data['challenges'], Challenge.fromJson);
      gear = _parseAll(data['gear'], Gear.fromJson);
      // Missing fields surface as a TypeError, unknown enum names as an
      // ArgumentError. Both mean the same thing here: the file is damaged.
    } on Error {
      throw const FormatException('The file is damaged or incomplete.');
    }

    // Gear and challenges first: activity writes are what make the open tabs
    // rebuild, and by then everything they refer to should exist.
    for (final item in gear) {
      await saveGear(item);
    }
    for (final challenge in challenges) {
      await saveChallenge(challenge);
    }
    for (final activity in activities) {
      await saveActivity(activity);
    }

    return ImportResult(
      activities: activities.length,
      challenges: challenges.length,
      gear: gear.length,
    );
  }

  static List<T> _parseAll<T>(
    Object? entries,
    T Function(Map<String, dynamic>) fromJson,
  ) =>
      [
        for (final entry in entries as List<dynamic>? ?? [])
          fromJson(Map<String, dynamic>.from(entry as Map)),
      ];
}

class ImportResult {
  const ImportResult({
    required this.activities,
    required this.challenges,
    required this.gear,
  });

  final int activities;
  final int challenges;
  final int gear;
}
