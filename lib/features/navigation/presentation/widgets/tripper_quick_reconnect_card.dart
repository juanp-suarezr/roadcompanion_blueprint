import 'dart:async';
import 'package:flutter/material.dart';

import '../../../../app/theme/app_colors.dart';
import '../../domain/entities/paired_tripper_device.dart';
import '../../infrastructure/services/tripper_reconnection_coordinator.dart';
import 'tripper_signage_guide_sheet.dart';

/// Tarjeta destacada de reconexión rápida (1 toque) hacia el último Tripper Pod
/// emparejado, evitando el escaneo BLE general de dispositivos cercanos.
class TripperQuickReconnectCard extends StatelessWidget {
  final PairedTripperDevice device;
  final bool isConnecting;
  final String? statusMessage;
  final VoidCallback onReconnectPressed;

  const TripperQuickReconnectCard({
    super.key,
    required this.device,
    required this.isConnecting,
    required this.onReconnectPressed,
    this.statusMessage,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isDark
            ? AppColors.primaryGold.withValues(alpha: 0.10)
            : AppColors.primaryGold.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: AppColors.primaryGold.withValues(alpha: 0.55),
          width: 1.2,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: AppColors.primaryGold.withValues(alpha: 0.2),
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.bluetooth_connected_rounded,
                  color: AppColors.primaryGold,
                  size: 18,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      device.displayName,
                      style: TextStyle(
                        color: isDark
                            ? AppColors.textPrimary
                            : theme.colorScheme.onSurface,
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Tripper guardado • ${device.deviceId}',
                      style: TextStyle(
                        color: isDark
                            ? AppColors.textSecondary
                            : AppColors.secondaryTextLight,
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                key: const Key('tripper_card_signage_guide_btn'),
                tooltip: '¿Qué significa cada símbolo en mi Tripper?',
                icon: Icon(
                  Icons.help_outline_rounded,
                  size: 20,
                  color: isDark ? AppColors.cyanLuminous : AppColors.deepBlue,
                ),
                onPressed: () => TripperSignageGuideSheet.show(context),
              ),
            ],
          ),
          if (statusMessage != null && statusMessage!.trim().isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              statusMessage!,
              style: TextStyle(
                color: isDark
                    ? AppColors.textSecondary
                    : AppColors.secondaryTextLight,
                fontSize: 11.5,
                height: 1.3,
              ),
            ),
          ],
          const SizedBox(height: 12),
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.primaryGold,
              foregroundColor: Colors.black,
              minimumSize: const Size.fromHeight(44),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            icon: isConnecting
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.black,
                    ),
                  )
                : const Icon(Icons.flash_on_rounded, size: 18),
            label: Text(
              isConnecting
                  ? 'Reconectando a ${device.displayName}...'
                  : 'Reconectar a mi Tripper',
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
            ),
            onPressed: isConnecting ? null : onReconnectPressed,
          ),
        ],
      ),
    );
  }
}

/// Sección autónoma para [HomeScreen] que muestra [TripperQuickReconnectCard]
/// cuando existe un [PairedTripperDevice] guardado, está desconectado y el
/// Bluetooth del teléfono está encendido. Si se proporciona [fallbackBanner],
/// lo muestra únicamente cuando la tarjeta de reconexión rápida NO es visible,
/// evitando duplicar dos tarjetas Bluetooth seguidas.
class HomeTripperQuickReconnectSection extends StatefulWidget {
  final TripperReconnectionCoordinator? coordinator;
  final Widget? fallbackBanner;

  const HomeTripperQuickReconnectSection({
    super.key,
    this.coordinator,
    this.fallbackBanner,
  });

  @override
  State<HomeTripperQuickReconnectSection> createState() =>
      _HomeTripperQuickReconnectSectionState();
}

class _HomeTripperQuickReconnectSectionState
    extends State<HomeTripperQuickReconnectSection> {
  late final TripperReconnectionCoordinator _coordinator;
  bool _isBluetoothOn = false;
  bool _checkingBt = false;

  @override
  void initState() {
    super.initState();
    _coordinator = widget.coordinator ?? TripperReconnectionCoordinator.instance;
    _coordinator.addListener(_onCoordinatorChanged);
    unawaited(_initAndCheck());
  }

  Future<void> _initAndCheck() async {
    if (!_coordinator.isInitialized) {
      await _coordinator.initialize();
    }
    await _refreshBluetoothAvailability();
  }

  void _onCoordinatorChanged() {
    if (!mounted) return;
    if (_coordinator.primaryDevice != null && !_coordinator.isConnected) {
      unawaited(_refreshBluetoothAvailability());
    }
    setState(() {});
  }

  Future<void> _refreshBluetoothAvailability() async {
    if (_checkingBt || _coordinator.primaryDevice == null) return;
    _checkingBt = true;
    try {
      final avail = await _coordinator.bleService
          .isBluetoothAvailable()
          .timeout(
            const Duration(milliseconds: 500),
            onTimeout: () => false,
          );
      if (mounted && avail != _isBluetoothOn) {
        setState(() => _isBluetoothOn = avail);
      }
    } catch (_) {
      if (mounted && _isBluetoothOn) {
        setState(() => _isBluetoothOn = false);
      }
    } finally {
      _checkingBt = false;
    }
  }

  @override
  void dispose() {
    _coordinator.removeListener(_onCoordinatorChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Si el Tripper ya está conectado, el indicador sutil superior refleja el estado
    // y se evita mostrar el banner de "Pantalla externa: No conectada".
    if (_coordinator.isConnected) {
      return const SizedBox.shrink();
    }

    final device = _coordinator.primaryDevice;
    if (device == null || !_isBluetoothOn) {
      return widget.fallbackBanner ?? const SizedBox.shrink();
    }

    final topPadding = widget.fallbackBanner != null ? 0.0 : 12.0;
    return Padding(
      padding: EdgeInsets.only(top: topPadding),
      child: TripperQuickReconnectCard(
        device: device,
        isConnecting: _coordinator.isConnecting,
        statusMessage: _coordinator.lastReconnectMessage,
        onReconnectPressed: () {
          unawaited(_coordinator.reconnectPrimaryDevice());
        },
      ),
    );
  }
}
