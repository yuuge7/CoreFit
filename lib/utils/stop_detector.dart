import '../models/track_point.dart';
import 'geo.dart';

/// A recorded point and when it arrived. Arrival is kept separately because
/// segments are timed with the phone's clock, which can differ from GPS time.
typedef Fix = ({TrackPoint point, DateTime at});

/// Decides from the GPS fixes when someone stopped and when they left again.
/// Pure logic, so it can be tested without a GPS or a clock.
class StopDetector {
  StopDetector._();

  /// Longer than a traffic light, shorter than any errand.
  static const stopAfter = Duration(seconds: 90);

  /// Everything within this distance counts as standing still. Wide enough to
  /// absorb GPS drift; even a slow climb covers more in [stopAfter].
  static const _stillRadiusMeters = 20.0;

  /// Below this, moving from one fix to the next is drift rather than walking.
  static const _minMovingSpeedMps = 0.5;

  /// Index of the fix where the current stop began, or null while moving.
  static int? stopIndex(List<Fix> fixes, DateTime now) {
    if (fixes.isEmpty) return null;
    var index = fixes.length - 1;
    while (index > 0 && _staysNear(fixes, index - 1)) {
      index--;
    }
    if (now.difference(fixes[index].at) < stopAfter) return null;

    // The last steps before standing still are inside the radius too, but they
    // were real movement.
    while (index + 1 < fixes.length && _isMoving(fixes[index], fixes[index + 1])) {
      index++;
    }
    return index;
  }

  /// Whether [fixes], received since stopping at [stop], show that the person
  /// left. Two in a row must agree, so one bad fix indoors isn't enough.
  static bool hasLeft(Fix stop, List<Fix> fixes) =>
      fixes.length >= 2 &&
      fixes.skip(fixes.length - 2).every((fix) => _isAway(stop, fix));

  /// Index in [fixes] where walking away began, given that [hasLeft].
  static int leaveIndex(List<Fix> fixes) {
    var index = fixes.length - 1;
    while (index > 0 && _isMoving(fixes[index - 1], fixes[index])) {
      index--;
    }
    return index;
  }

  /// True if there never was a stop, only a gap in the signal (tunnel, dense
  /// forest): the first fix afterwards is as far away as moving would get you.
  static bool wasSignalGap(Fix stop, List<Fix> fixes) =>
      _isAway(stop, fixes.first) && _isMoving(stop, fixes.first);

  static bool _staysNear(List<Fix> fixes, int index) => fixes
      .skip(index + 1)
      .every((fix) => _distance(fixes[index], fix) <= _stillRadiusMeters);

  static bool _isAway(Fix stop, Fix fix) =>
      _distance(stop, fix) > _stillRadiusMeters + (fix.point.accuracy ?? 0);

  static bool _isMoving(Fix from, Fix to) {
    final seconds = to.at.difference(from.at).inMilliseconds / 1000;
    return _distance(from, to) >= _minMovingSpeedMps * seconds;
  }

  static double _distance(Fix a, Fix b) => Geo.distanceBetween(
        a.point.latitude,
        a.point.longitude,
        b.point.latitude,
        b.point.longitude,
      );
}
