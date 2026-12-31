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

/// Entrada de sonda visual para recorrer opcodes candidatos del Tripper Pod
/// (excluyendo flechas de giro estándar) desde el panel exclusivo de administrador.
class TripperOpcodeProbeEntry {
  final int opcode;
  final String protocolName;
  final String statusTag;
  final int? probeDistanceMeters;

  const TripperOpcodeProbeEntry({
    required this.opcode,
    required this.protocolName,
    required this.statusTag,
    this.probeDistanceMeters = 555,
  });

  String get hexCode =>
      '0x${opcode.toRadixString(16).toUpperCase().padLeft(2, '0')}';

  /// Construye la trama de 20 bytes con CRC-16 válido para probar este opcode en el Pod.
  Uint8List buildProbePacket({bool nightMode = false}) {
    if (opcode == 0x41) {
      return TripperProtocol.buildCompassPacket(0, nightMode);
    }
    final dist = probeDistanceMeters ?? 0;
    final byte6 = (0x40 + (nightMode ? 1 : 0)) & 0xFF;
    return TripperProtocol.buildNavPacket(
      maneuver: opcode,
      distanceMeters: dist,
      nextManeuver: TripperProtocol.nextManeuverNone,
      byte6: byte6,
      nightMode: nightMode,
    );
  }
}

/// Panel temporal de pruebas físicas de señalética para el Tripper Pod.
///
/// Restringido EXCLUSIVAMENTE al correo administrador autorizado
/// (`jpsuarez40@gmail.com`, normalizado en minúsculas y sin espacios).
/// Para cualquier otro usuario o sesión cerrada no se renderiza nada.
class AdminTripperSignageTestPanel extends StatefulWidget {
  static const String allowedAdminEmail = 'jpsuarez40@gmail.com';

