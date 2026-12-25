import 'package:corefit/models/activity.dart';
import 'package:corefit/models/activity_segment.dart';
import 'package:corefit/models/activity_type.dart';
import 'package:corefit/models/challenge.dart';
import 'package:corefit/services/database_service.dart';
import 'package:flutter_test/flutter_test.dart';

import 'test_env.dart';

void main() {
  final db = DatabaseService.instance;
  final start = DateTime.utc(2026, 7, 11, 8);

  Activity activity(String id, {DateTime? end}) => Activity(
        id: id,
        type: ActivityType.walking,
        startTime: start,
        endTime: end,
        segments: [ActivitySegment(startTime: start, endTime: end)],
      );

  setUpAll(initTestDatabase);

  test('a draft of a running recording loads back as a finished one', () async {
    await db.saveDraft(activity('draft'));
    final draft = db.loadDraft()!;
    expect(draft.isFinished, isTrue);
    expect(draft.segments.single.isActive, isFalse);
    expect(draft.movingTimeSeconds, draft.elapsedTimeSeconds);

    await db.clearDraft();
    expect(db.loadDraft(), isNull);
  });

  test('a damaged import changes nothing', () async {
    final good = activity('good', end: start.add(const Duration(hours: 1)));
    await expectLater(
      db.importData({
        'schemaVersion': 2,
        'activities': [
          good.toJson(),
          {'id': 'bad', 'type': 'swimming', 'startTime': 0},
        ],
      }),
      throwsFormatException,
    );
    expect(await db.getActivity('good'), isNull);
  });

  test('unrelated JSON and newer exports are rejected', () {
    expect(db.importData({'hello': 'world'}), throwsFormatException);
    expect(
      db.importData({'schemaVersion': 99, 'activities': <Object>[]}),
      throwsFormatException,
    );
  });

  test('v1 exports import with their single gear item', () async {
    final json = activity('v1', end: start.add(const Duration(hours: 1)))
        .toJson()
      ..['gearId'] = 'boots';
    await db.importData({
      'schemaVersion': 1,
      'activities': [json],
    });
    expect((await db.getActivity('v1'))!.gearIds, ['boots']);
    expect(db.allSummaries.single.gearIds, ['boots']);
    await db.deleteActivity('v1');
  });

  test('export and import round-trip several gear items', () async {
    final hike = activity('multi', end: start.add(const Duration(hours: 1)))
      ..gearIds = ['pack-1', 'pack-2'];
    await db.saveActivity(hike);
    final export = await db.exportData();
    await db.deleteActivity('multi');

    await db.importData(export);
    expect(db.allSummaries.single.gearIds, ['pack-1', 'pack-2']);
    await db.deleteActivity('multi');
  });

  test('challenge writes notify listeners too', () async {
    var notified = 0;
    void listener() => notified++;
    db.dataChanged.addListener(listener);
    await db.saveChallenge(Challenge.defaults().first);
    await pumpEventQueue();
    db.dataChanged.removeListener(listener);
    expect(notified, greaterThan(0));
  });
}
