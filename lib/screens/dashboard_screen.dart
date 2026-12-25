import 'package:flutter/material.dart';

import '../models/activity_type.dart';
import '../services/database_service.dart';
import '../services/tracking_service.dart';
import '../utils/activity_ui.dart';
import '../utils/dates.dart';
import '../utils/format.dart';
import '../widgets/activity_index_listener.dart';
import '../widgets/stat_row.dart';
import 'save_activity_screen.dart';
import 'tracking_screen.dart';

class DashboardScreen extends StatefulWidget {
  const DashboardScreen({super.key});

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen>
    with ActivityIndexListener {
  ActivityType _selectedType = ActivityType.walking;
  bool _indoor = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _recoverDraft());
  }

  /// If the app was killed mid-recording, offer what was recorded for saving,
  /// or carry on if it was an indoor workout.
  Future<void> _recoverDraft() async {
    final draft = DatabaseService.instance.loadDraft();
    if (draft == null || !mounted) return;
    if (!draft.isFinished) {
      TrackingService.instance.restore(draft);
      await Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => const TrackingScreen()),
      );
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Recovered an interrupted recording')),
    );
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => SaveActivityScreen(activity: draft)),
    );
  }

  Future<void> _start() async {
    final tracking = TrackingService.instance;
    try {
      if (!await tracking.start(_selectedType, indoor: _indoor)) return;
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
        );
      }
      return;
    }
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const TrackingScreen()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final db = DatabaseService.instance;
    final landscape =
        MediaQuery.orientationOf(context) == Orientation.landscape;
    final bounds = weekBounds(DateTime.now());
    final week = db.summariesInRange(bounds.start, bounds.end);
    final weekDistance = week.fold(0.0, (s, a) => s + a.distanceMeters);
    final weekTime = week.fold(0, (s, a) => s + a.movingTimeSeconds);

    return Scaffold(
      appBar: AppBar(title: const Text('CoreFit')),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Flex(
          direction: landscape ? Axis.horizontal : Axis.vertical,
          crossAxisAlignment: landscape
              ? CrossAxisAlignment.start
              : CrossAxisAlignment.stretch,
          children: [
            // Scrolls on short screens; START below always stays reachable.
            Expanded(
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: StatRow(
                          valueStyle: Theme.of(context).textTheme.titleLarge,
                          stats: [
                            (
                              label: 'This week',
                              value: Fmt.distance(weekDistance),
                            ),
                            (label: 'Time', value: Fmt.duration(weekTime)),
                            (label: 'Activities', value: '${week.length}'),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 24),
                    Text(
                      'Activity',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      children: [
                        for (final type in ActivityType.values)
                          ChoiceChip(
                            avatar: Icon(
                              type.icon,
                              color: _selectedType == type
                                  ? Colors.white
                                  : type.color,
                            ),
                            label: Text(type.label),
                            selected: _selectedType == type,
                            selectedColor: type.color,
                            onSelected: (_) =>
                                setState(() => _selectedType = type),
                          ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    SegmentedButton<bool>(
                      segments: const [
                        ButtonSegment(
                          value: false,
                          icon: Icon(Icons.map_outlined),
                          label: Text('Outdoor'),
                        ),
                        ButtonSegment(
                          value: true,
                          icon: Icon(Icons.home_work_outlined),
                          label: Text('Indoor'),
                        ),
                      ],
                      selected: {_indoor},
                      onSelectionChanged: (s) =>
                          setState(() => _indoor = s.first),
                    ),
                    if (_indoor) ...[
                      const SizedBox(height: 8),
                      Text(
                        'For a treadmill or stationary bike: times you without '
                        'GPS, and you enter the distance at the end.',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox.square(dimension: 16),
            SizedBox(
              height: 72,
              width: landscape ? 220 : null,
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: _selectedType.color,
                  foregroundColor: Colors.black,
                  textStyle: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
                ),
                icon: const Icon(Icons.play_arrow, size: 32),
                label: const Text('START'),
                onPressed: _start,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
