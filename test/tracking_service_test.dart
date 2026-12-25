import 'dart:async';

import 'package:corefit/models/activity_type.dart';
import 'package:corefit/services/database_service.dart';
import 'package:corefit/services/tracking_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart' hide ActivityType;

import 'test_env.dart';

class _FakeGps extends GeolocatorPlatform {
  LocationAccuracyStatus accuracy = LocationAccuracyStatus.precise;
  int listeners = 0;
  late StreamController<Position> _positions;

  @override
  Future<bool> isLocationServiceEnabled() async => true;

  @override
  Future<LocationPermission> checkPermission() async =>
      LocationPermission.whileInUse;

  @override
  Future<LocationPermission> requestPermission() async =>
      LocationPermission.whileInUse;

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

  Future<void> fix(double lat, {double? altitude}) async {
    _positions.add(Position(
      latitude: lat,
      longitude: 26,
      timestamp: DateTime.now(),
      accuracy: 5,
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
  tearDown(tracking.discard);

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
