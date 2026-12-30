import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../../../app/theme/app_adaptive_colors.dart';
import '../../../../app/theme/app_colors.dart';
import '../../alerts/tripper_alert_event.dart';
import '../../alerts/tripper_alert_mappings.dart';
import '../../domain/services/tripper_ble_service.dart';
import '../../domain/services/tripper_protocol.dart';
import '../../infrastructure/services/flutter_blue_plus_tripper_service.dart';

/// Panel temporal de pruebas físicas de señalética para el Tripper Pod.
///
/// Restringido EXCLUSIVAMENTE al correo administrador autorizado
/// (`jpsuarez40@gmail.com`, normalizado en minúsculas y sin espacios).
/// Para cualquier otro usuario o sesión cerrada no se renderiza nada.
class AdminTripperSignageTestPanel extends StatefulWidget {
  static const String allowedAdminEmail = 'jpsuarez40@gmail.com';

  /// Retorna `true` únicamente si [email] coincide con la cuenta admin autorizada.
  static bool isAuthorizedAdminEmail(String? email) =>
      email?.trim().toLowerCase() == allowedAdminEmail;

  final String? currentUserEmail;
  final TripperBleService bleService;
  final Duration holdDuration;
  final Duration refreshInterval;

  const AdminTripperSignageTestPanel({
    super.key,
    required this.currentUserEmail,
    required this.bleService,
    this.holdDuration = const Duration(seconds: 15),
    this.refreshInterval = const Duration(seconds: 3),
  });

  @override
  State<AdminTripperSignageTestPanel> createState() =>
      _AdminTripperSignageTestPanelState();
}

