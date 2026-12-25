import 'package:corefit/models/activity.dart';
import 'package:corefit/models/activity_type.dart';
import 'package:corefit/models/gear.dart';
import 'package:corefit/screens/save_activity_screen.dart';
import 'package:corefit/services/database_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'test_env.dart';

void main() {
  final db = DatabaseService.instance;
  final start = DateTime.utc(2026, 7, 11, 8);

  setUpAll(() async {
    await initTestDatabase();
    for (final (id, name) in [('p1', 'Backpack L1'), ('p2', 'Backpack L2')]) {
      await db.saveGear(Gear(id: id, name: name, createdAt: start));
    }
  });

  Future<void> open(WidgetTester tester, Activity activity,
      {bool isEditing = false}) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MaterialApp(home: Text('home')));
    tester.state<NavigatorState>(find.byType(Navigator)).push(
          MaterialPageRoute<bool>(
            builder: (_) =>
                SaveActivityScreen(activity: activity, isEditing: isEditing),
          ),
        );
    await tester.pumpAndSettle();
  }

  Activity walk({List<String>? gearIds}) => Activity(
        id: 'walk',
        type: ActivityType.walking,
        startTime: start,
        endTime: start.add(const Duration(hours: 1)),
        gearIds: gearIds,
      );

  bool selected(WidgetTester tester, String name) => tester
      .widget<FilterChip>(find.widgetWithText(FilterChip, name))
      .selected;

  testWidgets('two backpacks can be picked and saved together',
      (tester) async {
    final activity = walk();
    await open(tester, activity);
    await tester.tap(find.text('Backpack L1'));
    await tester.tap(find.text('Backpack L2'));
    await tester.pump();
    expect(selected(tester, 'Backpack L1'), isTrue);
    expect(selected(tester, 'Backpack L2'), isTrue);

    await tester.runAsync(() async {
      await tester.tap(find.text('Save'));
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pumpAndSettle();
    expect(find.text('home'), findsOneWidget);
    expect(db.allSummaries.single.gearIds, ['p1', 'p2']);
  });

  testWidgets('editing shows current gear and can drop one item',
      (tester) async {
    await open(tester, walk(gearIds: ['p1', 'p2']), isEditing: true);
    expect(selected(tester, 'Backpack L1'), isTrue);
    await tester.tap(find.text('Backpack L1'));
    await tester.pump();
    expect(selected(tester, 'Backpack L1'), isFalse);
    expect(selected(tester, 'Backpack L2'), isTrue);
  });

  testWidgets('indoor workouts take distance and time from the user',
      (tester) async {
    final activity = Activity(
      id: 'treadmill',
      type: ActivityType.running,
      startTime: start,
      indoor: true,
    )..overrideMovingTime(const Duration(minutes: 40));
    await open(tester, activity);
    expect(find.text('40:00'), findsOneWidget);

    await tester.enterText(find.widgetWithText(TextField, 'Distance'), 'five');
    await tester.tap(find.text('Save'));
    await tester.pump();
    expect(find.textContaining('Enter the distance'), findsOneWidget);

    await tester.enterText(find.widgetWithText(TextField, 'Distance'), '5,0');
    await tester.enterText(find.widgetWithText(TextField, 'Min'), '25');
    await tester.pump();
    expect(find.text('5:00 /km'), findsOneWidget);

    await tester.runAsync(() async {
      await tester.tap(find.text('Save'));
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pumpAndSettle();
    final saved = db.allSummaries.firstWhere((s) => s.id == 'treadmill');
    expect(saved.distanceMeters, 5000);
    expect(saved.movingTimeSeconds, 25 * 60);
    expect(saved.indoor, isTrue);
  });

  testWidgets('outdoor workouts have no distance field', (tester) async {
    await open(tester, walk());
    expect(find.widgetWithText(TextField, 'Distance'), findsNothing);
  });

  testWidgets('back asks before throwing a recording away', (tester) async {
    await open(tester, walk());
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Discard activity?'), findsOneWidget);

    await tester.tap(find.text('Keep'));
    await tester.pumpAndSettle();
    expect(find.text('Save activity'), findsOneWidget);
  });
}
