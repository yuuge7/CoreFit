import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart' hide ActivityType;
import 'package:permission_handler/permission_handler.dart' as ph;
import 'package:uuid/uuid.dart';

import '../models/activity.dart';
import '../models/activity_segment.dart';
import '../models/activity_type.dart';
import '../models/track_point.dart';
import '../utils/geo.dart';
import '../utils/stop_detector.dart';
import 'database_service.dart';

enum TrackingState {
  idle,
  recording,

  /// Paused by the user: GPS is off until they resume.
  paused,

  /// Paused because the user stopped moving. GPS stays on to notice them
  /// leaving, which resumes the recording.
  autoPaused,
}

/// Records one activity at a time from the GPS stream.
///
/// Battery strategy:
/// - Per-activity-type `distanceFilter` (below): no GPS callbacks — and no
///   wakeups — while stationary or between filter steps.
/// - Pausing *cancels* the position stream entirely; GPS is off while paused.
/// - Background recording uses geolocator's Android foreground service
///   (notification while tracking) instead of a separate always-on service —
///   the service exists only for the duration of the recording.
/// - Fixes worse than [_maxAccuracyMeters] are dropped, which also prevents
///   indoor GPS noise from inflating distance.
///
/// Auto-pause: standing still for [StopDetector.stopAfter] ends the segment at
/// the moment the stop began, so forgetting to pause costs nothing. The next
/// segment starts where the user walked off.
///
/// Indoor workouts (treadmill, stationary bike) use only the timer: no GPS, no
/// permissions, no foreground service and no auto-pause. If Android kills the
/// app meanwhile, [restore] picks the timer back up without losing time.
///
/// The recording lives in memory; a draft is written to disk every
/// [_draftIntervalSeconds] and on every state change, so the OS (or a swipe
/// in the recents screen) killing the app doesn't lose the workout.
class TrackingService extends ChangeNotifier {
  TrackingService._();

  static final TrackingService instance = TrackingService._();

  static const _uuid = Uuid();

  /// Horizontal accuracy cutoff — fixes worse than this are ignored.
  static const _maxAccuracyMeters = 35.0;

  static const _draftIntervalSeconds = 15;

  TrackingState _state = TrackingState.idle;
  bool _starting = false;
  Activity? _activity;
  StreamSubscription<Position>? _positionSub;
  Timer? _ticker;

  // Live-updated stats; reconciled by recalculateStats on pause/finish.
  double _liveDistance = 0;
  TrackPoint? _lastPoint;

  /// The current segment's points with their arrival times.
  final List<Fix> _fixes = [];

  /// Index in [_fixes] where the stop began; set while auto-paused.
  int _stopIndex = 0;

  /// Fixes received since auto-pausing.
  final List<Fix> _fixesSinceStop = [];

  @visibleForTesting
  DateTime Function() clock = DateTime.now;
  Position? _lastRawPosition;

  TrackingState get state => _state;
  bool get isRecording => _state == TrackingState.recording;
  bool get isPaused => _state == TrackingState.paused;
  bool get isAutoPaused => _state == TrackingState.autoPaused;
  bool get isActive => _state != TrackingState.idle;

  Activity? get activity => _activity;
  double get distanceMeters => _liveDistance;
  Position? get lastPosition => _lastRawPosition;

  int get movingTimeSeconds => _activity?.movingTime.inSeconds ?? 0;

  /// Current average pace over moving time, seconds per km.
  double? get avgPaceSecondsPerKm =>
      _liveDistance > 0 ? movingTimeSeconds / (_liveDistance / 1000) : null;

  double get avgSpeedMps =>
      movingTimeSeconds > 0 ? _liveDistance / movingTimeSeconds : 0;

  /// Distance filter in meters per activity type. Coarser filters mean fewer
  /// GPS callbacks (better battery) at the cost of route detail; faster
  /// activities can afford coarser filters without losing shape.
  static int _distanceFilterFor(ActivityType type) => switch (type) {
        ActivityType.running => 5,
        ActivityType.walking => 5,
        ActivityType.cycling => 10,
        ActivityType.hiking => 8,
      };