  /// Catálogo ordenado de opcodes no-flecha (`0x3A`..`0x4A` y demás documentados/no confirmados)
  /// para explorar visualmente en hardware real en busca de un ícono de Policía/Radar.
  static const List<TripperOpcodeProbeEntry> explorerOpcodes = [
    TripperOpcodeProbeEntry(
      opcode: 0x3A,
      protocolName: 'unconfirmed_0x3A',
      statusTag: 'unconfirmed · rango 0x3A–0x4A',
    ),
    TripperOpcodeProbeEntry(
      opcode: 0x3B,
      protocolName: 'unconfirmed_0x3B',
      statusTag: 'unconfirmed · rango 0x3A–0x4A',
    ),
    TripperOpcodeProbeEntry(
      opcode: TripperProtocol.maneuverDepart, // 0x3C
      protocolName: 'maneuverDepart',
      statusTag: 'documented · pin rojo',
    ),
    TripperOpcodeProbeEntry(
      opcode: TripperProtocol.maneuverUTurnCounterClockwise, // 0x3D
      protocolName: 'maneuverUTurnCounterClockwise',
      statusTag: 'documented · retorno CCW',
    ),
    TripperOpcodeProbeEntry(
      opcode: TripperAlertMappings.severeWeatherOpcode, // 0x3E
      protocolName: 'severeWeather_0x3E',
      statusTag: 'confirmed · ferry/barco rojo sobre olas (Lluvia 777 m)',
      probeDistanceMeters: 777,
    ),
    TripperOpcodeProbeEntry(
      opcode: 0x3F,
      protocolName: 'unconfirmed_0x3F',
      statusTag: 'unconfirmed · rango 0x3A–0x4A',
    ),
    TripperOpcodeProbeEntry(
      opcode: 0x40,
      protocolName: 'unconfirmed_0x40',
      statusTag: 'unconfirmed · rango 0x40–0x4A',
    ),
    TripperOpcodeProbeEntry(
      opcode: 0x41,
      protocolName: 'compassPacket_0x41',
      statusTag: 'documented · brújula (sin distancia)',
      probeDistanceMeters: null,
    ),
    TripperOpcodeProbeEntry(
      opcode: 0x42,
      protocolName: 'unconfirmed_0x42',
      statusTag: 'unconfirmed · rango 0x40–0x4A',
    ),
    TripperOpcodeProbeEntry(
      opcode: TripperAlertMappings.policeRadarOpcode, // 0x43
      protocolName: 'policeRadar_0x43',
      statusTag: 'confirmed · solo número sin flecha (código 911)',
      probeDistanceMeters: TripperAlertMappings.policeRadarDistanceCodeMeters,
    ),
    TripperOpcodeProbeEntry(
      opcode: 0x44,
      protocolName: 'unconfirmed_0x44',
      statusTag: 'unconfirmed · rango 0x40–0x4A',
    ),
    TripperOpcodeProbeEntry(
      opcode: TripperProtocol.maneuverRouteStarted, // 0x45
      protocolName: 'maneuverRouteStarted',
      statusTag: 'documented · ondas/señal roja',
    ),
    TripperOpcodeProbeEntry(
      opcode: 0x46,
      protocolName: 'unconfirmed_0x46',
      statusTag: 'unconfirmed · rango 0x40–0x4A',
    ),
    TripperOpcodeProbeEntry(
      opcode: 0x47,
      protocolName: 'unconfirmed_0x47',
      statusTag: 'unconfirmed · rango 0x40–0x4A',
    ),
    TripperOpcodeProbeEntry(
      opcode: 0x48,
      protocolName: 'unconfirmed_0x48',
      statusTag: 'unconfirmed · rango 0x40–0x4A',
    ),
    TripperOpcodeProbeEntry(
      opcode: 0x49,
      protocolName: 'unconfirmed_0x49',
      statusTag: 'unconfirmed · rango 0x40–0x4A',
    ),
    TripperOpcodeProbeEntry(
      opcode: 0x4A,
      protocolName: 'unconfirmed_0x4A',
      statusTag: 'unconfirmed · rango 0x40–0x4A',
    ),
    TripperOpcodeProbeEntry(
      opcode: TripperProtocol.maneuverDestination, // 0x00
      protocolName: 'maneuverDestination',
      statusTag: 'documented · destino/bandera',
    ),
    TripperOpcodeProbeEntry(
      opcode: TripperProtocol.maneuverDestinationLeft, // 0x01
      protocolName: 'maneuverDestinationLeft',
      statusTag: 'documented · destino izquierda',
    ),
    TripperOpcodeProbeEntry(
      opcode: TripperProtocol.maneuverDestinationRight, // 0x02
      protocolName: 'maneuverDestinationRight',
      statusTag: 'documented · destino derecha',
    ),
    TripperOpcodeProbeEntry(
      opcode: 0x1B,
      protocolName: 'unconfirmed_0x1B',
      statusTag: 'unconfirmed · bloque 0x1B–0x1F',
    ),
    TripperOpcodeProbeEntry(
      opcode: TripperProtocol.maneuverReRouting, // 0x1C
      protocolName: 'maneuverReRouting',
      statusTag: 'documented · brújula aguja roja',
    ),
    TripperOpcodeProbeEntry(
      opcode: 0x1D,
      protocolName: 'unconfirmed_0x1D',
      statusTag: 'unconfirmed · bloque 0x1B–0x1F',
    ),
    TripperOpcodeProbeEntry(
      opcode: 0x1E,
      protocolName: 'unconfirmed_0x1E',
      statusTag: 'unconfirmed · bloque 0x1B–0x1F',
    ),
    TripperOpcodeProbeEntry(
      opcode: 0x1F,
      protocolName: 'unconfirmed_0x1F',
      statusTag: 'unconfirmed · bloque 0x1B–0x1F',
    ),
    TripperOpcodeProbeEntry(
      opcode: TripperProtocol.nextKeepLeftGeneric, // 0x2B
      protocolName: 'nextKeepLeftGeneric',
      statusTag: 'documented (byte[7]) · prueba en byte[2]',
    ),
    TripperOpcodeProbeEntry(
      opcode: TripperProtocol.nextKeepRightGeneric, // 0x2C
      protocolName: 'nextKeepRightGeneric',
      statusTag: 'documented (byte[7]) · prueba en byte[2]',
    ),
  ];

  /// Retorna `true` únicamente si [email] coincide con la cuenta admin autorizada.
  static bool isAuthorizedAdminEmail(String? email) =>
      email?.trim().toLowerCase() == allowedAdminEmail;

  final String? currentUserEmail;
  final TripperBleService bleService;
  final Duration holdDuration;
  final Duration explorerHoldDuration;
  final Duration refreshInterval;

