import 'dart:async';

import 'package:corefit/models/activity_type.dart';
import 'package:corefit/services/database_service.dart';
import 'package:corefit/services/tracking_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart' hide ActivityType;

import 'test_env.dart';

class _FakeGps extends GeolocatorPlatform {
  LocationAccuracyStatus accuracy = LocationAccuracyStatus.precise;
  LocationPermission permission = LocationPermission.whileInUse;
  int listeners = 0;
  late StreamController<Position> _positions;

  @override
  Future<bool> isLocationServiceEnabled() async => true;

  @override
  Future<LocationPermission> checkPermission() async => permission;

  @override
  Future<LocationPermission> requestPermission() async => permission;

  @override
  Future<LocationAccuracyStatus> getLocationAccuracy() async => accuracy;

  @override
  Stream<Position> getPositionStream({LocationSettings? locationSettings}) {
    _positions = StreamController<Position>(
      onListen: () => listeners++,
      onCancel: () async {
        listeners--;
        // The real plugin needs a platform round-trip to stop the GPS.
        await Future<void>.delayed(const Duration(milliseconds: 10));
      },
    );
    return _positions.stream;
  }

  Future<void> fix(double lat, {double? altitude, double accuracy = 5}) async {
    _positions.add(Position(
      latitude: lat,
      longitude: 26,
      timestamp: DateTime.now(),
      accuracy: accuracy,
      altitude: altitude ?? 0,
      altitudeAccuracy: altitude == null ? 0 : 3,
      heading: 0,
      headingAccuracy: 0,
      speed: 1,
      speedAccuracy: 0,
    ));
    await pumpEventQueue();
  }
}

