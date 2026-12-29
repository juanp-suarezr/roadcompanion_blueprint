import 'package:flutter/material.dart';

import '../../../../app/theme/app_colors.dart';
import '../../infrastructure/services/tripper_reconnection_coordinator.dart';

/// Pill compacto y discreto para encabezados o AppBars que indica visualmente
/// que el Tripper Pod está conectado (punto verde + "Tripper conectado").
class TripperConnectedBadge extends StatelessWidget {
  final VoidCallback? onTap;
  final String label;

  const TripperConnectedBadge({
    super.key,
    this.onTap,
    this.label = 'Tripper conectado',
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final green = isDark ? const Color(0xFF4ADE80) : const Color(0xFF15803D);
    final bg = isDark
        ? const Color(0xFF22C55E).withValues(alpha: 0.14)
        : const Color(0xFF16A34A).withValues(alpha: 0.12);
    final border = green.withValues(alpha: 0.45);

    final pill = Container(
      padding: const EdgeInsets.symmetric(horizontal: 9.0, vertical: 4.5),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999.0),
        border: Border.all(color: border, width: 1.0),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 7.0,
            height: 7.0,
            decoration: BoxDecoration(
              color: isDark ? AppColors.success : const Color(0xFF16A34A),
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 5.5),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: green,
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.15,
            ),
          ),
        ],
      ),
    );

    if (onTap == null) return pill;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999.0),
        child: pill,
      ),
    );
  }
}

/// Versión reactiva de [TripperConnectedBadge] que observa
/// [TripperReconnectionCoordinator] y aparece únicamente mientras el Tripper
/// Pod está conectado y listo para navegación.
class TripperConnectedStatusPill extends StatefulWidget {
  final TripperReconnectionCoordinator? coordinator;
  final VoidCallback? onTap;

  const TripperConnectedStatusPill({
    super.key,
    this.coordinator,
    this.onTap,
  });

  @override
  State<TripperConnectedStatusPill> createState() =>
      _TripperConnectedStatusPillState();
}

class _TripperConnectedStatusPillState
    extends State<TripperConnectedStatusPill> {
  late final TripperReconnectionCoordinator _coordinator;

  @override
  void initState() {
    super.initState();
    _coordinator = widget.coordinator ?? TripperReconnectionCoordinator.instance;
    _coordinator.addListener(_onChanged);
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _coordinator.removeListener(_onChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_coordinator.isConnected) {
      return const SizedBox.shrink();
    }
    return TripperConnectedBadge(onTap: widget.onTap);
  }
}