  /// Throws with a user-readable message when permissions are missing.
  Future<void> _ensurePermissions() async {
    if (!await Geolocator.isLocationServiceEnabled()) {
      throw Exception('Location services are disabled. Enable GPS first.');
    }
    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }
    if (permission == LocationPermission.denied ||
        permission == LocationPermission.deniedForever) {
      throw Exception('Location permission denied. Grant it in Settings.');
    }
    // With only approximate location every fix is a ~2 km circle, which the
    // accuracy cutoff drops: the workout would silently record nothing.
    // Asking again makes Android offer the upgrade to precise.
    if (await _isApproximate()) await Geolocator.requestPermission();
    if (await _isApproximate()) {
      throw Exception(
        'Recording needs precise location. Turn on "Use precise location" '
        'for CoreFit in Settings.',
      );
    }
    // Android 13+: the foreground-service notification needs this; tracking
    // works without it but the user wouldn't see the recording notification.
    await ph.Permission.notification.request();
  }

  static Future<bool> _isApproximate() async =>
      await Geolocator.getLocationAccuracy() == LocationAccuracyStatus.reduced;

  /// Returns false if a recording is already running or being started, e.g.
  /// by the first half of a double tap.
  Future<bool> start(ActivityType type, {bool indoor = false}) async {
    if (_state != TrackingState.idle || _starting) return false;
    _starting = true;
    try {
      if (!indoor) await _ensurePermissions();
    } finally {
      _starting = false;
    }

    final now = clock().toUtc();
    _activity = Activity(
      id: _uuid.v4(),
      type: type,
      startTime: now,
      indoor: indoor,
      segments: [ActivitySegment(startTime: now)],
    );
    _liveDistance = 0;
    _lastPoint = null;
    _fixes.clear();
    _state = TrackingState.recording;

    if (!indoor) _subscribe(type);
    _startTicker();
    _saveDraft(_activity!);
    notifyListeners();
    return true;
  }

  /// Continues an unfinished indoor workout from a previous run of the app.
  void restore(Activity activity) {
    if (_state != TrackingState.idle) return;
    _activity = activity;
    _liveDistance = 0;
    _lastPoint = null;
    _fixes.clear();
    if (activity.segments.last.isActive) {
      _state = TrackingState.recording;
      _startTicker();
    } else {
      _state = TrackingState.paused;
    }
    notifyListeners();
  }

  void _subscribe(ActivityType type) {
    final settings = AndroidSettings(
      accuracy: LocationAccuracy.high,
      distanceFilter: _distanceFilterFor(type),
      intervalDuration: const Duration(seconds: 2),
      foregroundNotificationConfig: const ForegroundNotificationConfig(
        notificationTitle: 'CoreFit is recording',
        notificationText: 'Activity tracking in progress',
        notificationChannelName: 'Activity tracking',
        enableWakeLock: true,
      ),
    );
    _positionSub =
        Geolocator.getPositionStream(locationSettings: settings).listen(
      _onPosition,
      onError: (Object _) {
        // GPS hiccup (tunnel, signal loss). Keep the session; points resume
        // when the stream recovers.
      },
    );
  }

  void _onPosition(Position position) {
    final activity = _activity;
    if (activity == null || (!isRecording && !isAutoPaused)) return;
    _lastRawPosition = position;

    final accuracy = position.accuracy;
    if (accuracy > _maxAccuracyMeters) return;

    final point = TrackPoint(
      latitude: position.latitude,
      longitude: position.longitude,
      timestamp: position.timestamp.toUtc(),
      // A fix without altitude is reported as 0 with accuracy 0. Taken at face
      // value, the next real altitude would count as one huge climb.
      elevation: position.altitude == 0 && position.altitudeAccuracy == 0
          ? null
          : position.altitude,
      speed: position.speed,
      accuracy: accuracy,
    );

    final fix = (point: point, at: clock().toUtc());
    // Checked here as well as on the ticker, which may lag in the background.
    _autoPauseIfStopped(activity);
    if (isAutoPaused) {
      _autoResumeIfLeft(activity, fix);
      notifyListeners();
      return;
    }

    final segment = activity.segments.last;
    final last = _lastPoint;
    // Only accumulate distance within the current segment — a fresh segment
    // after resume starts its own chain, so the pause gap is never counted.
    if (last != null && segment.points.isNotEmpty) {
      _liveDistance += Geo.distanceBetween(
        last.latitude,
        last.longitude,
        point.latitude,
        point.longitude,
      );
    }
    segment.points.add(point);
    _fixes.add(fix);
    _lastPoint = point;
    notifyListeners();
  }

  /// Ends the segment where the stop began, dropping the drift since then.
  void _autoPauseIfStopped(Activity activity) {
    if (!isRecording || !DatabaseService.instance.autoPauseEnabled) return;
    final index = StopDetector.stopIndex(_fixes, clock().toUtc());
    if (index == null) return;

    _stopIndex = index;
    _fixesSinceStop.clear();
    final segment = activity.segments.last;
    segment.points.length = index + 1;
    segment.endTime = _fixes[index].at;
    _state = TrackingState.autoPaused;
    _reconcileStats();
    _saveDraft(activity);
  }

  void _autoResumeIfLeft(Activity activity, Fix fix) {
    _fixesSinceStop.add(fix);
    final stop = _fixes[_stopIndex];
    if (!StopDetector.hasLeft(stop, _fixesSinceStop)) return;

    if (StopDetector.wasSignalGap(stop, _fixesSinceStop)) {
      // Never stopped: undo the auto-pause and carry on with the segment.
      final segment = activity.segments.last;
      _fixes.addAll(_fixesSinceStop);
      segment.points.addAll(_fixes.skip(_stopIndex + 1).map((f) => f.point));
      segment.endTime = null;
    } else {
      final leaving =
          _fixesSinceStop.sublist(StopDetector.leaveIndex(_fixesSinceStop));
      _fixes
        ..clear()
        ..addAll(leaving);
      activity.segments.add(
        ActivitySegment(
          startTime: leaving.first.at,
          points: [for (final f in leaving) f.point],
        ),
      );
    }
    _lastPoint = fix.point;
    _state = TrackingState.recording;
    _reconcileStats();
    _saveDraft(activity);
  }

  /// Closes the current segment and shuts GPS off until resume.
  Future<void> pause() async {
    if (_state != TrackingState.recording) return;
    // All state changes happen before the first await, so a quick resume or
    // finish can't interleave with a half-done pause.
    _activity!.segments.last.endTime = clock().toUtc();
    _state = TrackingState.paused;
    _stopTicker();
    _reconcileStats();
    _saveDraft(_activity!);
    notifyListeners();
    await _unsubscribe();
  }

  /// Opens a new segment and re-subscribes to GPS (which is still on after an
  /// auto-pause).
  Future<void> resume() async {
    final activity = _activity;
    if (activity == null || (!isPaused && !isAutoPaused)) return;
    final wasPaused = isPaused;
    activity.segments.add(
      ActivitySegment(startTime: clock().toUtc()),
    );
    _lastPoint = null; // Break the distance chain across the pause gap.
    _fixes.clear();
    _state = TrackingState.recording;
    if (wasPaused) {
      if (!activity.indoor) _subscribe(activity.type);
      _startTicker();
    }
    _saveDraft(activity);
    notifyListeners();
  }

  /// Stops recording and returns the finished activity (not yet persisted —
  /// the save screen decides that). Returns null if nothing was recorded.
  ///
  /// The draft stays on disk until the save screen saves or discards it.
  Future<Activity?> finish() async {
    final activity = await _stop();
    if (activity != null) await _saveDraft(activity);
    return activity;
  }

  Future<Activity?> _stop() async {
    final activity = _activity;
    if (activity == null) return null;

    final now = clock().toUtc();
    if (activity.segments.isNotEmpty &&
        activity.segments.last.endTime == null) {
      activity.segments.last.endTime = now;
    }
    activity.endTime = now;
    activity.recalculateStats();

    _stopTicker();
    _state = TrackingState.idle;
    _activity = null;
    _lastPoint = null;
    _lastRawPosition = null;
    await _unsubscribe();
    notifyListeners();
    return activity;
  }

  /// Abandons the current recording without returning it.
  Future<void> discard() async {
    await _stop();
    await DatabaseService.instance.clearDraft();
  }

  /// Detaches [_positionSub] before cancelling it: cancelling is async, and a
  /// resume in the meantime installs a new subscription that must survive.
  Future<void> _unsubscribe() async {
    final subscription = _positionSub;
    _positionSub = null;
    await subscription?.cancel();
  }

  /// Best effort: a failed draft write must never disturb the recording.
  Future<void> _saveDraft(Activity activity) async {
    try {
      await DatabaseService.instance.saveDraft(activity);
    } catch (e) {
      debugPrint('Could not write the recording draft: $e');
    }
  }

  void _reconcileStats() {
    final activity = _activity;
    if (activity == null) return;
    activity.recalculateStats();
    _liveDistance = activity.distanceMeters;
  }

  // Once-a-second UI tick for the moving-time display. Display only — a
  // missed tick (Doze, backgrounded UI) costs nothing because times derive
  // from segment timestamps, not from tick counting.
  void _startTicker() {
    _ticker = Timer.periodic(const Duration(seconds: 1), (timer) {
      final activity = _activity;
      if (activity != null) {
        _autoPauseIfStopped(activity);
        if (timer.tick % _draftIntervalSeconds == 0) _saveDraft(activity);
      }
      notifyListeners();
    });
  }

  void _stopTicker() {
    _ticker?.cancel();
    _ticker = null;
  }
}
