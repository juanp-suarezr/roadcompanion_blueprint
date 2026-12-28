import 'dart:async';
import 'package:flutter/material.dart';

import '../../app/theme/app_adaptive_colors.dart';
import 'essential_permissions_service.dart';

/// Abre un modal amigable y no invasivo con el checklist de los 4 permisos
/// esenciales de REstelar, con re-evaluación automática al regresar desde Ajustes.
Future<void> showEssentialPermissionsSheet(
  BuildContext context, {
  EssentialPermissionsService? service,
  bool showSkipButton = true,
}) async {
  final effectiveService = service ?? EssentialPermissionsService.instance;
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (sheetCtx) => _EssentialPermissionsModal(
      service: effectiveService,
      showSkipButton: showSkipButton,
    ),
  );
}

class _EssentialPermissionsModal extends StatefulWidget {
  final EssentialPermissionsService service;
  final bool showSkipButton;

  const _EssentialPermissionsModal({
    required this.service,
    required this.showSkipButton,
  });

  @override
  State<_EssentialPermissionsModal> createState() =>
      _EssentialPermissionsModalState();
}

class _EssentialPermissionsModalState extends State<_EssentialPermissionsModal>
    with WidgetsBindingObserver {
  AppAdaptiveColors get _c => AppAdaptiveColors.of(context);
  EssentialPermissionType? _requestingType;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.service.addListener(_onServiceChanged);
    unawaited(widget.service.refresh());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.service.removeListener(_onServiceChanged);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(widget.service.refresh());
    }
  }

  void _onServiceChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _activate(EssentialPermissionType type) async {
    if (_requestingType != null) return;
    setState(() => _requestingType = type);
    try {
      await widget.service.request(type);
    } finally {
      if (mounted) {
        setState(() => _requestingType = null);
      }
    }
  }

  IconData _iconFor(EssentialPermissionType type) {
    switch (type) {
      case EssentialPermissionType.backgroundBattery:
        return Icons.battery_saver_rounded;
      case EssentialPermissionType.bluetooth:
        return Icons.bluetooth_connected_rounded;
      case EssentialPermissionType.notificationAccess:
        return Icons.notifications_active_outlined;
      case EssentialPermissionType.locationGps:
        return Icons.gps_fixed_rounded;
    }
  }

  @override
  Widget build(BuildContext context) {
    final snapshot = widget.service.snapshot;
    final relevantTypes = widget.service.relevantPermissions;
    final totalCount = relevantTypes.length;
    final grantedCount = relevantTypes
        .where((t) => snapshot.isGranted(t))
        .length;
    final allReady = grantedCount == totalCount;
    final isIos = widget.service.isIosPlatform;

    return Container(
      key: const Key('essential_permissions_sheet'),
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
      decoration: BoxDecoration(
        color: _c.cardBg,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
        border: Border(top: BorderSide(color: _c.borderStrong)),
      ),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 38,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 14),
                  decoration: BoxDecoration(
                    color: _c.borderStrong,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              Row(
                children: [
                  Icon(
                    allReady
                        ? Icons.verified_user_rounded
                        : Icons.tune_rounded,
                    color: allReady ? _c.success : _c.accent,
                    size: 22,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Permisos esenciales para rodar',
                      style: TextStyle(
                        color: _c.textPrimary,
                        fontSize: 16.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: (allReady ? _c.success : _c.gold).withValues(
                        alpha: 0.16,
                      ),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      '$grantedCount/$totalCount activos',
                      style: TextStyle(
                        color: allReady ? _c.success : _c.gold,
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                allReady
                    ? (isIos
                          ? 'Bluetooth y GPS listos para rodar y registrar viajes con tu Tripper Pod.'
                          : 'Todo está listo para registrar viajes en segundo plano y conectarte al Tripper Pod sin cortes.')
                    : (isIos
                          ? 'Activa Bluetooth y Ubicación para conectarte al Tripper Pod y registrar tus viajes en segundo plano.'
                          : 'Activa estos permisos para evitar cortes de GPS, Bluetooth o puente de Maps/Waze con la pantalla apagada.'),
                style: TextStyle(
                  color: _c.textSecondary,
                  fontSize: 12.5,
                  height: 1.35,
                ),
              ),
              if (isIos) ...[
                const SizedBox(height: 10),
                Container(
                  key: const Key('ios_tripper_internal_map_note'),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: _c.accent.withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: _c.accent.withValues(alpha: 0.35),
                    ),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.info_outline_rounded,
                        size: 16,
                        color: _c.accent,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'En iOS, la navegación hacia el Tripper Pod funciona directamente con el mapa interno de REstelar (Apple no permite leer notificaciones de Google Maps/Waze).',
                          style: TextStyle(
                            color: _c.textSecondary,
                            fontSize: 11.5,
                            height: 1.35,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 14),
              for (final type in relevantTypes) ...[
                _buildPermissionRow(type, snapshot),
                const SizedBox(height: 10),
              ],
              const SizedBox(height: 6),
              Row(
                children: [
                  if (widget.showSkipButton && !allReady) ...[
                    Expanded(
                      child: OutlinedButton(
                        key: const Key('permissions_skip_btn'),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: _c.textSecondary,
                          side: BorderSide(color: _c.borderStrong),
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        onPressed: () async {
                          await widget.service.dismissForNow();
                          if (context.mounted) {
                            Navigator.of(context).pop();
                          }
                        },
                        child: const Text(
                          'Configurar después',
                          style: TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                  ],
                  Expanded(
                    child: ElevatedButton(
                      key: const Key('permissions_done_btn'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: allReady ? _c.success : _c.accent,
                        foregroundColor: allReady ? Colors.black : _c.onAccent,
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      onPressed: () => Navigator.of(context).pop(),
                      child: Text(
                        allReady ? '¡Todo listo!' : 'Cerrar',
                        style: const TextStyle(fontWeight: FontWeight.w800),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPermissionRow(
    EssentialPermissionType type,
    EssentialPermissionsSnapshot snapshot,
  ) {
    final granted = snapshot.isGranted(type);
    final hint = snapshot.detailHintFor(type);
    final isBusy = _requestingType == type;
    final statusColor = granted ? _c.success : _c.gold;

    return Container(
      key: ValueKey('perm_item_${type.name}'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: _c.surfaceInset,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: statusColor.withValues(alpha: granted ? 0.35 : 0.55),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: statusColor.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(_iconFor(type), color: statusColor, size: 19),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        type.title,
                        style: TextStyle(
                          color: _c.textPrimary,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Container(
                      key: ValueKey('perm_status_${type.name}'),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: statusColor.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            granted
                                ? Icons.check_circle_rounded
                                : Icons.warning_amber_rounded,
                            size: 11.5,
                            color: statusColor,
                          ),
                          const SizedBox(width: 3),
                          Text(
                            granted ? 'Activo' : 'Pendiente',
                            style: TextStyle(
                              color: statusColor,
                              fontSize: 10,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  hint ?? type.description,
                  style: TextStyle(
                    color: _c.textSecondary,
                    fontSize: 11.5,
                    height: 1.3,
                  ),
                ),
                if (!granted) ...[
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: OutlinedButton.icon(
                      key: ValueKey('activate_perm_${type.name}'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: _c.accent,
                        side: BorderSide(
                          color: _c.accent.withValues(alpha: 0.65),
                        ),
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                      onPressed: isBusy ? null : () => unawaited(_activate(type)),
                      icon: isBusy
                          ? SizedBox(
                              width: 12,
                              height: 12,
                              child: CircularProgressIndicator(
                                strokeWidth: 1.8,
                                color: _c.accent,
                              ),
                            )
                          : const Icon(Icons.bolt_rounded, size: 14),
                      label: Text(
                        isBusy ? 'Abriendo...' : 'Activar',
                        style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
