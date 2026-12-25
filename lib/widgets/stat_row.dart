import 'package:flutter/material.dart';

/// A row of equally wide value-over-label stats. Values shrink to fit instead
/// of overflowing on narrow screens, large font sizes or long distances.
class StatRow extends StatelessWidget {
  const StatRow({
    super.key,
    required this.stats,
    this.leading,
    this.valueStyle,
  });

  final List<({String label, String value})> stats;
  final Widget? leading;

  /// Defaults to `titleMedium`.
  final TextStyle? valueStyle;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Row(
      children: [
        ?leading,
        for (final stat in stats)
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Column(
                  children: [
                    Text(stat.value, style: valueStyle ?? textTheme.titleMedium),
                    Text(stat.label, style: textTheme.bodySmall),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}
