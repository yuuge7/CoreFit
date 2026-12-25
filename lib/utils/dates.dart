/// The local [start, end) window of the Monday-based week containing [date].
///
/// Built from calendar fields rather than by adding 24-hour days: the weeks
/// where daylight saving starts or ends aren't 168 hours long.
({DateTime start, DateTime end}) weekBounds(DateTime date) {
  final local = date.toLocal();
  final monday = local.day - (local.weekday - 1);
  return (
    start: DateTime(local.year, local.month, monday),
    end: DateTime(local.year, local.month, monday + 7),
  );
}