void main() {
  final tracking = TrackingService.instance;
  final db = DatabaseService.instance;
  late _FakeGps gps;

  setUpAll(() async {
    await initTestDatabase();
    // permission_handler: every requested permission (17 = notification)
    // comes back granted (1).
    mockChannel(
      'flutter.baseflow.com/permissions/methods',
      (call) => {for (final p in call.arguments as List) p: 1},
    );
  });

  setUp(() => GeolocatorPlatform.instance = gps = _FakeGps());
  tearDown(() async {
    await tracking.discard();
    tracking.clock = DateTime.now;
    await db.setAutoPauseEnabled(true);
  });

  test('a double tap on START starts one recording', () async {
    final results = await Future.wait([
      tracking.start(ActivityType.walking),
      tracking.start(ActivityType.walking),
    ]);
    expect(results, [true, false]);
    expect(gps.listeners, 1);
  });

  test('approximate location is refused', () async {
    gps.accuracy = LocationAccuracyStatus.reduced;
    await expectLater(
      tracking.start(ActivityType.walking),
      throwsA(isA<Exception>()),
    );
    expect(tracking.isActive, isFalse);

    gps.accuracy = LocationAccuracyStatus.precise;
    expect(await tracking.start(ActivityType.walking), isTrue);
  });

  test('resuming while pause is still shutting GPS down keeps GPS on',
      () async {
    await tracking.start(ActivityType.walking);
    final pausing = tracking.pause();
    await tracking.resume();
    await pausing;
    expect(tracking.isRecording, isTrue);

    await tracking.pause();
    expect(gps.listeners, 0, reason: 'no subscription may leak');
  });

  test('a double tap on Finish returns the activity once', () async {
    await tracking.start(ActivityType.walking);
    final results = await Future.wait([tracking.finish(), tracking.finish()]);
    expect(results.nonNulls, hasLength(1));
  });

  test('a fix without altitude does not count as a climb', () async {
    await tracking.start(ActivityType.hiking);
    await gps.fix(45, altitude: 800);
    await gps.fix(45.001);
    await gps.fix(45.002, altitude: 805);
    final activity = (await tracking.finish())!;
    expect(activity.elevationGainMeters, closeTo(5, 0.01));
  });

  group('auto-pause', () {
    const metersPerDegree = 111195;
    late DateTime now;
    late double meters;

    setUp(() async {
      now = DateTime.utc(2026, 7, 11, 8);
      meters = 0;
      tracking.clock = () => now;
      await tracking.start(ActivityType.walking);
      await gps.fix(0);
    });

    Future<void> fixAfter(int seconds, double to, {double accuracy = 5}) async {
      now = now.add(Duration(seconds: seconds));
      meters = to;
      await gps.fix(to / metersPerDegree, accuracy: accuracy);
    }

    /// 1.25 m/s with a fix every 5 m, like the real distance filter.
    Future<void> walk(int distance) async {
      for (var i = 0; i < distance ~/ 5; i++) {
        await fixAfter(4, meters + 5);
      }
    }

    test('a forgotten pause at a shop does not touch the stats', () async {
      await walk(200);
      // Ten minutes inside, with the position drifting around the door.
      for (var i = 0; i < 20; i++) {
        await fixAfter(30, 200 + (i.isEven ? 8 : -6), accuracy: 20);
      }
      expect(tracking.isAutoPaused, isTrue);
      expect(tracking.movingTimeSeconds, closeTo(160, 10));

      meters = 200;
      await walk(200);
      expect(tracking.isRecording, isTrue);
      final activity = (await tracking.finish())!;
      expect(activity.segments, hasLength(2));
      expect(activity.movingTimeSeconds, closeTo(320, 15));
      expect(activity.distanceMeters, closeTo(400, 15));
      expect(activity.elapsedTimeSeconds, greaterThan(900));
    });

    test('a stop without any fixes loses nothing either', () async {
      await walk(100);
      now = now.add(const Duration(minutes: 5));
      await walk(100);
      final activity = (await tracking.finish())!;
      expect(activity.movingTimeSeconds, closeTo(160, 10));
      expect(activity.distanceMeters, closeTo(200, 10));
    });

    test('a traffic light is not a stop', () async {
      await walk(100);
      now = now.add(const Duration(seconds: 60));
      await walk(100);
      final activity = (await tracking.finish())!;
      expect(activity.segments, hasLength(1));
      expect(activity.movingTimeSeconds, 220);
    });

    test('a slow climb is not a stop', () async {
      for (var i = 0; i < 30; i++) {
        await fixAfter(16, meters + 5); // ~0.3 m/s
      }
      expect(tracking.isRecording, isTrue);
      expect(tracking.activity!.segments, hasLength(1));
    });

    test('walking through a tunnel still counts', () async {
      await walk(100);
      await fixAfter(240, 400);
      await walk(50);
      expect(tracking.isRecording, isTrue);
      final activity = (await tracking.finish())!;
      expect(activity.segments, hasLength(1));
      expect(activity.movingTimeSeconds, 80 + 240 + 40);
      expect(activity.distanceMeters, closeTo(450, 1));
    });

    test('one stray fix does not resume', () async {
      await walk(100);
      await fixAfter(120, 105);
      await fixAfter(30, 180);
      await fixAfter(30, 102);
      expect(tracking.isAutoPaused, isTrue);
    });

    test('can be resumed by hand and keeps the GPS running', () async {
      await walk(100);
      await fixAfter(120, 102);
      expect(gps.listeners, 1);
      await tracking.resume();
      expect(tracking.isRecording, isTrue);
      expect(gps.listeners, 1);
    });

    test('can be switched off', () async {
      await db.setAutoPauseEnabled(false);
      await walk(100);
      await fixAfter(600, 105);
      expect(tracking.isRecording, isTrue);
      expect((await tracking.finish())!.movingTimeSeconds, 680);
    });
  });

  group('indoor', () {
    test('needs neither GPS nor location permission', () async {
      gps.permission = LocationPermission.deniedForever;
      expect(await tracking.start(ActivityType.running, indoor: true), isTrue);
      await tracking.pause();
      await tracking.resume();
      expect(gps.listeners, 0);
      expect((await tracking.finish())!.indoor, isTrue);
    });

    test('is never auto-paused', () async {
      var now = DateTime.utc(2026, 7, 11, 8);
      tracking.clock = () => now;
      await tracking.start(ActivityType.running, indoor: true);
      now = now.add(const Duration(minutes: 40));
      expect((await tracking.finish())!.movingTimeSeconds, 40 * 60);
    });

    for (final paused in [false, true]) {
      test('continues after the app was killed (paused: $paused)', () async {
        var now = DateTime.now().subtract(const Duration(hours: 1));
        tracking.clock = () => now;
        await tracking.start(ActivityType.running, indoor: true);
        now = now.add(const Duration(minutes: 10));
        if (paused) await tracking.pause();
        final draft = db.loadDraft()!;
        await tracking.finish(); // stands in for the process dying

        expect(draft.isFinished, isFalse);
        tracking.restore(draft);
        expect(tracking.isPaused, paused);
        now = now.add(const Duration(minutes: 20));
        final activity = (await tracking.finish())!;
        expect(activity.movingTimeSeconds, (paused ? 10 : 30) * 60);
        expect(gps.listeners, 0);
      });
    }
  });

  test('the draft follows the recording until it is discarded', () async {
    await tracking.start(ActivityType.walking);
    final id = tracking.activity!.id;
    await gps.fix(45);
    await gps.fix(45.001);
    await tracking.pause();
    expect(db.loadDraft()!.id, id);
    expect(db.loadDraft()!.distanceMeters, closeTo(111, 1));

    await tracking.finish();
    expect(db.loadDraft()!.id, id, reason: 'not saved by the user yet');
    await tracking.discard();
    expect(db.loadDraft(), isNull);
  });
}
