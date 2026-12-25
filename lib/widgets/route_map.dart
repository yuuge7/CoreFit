import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../models/activity.dart';
import '../models/activity_segment.dart';

/// OSM serves tiles up to z19; zooming further only upscales pixels.
const double mapMinZoom = 3;
const double mapMaxZoom = 19;

/// Pan, pinch, double-tap zoom — everything except rotation, which has no
/// compass to reset it and mostly triggers by accident mid-pinch.
const int mapInteractionFlags = InteractiveFlag.all & ~InteractiveFlag.rotate;

/// The recorded path as one line per segment. Segments are separated by pauses,
/// and joining them would draw a route that was never travelled or counted.
List<List<LatLng>> routeOf(Activity? activity) => [
      for (final segment in activity?.segments ?? <ActivitySegment>[])
        if (segment.points.length >= 2)
          [for (final p in segment.points) LatLng(p.latitude, p.longitude)],
    ];

PolylineLayer routeLayer(List<List<LatLng>> route, Color color) => PolylineLayer(
      polylines: [
        for (final line in route)
          Polyline(points: line, strokeWidth: 4, color: color),
      ],
    );

/// OSM's tile licence requires the credit to be visible on the map.
const Widget osmAttribution = Align(
  alignment: Alignment.bottomRight,
  child: ColoredBox(
    color: Colors.black54,
    child: Padding(
      padding: EdgeInsets.symmetric(horizontal: 4, vertical: 1),
      child: Text(
        '© OpenStreetMap contributors',
        style: TextStyle(fontSize: 10, color: Colors.white),
      ),
    ),
  ),
);

TileLayer osmTileLayer() => TileLayer(
      urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
      userAgentPackageName: 'dev.ionel.corefit',
    );

/// Interactive map of a recorded route, with zoom and fit-to-route buttons.
/// [onExpand], when set, adds a button for opening a full-screen view.
class RouteMap extends StatefulWidget {
  const RouteMap({
    super.key,
    required this.route,
    required this.color,
    this.onExpand,
  });

  /// See [routeOf]. Must not be empty.
  final List<List<LatLng>> route;
  final Color color;
  final VoidCallback? onExpand;

  @override
  State<RouteMap> createState() => _RouteMapState();
}

class _RouteMapState extends State<RouteMap> {
  final _controller = MapController();

  CameraFit get _routeFit => CameraFit.coordinates(
        coordinates: [for (final line in widget.route) ...line],
        padding: const EdgeInsets.all(32),
        maxZoom: 17,
      );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        FlutterMap(
          mapController: _controller,
          options: MapOptions(
            initialCameraFit: _routeFit,
            minZoom: mapMinZoom,
            maxZoom: mapMaxZoom,
            interactionOptions:
                const InteractionOptions(flags: mapInteractionFlags),
          ),
          children: [
            osmTileLayer(),
            routeLayer(widget.route, widget.color),
            osmAttribution,
          ],
        ),
        Positioned(
          top: 8,
          right: 8,
          child: MapZoomControls(
            controller: _controller,
            onRecenter: () => _controller.fitCamera(_routeFit),
            onExpand: widget.onExpand,
          ),
        ),
      ],
    );
  }
}

/// Vertical stack of map buttons. Pinch works too, but buttons are the only
/// one-handed way to zoom and are discoverable.
class MapZoomControls extends StatelessWidget {
  const MapZoomControls({
    super.key,
    required this.controller,
    this.onRecenter,
    this.recenterTooltip = 'Fit route',
    this.recenterIcon = Icons.center_focus_strong_outlined,
    this.onExpand,
  });

  final MapController controller;
  final VoidCallback? onRecenter;
  final String recenterTooltip;
  final IconData recenterIcon;
  final VoidCallback? onExpand;

  void _zoomBy(double delta) {
    final camera = controller.camera;
    controller.move(
      camera.center,
      (camera.zoom + delta).clamp(mapMinZoom, mapMaxZoom),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: 'Zoom in',
            icon: const Icon(Icons.add),
            onPressed: () => _zoomBy(1),
          ),
          IconButton(
            tooltip: 'Zoom out',
            icon: const Icon(Icons.remove),
            onPressed: () => _zoomBy(-1),
          ),
          if (onRecenter != null)
            IconButton(
              tooltip: recenterTooltip,
              icon: Icon(recenterIcon),
              onPressed: onRecenter,
            ),
          if (onExpand != null)
            IconButton(
              tooltip: 'Full screen',
              icon: const Icon(Icons.fullscreen),
              onPressed: onExpand,
            ),
        ],
      ),
    );
  }
}
