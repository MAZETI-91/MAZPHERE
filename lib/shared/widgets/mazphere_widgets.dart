import 'package:flutter/material.dart';

import '../../core/theme/mazphere_theme.dart';

/// Compact semantic status pill used for stitching & coverage honesty labels.
class MazphereStatusBadge extends StatelessWidget {
  const MazphereStatusBadge({
    super.key,
    required this.label,
    required this.color,
    this.icon,
  });

  final String label;
  final Color color;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.5), width: 1),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 13, color: color),
            const SizedBox(width: 5),
          ],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: color,
                fontSize: 11,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.4,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Compact key/value metric tile for telemetry, coverage, and storage stats.
class MazphereMetricTile extends StatelessWidget {
  const MazphereMetricTile({
    super.key,
    required this.label,
    required this.value,
    this.valueColor,
  });

  final String label;
  final String value;
  final Color? valueColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: MazphereColors.elevatedNavy.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: MazphereColors.borderNavy),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label.toUpperCase(),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.labelSmall,
          ),
          const SizedBox(height: 4),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: valueColor ?? MazphereColors.textPrimary,
              fontSize: 14,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

/// Reusable permission / hardware error recovery card.
class MazphereErrorState extends StatelessWidget {
  const MazphereErrorState({
    super.key,
    required this.icon,
    required this.title,
    required this.message,
    this.technicalDetails,
    this.primaryLabel,
    this.onPrimaryAction,
    this.secondaryLabel,
    this.onSecondaryAction,
  });

  final IconData icon;
  final String title;
  final String message;
  final String? technicalDetails;
  final String? primaryLabel;
  final VoidCallback? onPrimaryAction;
  final String? secondaryLabel;
  final VoidCallback? onSecondaryAction;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Container(
          constraints: const BoxConstraints(maxWidth: 420),
          padding: const EdgeInsets.all(24),
          decoration: BoxDecoration(
            color: MazphereColors.surfaceNavy,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: MazphereColors.borderNavy),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 56,
                height: 56,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: MazphereColors.danger.withValues(alpha: 0.14),
                  border: Border.all(
                    color: MazphereColors.danger.withValues(alpha: 0.45),
                  ),
                ),
                child: Icon(icon, color: MazphereColors.danger, size: 28),
              ),
              const SizedBox(height: 16),
              Text(
                title,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 8),
              Text(
                message,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyMedium,
              ),
              if (technicalDetails != null && technicalDetails!.isNotEmpty) ...[
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: MazphereColors.deepNavy,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    technicalDetails!,
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 11,
                      color: MazphereColors.textMuted,
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 20),
              if (primaryLabel != null && onPrimaryAction != null)
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: onPrimaryAction,
                    child: Text(primaryLabel!),
                  ),
                ),
              if (secondaryLabel != null && onSecondaryAction != null) ...[
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton(
                    onPressed: onSecondaryAction,
                    child: Text(secondaryLabel!),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Minimal geometric Electric Cyan sphere mark for the MAZPHERE brand header.
class MazphereBrandMark extends StatelessWidget {
  const MazphereBrandMark({super.key, this.size = 34});

  final double size;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(painter: _BrandMarkPainter()),
    );
  }
}

class _BrandMarkPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = size.width * 0.44;
    final stroke = Paint()
      ..color = MazphereColors.electricCyan
      ..style = PaintingStyle.stroke
      ..strokeWidth = size.width * 0.065;

    canvas.drawCircle(center, radius, stroke);
    canvas.drawOval(
      Rect.fromCenter(center: center, width: radius * 2, height: radius * 0.85),
      stroke..strokeWidth = size.width * 0.045,
    );
    canvas.drawOval(
      Rect.fromCenter(center: center, width: radius * 0.85, height: radius * 2),
      stroke..color = MazphereColors.electricCyan.withValues(alpha: 0.6),
    );
    canvas.drawCircle(
      center,
      size.width * 0.08,
      Paint()..color = MazphereColors.electricCyan,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