  const AdminTripperSignageTestPanel({
    super.key,
    required this.currentUserEmail,
    required this.bleService,
    this.holdDuration = const Duration(seconds: 15),
    this.explorerHoldDuration = const Duration(seconds: 10),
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
  int _activeHoldSeconds = 15;
  int _explorerIndex = 0;

  TripperOpcodeProbeEntry get _currentExplorerEntry =>
      AdminTripperSignageTestPanel.explorerOpcodes[_explorerIndex];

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
    Duration? durationOverride,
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

    final hold = durationOverride ?? widget.holdDuration;
    _cancelTimers();
    final hex = TripperProtocol.toHexString(packet);
    setState(() {
      _activeLabel = label;
      _activeCodeSummary = codeSummary;
      _lastSentHex = hex;
      _isHolding = true;
      _activeHoldSeconds = hold.inSeconds;
    });

    await _transmitPacket(packet, description: 'ADMIN_SIGNAGE_TEST: $label');
    if (!mounted) return;

    // Mantener visible durante `hold` con refresh periódico (evita watchdog de 5 s del Pod)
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

    _expiryTimer = Timer(hold, () {
      _cancelTimers();
      if (mounted) {
        setState(() => _isHolding = false);
      }
    });
  }

  Future<void> _sendCurrentExplorerOpcode() async {
    if (!AdminTripperSignageTestPanel.isAuthorizedAdminEmail(
      widget.currentUserEmail,
    )) {
      return;
    }
    final entry = _currentExplorerEntry;
    final packet = entry.buildProbePacket();
    final distLabel = entry.probeDistanceMeters != null
        ? '${entry.probeDistanceMeters} m'
        : 'sin distancia';
    await _sendSignageTest(
      label: 'Explorador · ${entry.hexCode} (${entry.protocolName})',
      codeSummary:
          'Byte[2]=${entry.hexCode} · ${entry.protocolName} · $distLabel · ${entry.statusTag}',
      packet: packet,
      durationOverride: widget.explorerHoldDuration,
    );
  }

  Future<void> _stepExplorer(int delta) async {
    if (!AdminTripperSignageTestPanel.isAuthorizedAdminEmail(
      widget.currentUserEmail,
    )) {
      return;
    }
    final total = AdminTripperSignageTestPanel.explorerOpcodes.length;
    setState(() {
      _explorerIndex = (_explorerIndex + delta + total) % total;
    });
    if (widget.bleService.currentState.isReadyForNavigation) {
      await _sendCurrentExplorerOpcode();
    }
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
                  label: 'Llamada (111 m · 0x1C)',
                  accent: c.accent,
                  onPressed: () => _sendSignageTest(
                    label: 'Llamada entrante (Brújula roja)',
                    codeSummary:
                        '111 m · Byte[2]=0x1C (brújula aguja roja) · Byte[6]=0x50 (4+destello) · Byte[7]=0x3C',
                    packet: TripperAlertMappings.buildAlertPacket(
                      TripperAlertType.incomingCall,
                    ),
                  ),
                ),
                _buildTestButton(
                  key: const Key('admin_signage_btn_message'),
                  icon: Icons.chat_bubble_outline_rounded,
                  label: 'Mensaje / WA (222 m · 0x1C)',
                  accent: c.accent,
                  onPressed: () => _sendSignageTest(
                    label: 'Mensaje / WhatsApp (Brújula roja)',
                    codeSummary:
                        '222 m · Byte[2]=0x1C (brújula aguja roja) · Byte[6]=0x30 (3 sólidas) · Byte[7]=0xFF',
                    packet: TripperAlertMappings.buildAlertPacket(
                      TripperAlertType.priorityMessage,
                    ),
                  ),
                ),
                _buildTestButton(
                  key: const Key('admin_signage_btn_weather'),
                  icon: Icons.thunderstorm_rounded,
                  label: 'Lluvia / Clima (777 m · 0x3E)',
                  accent: c.accent,
                  onPressed: () => _sendSignageTest(
                    label: 'Lluvia fuerte / Clima (Ferry rojo sobre olas)',
                    codeSummary:
                        '777 m · Byte[2]=0x3E (ferry rojo sobre olas) · Byte[6]=0x40 (4 sólidas) · Byte[7]=0xFF',
                    packet: TripperAlertMappings.buildAlertPacket(
                      TripperAlertType.severeWeather,
                    ),
                  ),
                ),
                _buildTestButton(
                  key: const Key('admin_signage_btn_hazard'),
                  icon: Icons.warning_amber_rounded,
                  label: 'Accidente / Peligro (999 m · 0x45)',
                  accent: c.gold,
                  onPressed: () => _sendSignageTest(
                    label: 'Accidente / Peligro (Ondas/señal roja)',
                    codeSummary:
                        '999 m · Byte[2]=0x45 (ondas/señal roja) · Byte[6]=0x50 (4+destello) · Byte[7]=0x3C',
                    packet: TripperAlertMappings.buildAlertPacket(
                      TripperAlertType.roadHazard,
                    ),
                  ),
                ),
                _buildTestButton(
                  key: const Key('admin_signage_btn_radar'),
                  icon: Icons.speed_rounded,
                  label: 'Policía / Radar (911 m · 0x43)',
                  accent: c.gold,
                  onPressed: () => _sendSignageTest(
                    label: 'Policía / Radar (Solo número 911)',
                    codeSummary:
                        '911 m · Byte[2]=0x43 (solo número, sin flecha) · Byte[6]=0x40 · Byte[7]=0xFF',
                    packet: TripperAlertMappings.buildRadarTestPacket(),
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
            const SizedBox(height: 12),
            _buildOpcodeExplorerSection(c),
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
                            'ACTIVA ($_activeHoldSeconds s)',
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

  Widget _buildOpcodeExplorerSection(AppAdaptiveColors c) {
    final entry = _currentExplorerEntry;
    final total = AdminTripperSignageTestPanel.explorerOpcodes.length;
    final distText = entry.probeDistanceMeters != null
        ? '${entry.probeDistanceMeters} m'
        : 'Sin distancia';

    return Material(
      key: const Key('admin_opcode_explorer_section'),
      color: c.surfaceInset,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: c.border),
      ),
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          key: const Key('admin_opcode_explorer_tile'),
          tilePadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
          childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          leading: Icon(Icons.radar_rounded, color: c.accent, size: 20),
          title: Text(
            'Explorador de íconos (Buscar Policía/Radar)',
            style: TextStyle(
              color: c.textPrimary,
              fontSize: 12.5,
              fontWeight: FontWeight.w800,
            ),
          ),
          subtitle: Text(
            'Recorre opcodes no-flecha (${widget.explorerHoldDuration.inSeconds} s c/u) · ${_explorerIndex + 1}/$total',
            style: TextStyle(color: c.textSecondary, fontSize: 11),
          ),
          children: [
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: c.cardBg,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: c.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        key: const Key('admin_opcode_current_hex'),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: c.accent.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: c.accent.withValues(alpha: 0.5),
                          ),
                        ),
                        child: Text(
                          'Byte [2] = ${entry.hexCode}',
                          style: TextStyle(
                            color: c.accent,
                            fontFamily: 'monospace',
                            fontSize: 12,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          entry.protocolName,
                          key: const Key('admin_opcode_current_name'),
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: c.textPrimary,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      Text(
                        '${_explorerIndex + 1}/$total',
                        style: TextStyle(
                          color: c.textMuted,
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 5),
                  Text(
                    'Distancia: $distText · ${entry.statusTag}',
                    style: TextStyle(color: c.textSecondary, fontSize: 11),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    key: const Key('admin_opcode_prev_btn'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: c.textPrimary,
                      side: BorderSide(color: c.borderStrong),
                      padding: const EdgeInsets.symmetric(vertical: 9),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(9),
                      ),
                    ),
                    icon: const Icon(Icons.chevron_left_rounded, size: 18),
                    label: const Text(
                      'Anterior',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                    ),
                    onPressed: () => _stepExplorer(-1),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: ElevatedButton.icon(
                    key: const Key('admin_opcode_send_btn'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: c.accent.withValues(alpha: 0.18),
                      foregroundColor: c.accent,
                      elevation: 0,
                      padding: const EdgeInsets.symmetric(vertical: 9),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(9),
                        side: BorderSide(color: c.accent.withValues(alpha: 0.55)),
                      ),
                    ),
                    icon: const Icon(Icons.send_rounded, size: 15),
                    label: Text(
                      'Enviar (${widget.explorerHoldDuration.inSeconds} s)',
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    onPressed: _sendCurrentExplorerOpcode,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    key: const Key('admin_opcode_next_btn'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: c.textPrimary,
                      side: BorderSide(color: c.borderStrong),
                      padding: const EdgeInsets.symmetric(vertical: 9),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(9),
                      ),
                    ),
                    icon: const Icon(Icons.chevron_right_rounded, size: 18),
                    label: const Text(
                      'Siguiente',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                    ),
                    onPressed: () => _stepExplorer(1),
                  ),
                ),
              ],
            ),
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
