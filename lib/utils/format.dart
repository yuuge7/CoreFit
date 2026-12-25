/// Display formatting for distances, durations, pace, speed.
class Fmt {
  Fmt._();

  /// "8.42 km" / "950 m".
  static String distance(double meters) {
    if (meters.round() >= 1000) return '${(meters / 1000).toStringAsFixed(2)} km';
    return '${meters.round()} m';
  }

  /// "1:04:32" / "24:07".
  static String duration(int seconds) {
    final h = seconds ~/ 3600;
    final m = (seconds % 3600) ~/ 60;
    final s = seconds % 60;
    final mm = m.toString().padLeft(2, '0');
    final ss = s.toString().padLeft(2, '0');
    return h > 0 ? '$h:$mm:$ss' : '$m:$ss';
  }

  /// "5:32 /km", or "--" when not moving yet.
  static String pace(double? secondsPerKm) {
    if (secondsPerKm == null || secondsPerKm <= 0 || !secondsPerKm.isFinite) {
      return '--';
    }
    // Round first, so 299.7 s becomes 5:00 and not 4:60.
    final total = secondsPerKm.round();
    final m = total ~/ 60;
    final s = (total % 60).toString().padLeft(2, '0');
    return '$m:$s /km';
  }

  /// "24.3 km/h".
  static String speed(double metersPerSecond) =>
      '${(metersPerSecond * 3.6).toStringAsFixed(1)} km/h';

  /// 50 → "50", 2.5 → "2.5". For prefilling number fields.
  static String decimal(double value) =>
      value.toStringAsFixed(3).replaceFirst(RegExp(r'\.?0+$'), '');

  /// Reads "2.5" or "2,5"; null if it isn't a finite number.
  static double? parseDecimal(String text) {
    final value = double.tryParse(text.trim().replaceAll(',', '.'));
    return value != null && value.isFinite ? value : null;
  }

  /// "132 m" elevation.
  static String elevation(double meters) => '${meters.round()} m';
}
