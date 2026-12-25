import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../models/activity.dart';
import '../services/tracking_service.dart';
import '../utils/activity_ui.dart';
import '../utils/format.dart';
import '../widgets/route_map.dart';
import '../widgets/stat_row.dart';
import 'save_activity_screen.dart';

enum _ShortActivityChoice { discard, save }

/// Live recording: map on top, stats + controls below.
class TrackingScreen extends StatefulWidget {
  const TrackingScreen({super.key});

  @override
  State<TrackingScreen> createState() => _TrackingScreenState();
}

class _TrackingScreenState extends State<TrackingScreen> {
  final _mapController = MapController();
  bool _mapReady = false;

  /// Keep the map centered on the current position. Off once the user drags
  /// the map to look around, back on with the recenter button.
  bool _following = true;

  static const _fallbackCenter = LatLng(45.9432, 24.9668);

  @override
  void initState() {
    super.initState();
    TrackingService.instance.addListener(_follow);
  }

  @override
  void dispose() {
    TrackingService.instance.removeListener(_follow);
    _mapController.dispose();
    super.dispose();
  }

  void _follow() {
    final last = TrackingService.instance.lastPosition;
    if (!_mapReady || !_following || last == null) return;
    _mapController.move(
      LatLng(last.latitude, last.longitude),
      _mapController.camera.zoom,
    );
  }

  Future<void> _finish() async {
    final tracking = TrackingService.instance;
    final indoor = tracking.activity?.indoor ?? false;
    if (!indoor && tracking.distanceMeters < 10) {
      final choice = await showDialog<_ShortActivityChoice>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Finish activity?'),
          content: const Text('Almost no distance was recorded.'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Keep recording'),
            ),
            TextButton(
              onPressed: () =>
                  Navigator.pop(context, _ShortActivityChoice.discard),
              child: const Text('Discard'),
            ),
            FilledButton(
              onPressed: () =>
                  Navigator.pop(context, _ShortActivityChoice.save),
              child: const Text('Save anyway'),
            ),
          ],
        ),
      );
      if (choice == null) return;
      if (choice == _ShortActivityChoice.discard) {
        await tracking.discard();
        if (mounted) Navigator.of(context).pop();
        return;
      }
    }

    final activity = await tracking.finish();
    if (activity == null || !mounted) return;
    await Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => SaveActivityScreen(activity: activity)),
    );
  }

  Future<bool> _confirmExit() async {
    final tracking = TrackingService.instance;
    if (!tracking.isActive) return true;
    final leave = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Stop recording?'),
        content: const Text('Leaving will discard this activity.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Continue'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Discard'),
          ),
        ],
      ),
    );
    if (leave == true) {
      await tracking.discard();
      return true;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final tracking = TrackingService.instance;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (await _confirmExit() && context.mounted) {
          Navigator.of(context).pop();
        }
      },
      child: ListenableBuilder(
        listenable: tracking,
        builder: (context, _) {
          final activity = tracking.activity;
          final type = activity?.type;
          final indoor = activity?.indoor ?? false;
          final stopped = tracking.isPaused || tracking.isAutoPaused;
          final last = tracking.lastPosition;
          final current =
              last == null ? null : LatLng(last.latitude, last.longitude);

          return Scaffold(
            appBar: AppBar(
              title: Text(
                '${indoor ? 'Indoor ' : ''}${type?.label ?? 'Recording'}',
              ),
              backgroundColor: type?.color.withValues(alpha: 0.3),
            ),
            body: Flex(
              direction:
                  MediaQuery.orientationOf(context) == Orientation.landscape
                      ? Axis.horizontal
                      : Axis.vertical,
              children: [
                Expanded(
                  flex: 3,
                  child: indoor
                      ? const _IndoorHint()
                      : _buildMap(activity, current),
                ),
                Expanded(
                  flex: 2,
                  child: SafeArea(
                    top: false,
                    minimum: const EdgeInsets.all(16),
                    child: Column(
                      children: [
                        if (stopped)
                          Container(
                            padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 12),
                            decoration: BoxDecoration(
                              color: Colors.amber.withValues(alpha: 0.2),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              switch ((tracking.isAutoPaused, indoor)) {
                                (true, _) =>
                                  'AUTO-PAUSED — resumes when you move',
                                (_, true) => 'PAUSED — time not counting',
                                _ => 'PAUSED — GPS off, time not counting',
                              },
                            ),
                          ),
                        const Spacer(),
                        StatRow(
                          valueStyle: Theme.of(context)
                              .textTheme
                              .headlineSmall
                              ?.copyWith(fontWeight: FontWeight.bold),
                          stats: [
                            (
                              label: 'Time',
                              value: Fmt.duration(tracking.movingTimeSeconds),
                            ),
                            if (!indoor) ...[
                              (
                                label: 'Distance',
                                value: Fmt.distance(tracking.distanceMeters),
                              ),
                              (
                                label:
                                    (type?.usesPace ?? true) ? 'Pace' : 'Speed',
                                value: (type?.usesPace ?? true)
                                    ? Fmt.pace(tracking.avgPaceSecondsPerKm)
                                    : Fmt.speed(tracking.avgSpeedMps),
                              ),
                            ],
                          ],
                        ),
                        const Spacer(),
                        Row(
                          children: [
                            Expanded(
                              child: FilledButton.tonalIcon(
                                icon: Icon(stopped ? Icons.play_arrow : Icons.pause),
                                label: Text(stopped ? 'Resume' : 'Pause'),
                                onPressed: () => stopped
                                    ? tracking.resume()
                                    : tracking.pause(),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: FilledButton.icon(
                                style: destructiveButtonStyle,
                                icon: const Icon(Icons.stop),
                                label: const Text('Finish'),
                                onPressed: _finish,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildMap(Activity? activity, LatLng? current) {
    return Stack(
      children: [
        FlutterMap(
          mapController: _mapController,
          options: MapOptions(
            initialCenter: current ?? _fallbackCenter,
            initialZoom: 16,
            minZoom: mapMinZoom,
            maxZoom: mapMaxZoom,
            interactionOptions:
                const InteractionOptions(flags: mapInteractionFlags),
            onMapReady: () {
              _mapReady = true;
              _follow();
            },
            onPositionChanged: (_, hasGesture) {
              if (hasGesture && _following) {
                setState(() => _following = false);
              }
            },
          ),
          children: [
            osmTileLayer(),
            routeLayer(
              routeOf(activity),
              activity?.type.color ?? Colors.deepOrange,
            ),
            if (current != null)
              MarkerLayer(
                markers: [
                  Marker(
                    point: current,
                    width: 20,
                    height: 20,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: Colors.blueAccent,
                        border: Border.all(color: Colors.white, width: 3),
                      ),
                    ),
                  ),
                ],
              ),
            osmAttribution,
          ],
        ),
        Positioned(
          top: 8,
          right: 8,
          child: MapZoomControls(
            controller: _mapController,
            recenterTooltip: 'Follow my position',
            recenterIcon: _following
                ? Icons.my_location
                : Icons.location_searching,
            onRecenter: current == null
                ? null
                : () {
                    setState(() => _following = true);
                    _follow();
                  },
          ),
        ),
      ],
    );
  }
}

/// Takes the map's place when there is no GPS.
class _IndoorHint extends StatelessWidget {
  const _IndoorHint();

  @override
  Widget build(BuildContext context) {
    return const Center(
      child: Padding(
        padding: EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.home_work_outlined, size: 64),
            SizedBox(height: 16),
            Text(
              'Indoor workout, GPS is off.\n'
              'Enter the distance when you finish.',
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}