class _AdminTripperSignageTestPanelState
    extends State<AdminTripperSignageTestPanel> {
  Timer? _refreshTimer;
  Timer? _expiryTimer;
  String? _activeLabel;
  String? _activeCodeSummary;
  String? _lastSentHex;
  bool _isHolding = false;

  @override
  void dispose() {
    _cancelTimers();
    super.dispose();
  }

  void _cancelTimers() {
    _refreshTimer?.cancel();
    _refreshTimer = null;
    _expiryTimer?.cancel();
    _expiryTimer = null;
  }

  Future<bool> _transmitPacket(
    Uint8List packet, {
    required String description,
  }) async {
    final ble = widget.bleService;
    if (ble is FlutterBluePlusTripperService) {
      return ble.sendOverlayPacketDirect(packet, description: description);
    }
    return ble.sendRawPacket(packet);
  }

  Future<void> _sendSignageTest({
    required String label,
    required String codeSummary,
    required Uint8List packet,
  }) async {
    if (!AdminTripperSignageTestPanel.isAuthorizedAdminEmail(
      widget.currentUserEmail,
    )) {
      return;
    }

    if (!widget.bleService.currentState.isReadyForNavigation) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Conecta el Tripper Pod primero'),
          backgroundColor: AppColors.deepBlue,
        ),
      );
      return;
    }

    _cancelTimers();
    final hex = TripperProtocol.toHexString(packet);
    setState(() {
      _activeLabel = label;
      _activeCodeSummary = codeSummary;
      _lastSentHex = hex;
      _isHolding = true;
    });

    await _transmitPacket(packet, description: 'ADMIN_SIGNAGE_TEST: $label');
    if (!mounted) return;

    // Mantener visible ~15 s con refresh cada ~3 s (evita watchdog de 5 s del Pod)
    _refreshTimer = Timer.periodic(widget.refreshInterval, (_) {
      if (!mounted || !widget.bleService.currentState.isReadyForNavigation) {
        _cancelTimers();
        if (mounted) setState(() => _isHolding = false);
        return;
      }
      unawaited(
        _transmitPacket(
          packet,
          description: 'ADMIN_SIGNAGE_REFRESH: $label',
        ),
      );
    });

    _expiryTimer = Timer(widget.holdDuration, () {
      _cancelTimers();
      if (mounted) {
        setState(() => _isHolding = false);
      }
    });
  }

  Future<void> _returnToClock() async {
    if (!AdminTripperSignageTestPanel.isAuthorizedAdminEmail(
      widget.currentUserEmail,
    )) {
      return;
    }

    _cancelTimers();
    if (!widget.bleService.currentState.isReadyForNavigation) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Conecta el Tripper Pod primero'),
          backgroundColor: AppColors.deepBlue,
        ),
      );
      return;
    }

    final timePacket = TripperProtocol.buildSetTimeNowPacket();
    final hex = TripperProtocol.toHexString(timePacket);
    setState(() {
      _activeLabel = 'Volver a reloj (CMD_SET_TIME)';
      _activeCodeSummary = '0x50 · Reloj nativo';
      _lastSentHex = hex;
      _isHolding = false;
    });

    widget.bleService.clearActiveNavPacket(
      reason: 'Admin signage test: volver a reloj',
    );
    await _transmitPacket(
      timePacket,
      description: 'ADMIN_SIGNAGE_RETURN_TO_CLOCK (CMD_SET_TIME)',
    );
    await widget.bleService.stopNavigation();
  }

  @override
  Widget build(BuildContext context) {
    if (!AdminTripperSignageTestPanel.isAuthorizedAdminEmail(
      widget.currentUserEmail,
    )) {
      return const SizedBox.shrink();
    }

    final c = context.adaptiveColors;
    final isConnected = widget.bleService.currentState.isReadyForNavigation;

    return Material(
      key: const Key('admin_tripper_signage_test_panel'),
      color: c.cardBg,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: c.gold.withValues(alpha: 0.55),
          width: 1.2,
        ),
      ),
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          key: const Key('admin_tripper_signage_expansion_tile'),
          tilePadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
          childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
          leading: Icon(Icons.science_rounded, color: c.gold, size: 22),
          title: Text(
            'Pruebas de Señalética Tripper (Solo Admin)',
            style: TextStyle(
              color: c.textPrimary,
              fontSize: 13.5,
              fontWeight: FontWeight.w800,
            ),
          ),
          subtitle: Text(
            isConnected
                ? 'Pod conectado · Retención ${widget.holdDuration.inSeconds} s (refresh cada ${widget.refreshInterval.inSeconds} s)'
                : 'Conecta el Tripper Pod para fotografiar cada símbolo',
            style: TextStyle(
              color: isConnected ? c.success : c.textSecondary,
              fontSize: 11.5,
            ),
          ),
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _buildTestButton(
                  key: const Key('admin_signage_btn_call'),
                  icon: Icons.call_rounded,
                  label: 'Llamada (111 m)',
                  accent: c.accent,
                  onPressed: () => _sendSignageTest(
                    label: 'Llamada entrante',
                    codeSummary: '111 m · Byte[2]=0x1C · Byte[6]=0x50 (4+destello) · Byte[7]=0x3C',
                    packet: TripperAlertMappings.buildAlertPacket(
                      TripperAlertType.incomingCall,
                    ),
                  ),
                ),
                _buildTestButton(
                  key: const Key('admin_signage_btn_message'),
                  icon: Icons.chat_bubble_outline_rounded,
                  label: 'Mensaje / WA (222 m)',
                  accent: c.accent,
                  onPressed: () => _sendSignageTest(
                    label: 'Mensaje / WhatsApp',
                    codeSummary: '222 m · Byte[2]=0x45 · Byte[6]=0x30 (3 sólidas) · Byte[7]=0xFF',
                    packet: TripperAlertMappings.buildAlertPacket(
                      TripperAlertType.priorityMessage,
                    ),
                  ),
                ),
                _buildTestButton(
                  key: const Key('admin_signage_btn_weather'),
                  icon: Icons.thunderstorm_rounded,
                  label: 'Lluvia / Clima (777 m)',
                  accent: c.accent,
                  onPressed: () => _sendSignageTest(
                    label: 'Lluvia fuerte / Clima',
                    codeSummary: '777 m · Byte[2]=0x3C · Byte[6]=0x40 (4 sólidas) · Byte[7]=0x3C',
                    packet: TripperAlertMappings.buildAlertPacket(
                      TripperAlertType.severeWeather,
                    ),
                  ),
                ),
                _buildTestButton(
                  key: const Key('admin_signage_btn_hazard'),
                  icon: Icons.warning_amber_rounded,
                  label: 'Accidente / Peligro (999 m)',
                  accent: c.gold,
                  onPressed: () => _sendSignageTest(
                    label: 'Accidente / Peligro en vía',
                    codeSummary: '999 m · Byte[2]=0x1C · Byte[6]=0x50 (4+destello) · Byte[7]=0x3C',
                    packet: TripperAlertMappings.buildAlertPacket(
                      TripperAlertType.roadHazard,
                    ),
                  ),
                ),
                _buildTestButton(
                  key: const Key('admin_signage_btn_radar'),
                  icon: Icons.speed_rounded,
                  label: 'Policía / Radar (555 m)',
                  accent: c.gold,
                  onPressed: () => _sendSignageTest(
                    label: 'Policía / Radar (Waze)',
                    codeSummary: '555 m (radar 333 m) · Byte[2]=0x09 · Byte[6]=0x40 · Byte[7]=0x3C',
                    packet: TripperAlertMappings.buildRadarTestPacket(
                      distanceMeters: 555,
                      radarDistanceMeters: 333,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                key: const Key('admin_signage_btn_clock'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: c.textPrimary,
                  side: BorderSide(color: c.borderStrong),
                  padding: const EdgeInsets.symmetric(vertical: 11),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                icon: const Icon(Icons.access_time_rounded, size: 18),
                label: const Text(
                  'Volver a reloj (Limpiar pantalla)',
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                ),
                onPressed: _returnToClock,
              ),
            ),
            if (_lastSentHex != null) ...[
              const SizedBox(height: 12),
              Container(
                key: const Key('admin_signage_hex_output'),
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: c.isDark
                      ? Colors.black.withValues(alpha: 0.45)
                      : c.surfaceInset,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: c.border),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            _activeLabel ?? '',
                            style: TextStyle(
                              color: c.textPrimary,
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                        if (_isHolding)
                          Text(
                            'ACTIVA (15 s)',
                            style: TextStyle(
                              color: c.success,
                              fontSize: 10.5,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                      ],
                    ),
                    if (_activeCodeSummary != null) ...[
                      const SizedBox(height: 3),
                      Text(
                        _activeCodeSummary!,
                        style: TextStyle(
                          color: c.textSecondary,
                          fontSize: 11,
                        ),
                      ),
                    ],
                    const SizedBox(height: 6),
                    SelectableText(
                      _lastSentHex!,
                      style: TextStyle(
                        color: c.accent,
                        fontFamily: 'monospace',
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildTestButton({
    required Key key,
    required IconData icon,
    required String label,
    required Color accent,
    required VoidCallback onPressed,
  }) {
    return ElevatedButton.icon(
      key: key,
      style: ElevatedButton.styleFrom(
        backgroundColor: accent.withValues(alpha: 0.16),
        foregroundColor: accent,
        elevation: 0,
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(color: accent.withValues(alpha: 0.5)),
        ),
      ),
      icon: Icon(icon, size: 16),
      label: Text(
        label,
        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
      ),
      onPressed: onPressed,
    );
  }
}
