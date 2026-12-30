import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:geolocator/geolocator.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../../../app/state/app_settings_state.dart';
import '../../../../app/theme/app_colors.dart';
import '../../../../app/theme/app_adaptive_colors.dart';
import '../../../../core/network/auth_service.dart';
import '../../../../core/services/app_diagnostic_report_service.dart';
import '../../../../core/services/persistent_diagnostic_log_store.dart';
import '../../../bridge/infrastructure/services/bridge_native_channel.dart';
import '../../../fuel_tracker/domain/services/trip_distance_tracker.dart';
import '../../domain/entities/tripper_connection_state.dart';
import '../../domain/entities/tripper_device.dart';
import '../../domain/entities/tripper_gatt_info.dart';
import '../../domain/repositories/paired_device_repository.dart';
import '../../domain/services/navigation_diagnostic_logger.dart';
import '../../domain/services/tripper_ble_service.dart';
import '../../domain/services/tripper_device_sorter.dart';
import '../../domain/services/tripper_protocol.dart';
import '../../domain/services/voice_navigation_service.dart';
import '../../domain/services/navigation_simulator_service.dart';
import '../../infrastructure/repositories/shared_preferences_paired_device_repository.dart';
import '../../infrastructure/services/flutter_blue_plus_tripper_service.dart';
import '../../infrastructure/services/navigation_instruction_bridge.dart';
import '../../infrastructure/services/tripper_reconnection_coordinator.dart';
import '../state/gpx_route_tracker.dart';
import '../widgets/admin_tripper_signage_test_panel.dart';
import '../widgets/background_tracking_info_dialog.dart';
import '../widgets/navigation_simulation_panel.dart';
import '../widgets/tripper_connected_badge.dart';
import '../widgets/tripper_quick_reconnect_card.dart';
import '../widgets/tripper_signage_guide_sheet.dart';

/// Pantalla de laboratorio y diagnóstico experimental para GPS en segundo plano,
/// audio TTS y comunicación BLE con el Royal Enfield Tripper Pod.
class TripperDiagnosticScreen extends StatefulWidget {
  final GpxRouteTracker? activeTracker;
  final TripperBleService bleService;
  final VoiceNavigationService? voiceService;
  final NavigationInstructionBridge? navigationBridge;
  final NavigationSimulatorService? simulatorService;
  final PairedDeviceRepository? pairedDeviceRepository;
  final TripperReconnectionCoordinator? reconnectionCoordinator;
  final AuthService? authService;
  final bool autoCheckHardware;
  final bool? developerModeOverride;

  const TripperDiagnosticScreen({
    super.key,
    this.activeTracker,
    required this.bleService,
    this.voiceService,
    this.navigationBridge,
    this.simulatorService,
    this.pairedDeviceRepository,
    this.reconnectionCoordinator,
    this.authService,
    this.autoCheckHardware = true,
    this.developerModeOverride,
  });

  @override
  State<TripperDiagnosticScreen> createState() =>
      _TripperDiagnosticScreenState();
}

class _TripperDiagnosticScreenState extends State<TripperDiagnosticScreen> {
  AppAdaptiveColors get _c => AppAdaptiveColors.of(context);
  late TripperConnectionState _connectionState;
  List<TripperDevice> _devices = [];
  List<TripperGattService> _gattServices = [];
  List<String> _logs = [];
  final ScrollController _logScrollController = ScrollController();

  // Estados de permisos y hardware
  bool _isCheckingPermissions = false;
  LocationPermission _locationPermission = LocationPermission.unableToDetermine;
  bool _isGpsServiceEnabled = false;
  bool _isBluetoothAvailable = false;
  PermissionStatus _bleScanStatus = PermissionStatus.denied;
  PermissionStatus _bleConnectStatus = PermissionStatus.denied;
  BluetoothAdapterState _adapterState = BluetoothAdapterState.unknown;
  BridgePermissionStatus _notificationPermissionStatus =
      BridgePermissionStatus.unknown;
  final BridgeNativeChannel _nativeChannel = BridgeNativeChannel();

  // Puente Waze / Maps -> Tripper
  late final NavigationInstructionBridge _bridge;
  bool _ownsBridge = false;
  StreamSubscription? _bridgeSub;
  Timer? _telemetryTimer;

  // Simulador de Navegación Determinista
  late final NavigationSimulatorService _simulator;
  bool _ownsSimulator = false;

  // Coordinador de dispositivos emparejados y reconexión rápida
  late final TripperReconnectionCoordinator _reconnectionCoordinator;
  bool _ownsReconnectionCoordinator = false;
  late final AuthService _authService;

  // Estado de voz
  bool _isTestingVoice = false;
  String? _voiceTestResult;
  String? _scanError;

  StreamSubscription? _stateSub;
  StreamSubscription? _devicesSub;
  StreamSubscription? _gattSub;
  StreamSubscription? _logSub;
  StreamSubscription? _adapterStateSub;
  StreamSubscription? _errorSub;

  @override
  void initState() {
    super.initState();
    _connectionState = widget.bleService.currentState;
    _devices = List.from(widget.bleService.discoveredDevices);
    _gattServices = List.from(widget.bleService.discoveredGattServices);
    _logs = List.from(widget.bleService.diagnosticLogs);
    _scanError = _connectionState.isReadyForNavigation
        ? null
        : widget.bleService.lastScanError;

    if (widget.navigationBridge != null) {
      _bridge = widget.navigationBridge!;
      _ownsBridge = false;
    } else {
      _bridge = NavigationInstructionBridge.instance;
      _ownsBridge = false;
    }

    if (widget.simulatorService != null) {
      _simulator = widget.simulatorService!;
      _ownsSimulator = false;
    } else {
      _simulator = NavigationSimulatorService(bleService: widget.bleService);
      _ownsSimulator = true;
    }

    if (widget.reconnectionCoordinator != null) {
      _reconnectionCoordinator = widget.reconnectionCoordinator!;
      _ownsReconnectionCoordinator = false;
    } else if (widget.pairedDeviceRepository == null &&
        widget.bleService is FlutterBluePlusTripperService) {
      _reconnectionCoordinator = TripperReconnectionCoordinator.instance;
      _ownsReconnectionCoordinator = false;
    } else {
      _reconnectionCoordinator = TripperReconnectionCoordinator(
        bleService: widget.bleService,
        repository:
            widget.pairedDeviceRepository ??
            SharedPreferencesPairedDeviceRepository.instance,
      );
      _ownsReconnectionCoordinator = true;
    }
    _reconnectionCoordinator.addListener(_onReconnectionCoordinatorChanged);
    unawaited(_reconnectionCoordinator.initialize());

    _authService = widget.authService ?? AuthService.instance;
    _authService.addListener(_onAuthChanged);

    _bridgeSub = _bridge.events.listen((_) {
      if (mounted) setState(() {});
    });

    _stateSub = widget.bleService.stateStream.listen((state) {
      if (mounted) {
        setState(() {
          _connectionState = state;
          if (state.isReadyForNavigation ||
              state == TripperConnectionState.disconnected) {
            _scanError = null;
          }
        });
      }
    });

    _errorSub = widget.bleService.scanErrorStream.listen((err) {
      if (mounted) setState(() => _scanError = err);
    });

    _devicesSub = widget.bleService.discoveredDevicesStream.listen((devs) {
      if (mounted) setState(() => _devices = List.from(devs));
    });

    _gattSub = widget.bleService.discoveredGattServicesStream.listen((
      services,
    ) {
      if (mounted) setState(() => _gattServices = List.from(services));
    });

    _logSub = widget.bleService.diagnosticLogStream.listen((log) {
      if (mounted) {
        setState(() {
          _logs = List.from(widget.bleService.diagnosticLogs);
        });
        _scrollToBottom();
      }
    });

    if (widget.activeTracker != null) {
      widget.activeTracker!.addListener(_onTrackerUpdate);
    }

    if (widget.autoCheckHardware) {
      try {
        _adapterStateSub = FlutterBluePlus.adapterState.listen((state) {
          if (mounted) setState(() => _adapterState = state);
        }, onError: (_) {});
      } catch (_) {}
      _bridge.start();
      _telemetryTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted && widget.bleService.connectedSince != null) {
          setState(() {});
        }
      });
      _refreshHardwareAndPermissions();
    } else {
      unawaited(_refreshBluetoothAvailabilityOnly());
    }
  }

  void _onReconnectionCoordinatorChanged() {
    if (mounted) setState(() {});
  }

  void _onAuthChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _refreshBluetoothAvailabilityOnly() async {
    try {
      final btAvail = await widget.bleService.isBluetoothAvailable().timeout(
        const Duration(milliseconds: 500),
        onTimeout: () => false,
      );
      if (mounted) {
        setState(() {
          _isBluetoothAvailable = btAvail;
          if (btAvail && _adapterState == BluetoothAdapterState.unknown) {
            _adapterState = BluetoothAdapterState.on;
          }
        });
      }
    } catch (_) {}
  }

  Future<void> _handleQuickReconnect() async {
    setState(() => _scanError = null);
    final bool hasPerm = await _requestBlePermissions();
    if (!hasPerm && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Se requieren permisos de Dispositivos Cercanos para reconectar con tu Tripper.',
          ),
          backgroundColor: AppColors.error,
          duration: Duration(seconds: 3),
        ),
      );
      return;
    }

    await _reconnectionCoordinator.reconnectPrimaryDevice();
  }

  @override
  void dispose() {
    _telemetryTimer?.cancel();
    _bridgeSub?.cancel();
    if (_ownsBridge) {
      _bridge.dispose();
    }
    if (_ownsSimulator) {
      _simulator.dispose();
    }
    _reconnectionCoordinator.removeListener(_onReconnectionCoordinatorChanged);
    _authService.removeListener(_onAuthChanged);
    if (_ownsReconnectionCoordinator) {
      _reconnectionCoordinator.dispose();
    }
    _adapterStateSub?.cancel();
    _errorSub?.cancel();
    _stateSub?.cancel();
    _devicesSub?.cancel();
    _gattSub?.cancel();
    _logSub?.cancel();
    if (_connectionState == TripperConnectionState.scanning) {
      widget.bleService.stopScan();
    }
    widget.activeTracker?.removeListener(_onTrackerUpdate);
    _logScrollController.dispose();
    super.dispose();
  }

  void _onTrackerUpdate() {
    if (mounted) setState(() {});
  }

  Future<void> _refreshHardwareAndPermissions() async {
    if (!mounted) return;
    setState(() => _isCheckingPermissions = true);
    try {
      final gpsEnabled = await Geolocator.isLocationServiceEnabled().timeout(
        const Duration(milliseconds: 500),
        onTimeout: () => false,
      );
      final locPerm = await Geolocator.checkPermission().timeout(
        const Duration(milliseconds: 500),
        onTimeout: () => LocationPermission.unableToDetermine,
      );
      final btAvail = await widget.bleService.isBluetoothAvailable().timeout(
        const Duration(milliseconds: 500),
        onTimeout: () => false,
      );

      PermissionStatus scanStatus = PermissionStatus.denied;
      PermissionStatus connectStatus = PermissionStatus.denied;
      try {
        scanStatus = await Permission.bluetoothScan.status.timeout(
          const Duration(milliseconds: 500),
          onTimeout: () => PermissionStatus.denied,
        );
        connectStatus = await Permission.bluetoothConnect.status.timeout(
          const Duration(milliseconds: 500),
          onTimeout: () => PermissionStatus.denied,
        );
      } catch (_) {}

      BluetoothAdapterState adState = BluetoothAdapterState.unknown;
      try {
        adState = await FlutterBluePlus.adapterState.first.timeout(
          const Duration(milliseconds: 500),
          onTimeout: () => BluetoothAdapterState.unknown,
        );
      } catch (_) {}

      BridgePermissionStatus notifPerm = BridgePermissionStatus.unknown;
      try {
        notifPerm = await _nativeChannel.checkNotificationPermission().timeout(
          const Duration(milliseconds: 500),
          onTimeout: () => BridgePermissionStatus.unknown,
        );
      } catch (_) {}

      if (mounted) {
        setState(() {
          _isGpsServiceEnabled = gpsEnabled;
          _locationPermission = locPerm;
          _isBluetoothAvailable = btAvail;
          _bleScanStatus = scanStatus;
          _bleConnectStatus = connectStatus;
          _adapterState = adState;
          _notificationPermissionStatus = notifPerm;
          _isCheckingPermissions = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _isCheckingPermissions = false);
    }
  }

  Future<bool> _requestBlePermissions() async {
    if (!widget.autoCheckHardware) {
      if (mounted) {
        setState(() {
          _bleScanStatus = PermissionStatus.granted;
          _bleConnectStatus = PermissionStatus.granted;
        });
      }
      return true;
    }

    try {
      final statuses = await [
        Permission.bluetoothScan,
        Permission.bluetoothConnect,
      ].request();

      final scanStatus =
          statuses[Permission.bluetoothScan] ?? PermissionStatus.denied;
      final connectStatus =
          statuses[Permission.bluetoothConnect] ?? PermissionStatus.denied;

      if (mounted) {
        setState(() {
          _bleScanStatus = scanStatus;
          _bleConnectStatus = connectStatus;
        });
      }

      final isGranted = scanStatus.isGranted && connectStatus.isGranted;
      if (!isGranted &&
          (scanStatus.isPermanentlyDenied ||
              connectStatus.isPermanentlyDenied) &&
          mounted) {
        _showBlePermanentlyDeniedDialog();
      }
      return isGranted;
    } catch (_) {
      return false;
    }
  }

  void _showBlePermanentlyDeniedDialog() {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _c.cardBg,
        title: Row(
          children: [
            Icon(Icons.bluetooth_disabled_rounded, color: AppColors.error),
            SizedBox(width: 8),
            Expanded(
              child: Text(
                'Permisos Bluetooth Denegados',
                style: TextStyle(color: _c.textPrimary, fontSize: 16),
              ),
            ),
          ],
        ),
        content: Text(
          'Android 16 requiere permisos de "Dispositivos cercanos" para descubrir y conectarse al Tripper Pod de tu Royal Enfield. Habilítalos en Ajustes.',
          style: TextStyle(
            color: _c.textSecondary,
            fontSize: 13,
            height: 1.4,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(
              'Cancelar',
              style: TextStyle(color: _c.textSecondary),
            ),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: _c.gold,
            ),
            onPressed: () async {
              Navigator.of(ctx).pop();
              await openAppSettings();
            },
            child: const Text(
              'Abrir Ajustes',
              style: TextStyle(color: Colors.black),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _handleStartBleScan() async {
    setState(() => _scanError = null);
    final bool hasPerm = await _requestBlePermissions();
    if (!hasPerm && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Se requieren permisos de Dispositivos Cercanos para buscar el Tripper.',
          ),
          backgroundColor: AppColors.error,
          duration: Duration(seconds: 3),
        ),
      );
      return;
    }

    if (widget.autoCheckHardware) {
      try {
        final gpsActive = await Geolocator.isLocationServiceEnabled();
        if (!gpsActive && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'Aviso: La Ubicación (GPS) está apagada. Enciéndela si tu versión de Android requiere GPS activo para escaneo BLE.',
              ),
              backgroundColor: AppColors.warning,
              duration: Duration(seconds: 4),
            ),
          );
        }
      } catch (_) {}
    }

    final isAvail = await widget.bleService.isBluetoothAvailable();
    if (!isAvail) {
      if (widget.autoCheckHardware) {
        try {
          await FlutterBluePlus.turnOn();
        } catch (_) {}
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'El Bluetooth está apagado. Enciéndelo para buscar dispositivos.',
            ),
            backgroundColor: AppColors.warning,
            duration: Duration(seconds: 3),
          ),
        );
      }
      return;
    }

    await widget.bleService.startScan();
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_logScrollController.hasClients) {
        _logScrollController.animateTo(
          _logScrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        );
      }
    });
  }

  void _copyLogsToClipboard() {
    final report = widget.bleService.exportFullDiagnosticReport();
    final text = report.isNotEmpty ? report : _logs.join('\n');
    Clipboard.setData(ClipboardData(text: text));
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Informe de diagnóstico BLE copiado al portapapeles.'),
        backgroundColor: AppColors.surfaceAccent,
        duration: Duration(seconds: 2),
      ),
    );
  }

  Future<void> _exportDiagnosticReport() async {
    final now = DateTime.now();
    final bleReport = widget.bleService.exportFullDiagnosticReport();
    final tripTracker = TripDistanceTracker.instance;
    final navLogs = NavigationDiagnosticLogger.getPipelineEntries()
        .map((e) => e.format())
        .join('\n');

    final buffer = StringBuffer()
      ..writeln('=== REstelar · REPORTE DE DIAGNÓSTICO ===')
      ..writeln('Fecha: ${now.toIso8601String()}')
      ..writeln('Estado BLE: ${_connectionState.name}')
      ..writeln(
        'TripTracker: grabando=${tripTracker.isRecording} · '
        'recibidos=${tripTracker.receivedPointCount} · '
        'aceptados=${tripTracker.acceptedPointCount} · '
        'descAcc=${tripTracker.discardedByAccuracyCount} · '
        'descVel=${tripTracker.discardedBySpeedCount} · '
        'recuperaciones=${tripTracker.streamRecoveryCount}',
      )
      ..writeln('')
      ..writeln('--- DIAGNÓSTICO BLE / TRIPPER ---')
      ..writeln(bleReport.isNotEmpty ? bleReport : _logs.join('\n'));

    if (navLogs.isNotEmpty) {
      buffer
        ..writeln('')
        ..writeln('--- TRAZA DE NAVEGACIÓN / PUENTE ---')
        ..writeln(navLogs);
    }

    if (navLogs.isEmpty || _logs.length <= 2) {
      final persistedSection = await PersistentDiagnosticLogStore.instance
          .formatPersistedSection(now: now);
      if (persistedSection.isNotEmpty) {
        buffer
          ..writeln('')
          ..writeln(persistedSection);
      }
    }

    final reportText = buffer.toString();
    try {
      await Clipboard.setData(ClipboardData(text: reportText));
    } catch (_) {}

    String? savedPath;
    try {
      Directory? baseDir;
      try {
        baseDir = await getExternalStorageDirectory();
      } catch (_) {}
      baseDir ??= await getApplicationDocumentsDirectory();
      final diagDir = Directory('${baseDir.path}/restelar_diagnostics');
      if (!await diagDir.exists()) {
        await diagDir.create(recursive: true);
      }
      final stamp =
          '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}_'
          '${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}${now.second.toString().padLeft(2, '0')}';
      final file = File('${diagDir.path}/restelar_reporte_$stamp.txt');
      await file.writeAsString(reportText);
      savedPath = file.path;
    } catch (_) {
      savedPath = null;
    }

    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          savedPath != null
              ? 'Reporte guardado y copiado al portapapeles:\n$savedPath'
              : 'Reporte de diagnóstico copiado al portapapeles. Listo para enviar a soporte.',
        ),
        backgroundColor: AppColors.surfaceAccent,
        duration: const Duration(seconds: 4),
      ),
    );
  }

  Future<void> _clearAllDiagnosticLogs() async {
    await AppDiagnosticReportService.clearAllDiagnosticHistory(
      bleService: widget.bleService,
    );
    if (!mounted) return;
    setState(() {
      _logs = List.from(widget.bleService.diagnosticLogs);
    });
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Logs de diagnóstico borrados (memoria y disco).'),
        backgroundColor: AppColors.surfaceAccent,
        duration: Duration(seconds: 2),
      ),
    );
  }

  Future<void> _handleTestVoice() async {
    if (widget.voiceService == null) {
      setState(
        () =>
            _voiceTestResult = 'Servicio de voz no inyectado en esta pantalla.',
      );
      return;
    }

    setState(() {
      _isTestingVoice = true;
      _voiceTestResult = 'Reproduciendo locución de prueba en español...';
    });

    final success = await widget.voiceService!.testVoice(
      sampleText: 'REstelar: prueba de audio de navegación por voz exitosa.',
    );

    if (mounted) {
      setState(() {
        _isTestingVoice = false;
        _voiceTestResult = success
            ? 'Prueba emitida correctamente.'
            : 'Fallo al reproducir. Revisa si el motor de voz está instalado.';
      });
    }
  }

  bool _hasCode147Error() {
    if (_connectionState.isReadyForNavigation ||
        _connectionState == TripperConnectionState.disconnected) {
      return false;
    }
    final detail = widget.bleService.lastErrorDetail ?? '';
    final scanErr = _scanError ?? '';
    final stage = widget.bleService.lastErrorStage ?? '';
    return detail.contains('147') ||
        detail.contains('GATT_CONNECTION_TIMEOUT') ||
        scanErr.contains('147') ||
        stage.contains('147') ||
        (_connectionState == TripperConnectionState.error &&
            _logs.any(
              (l) =>
                  l.contains('147') || l.contains('GATT_CONNECTION_TIMEOUT'),
            ));
  }

  Future<void> _showPinDialog() async {
    final controller = TextEditingController();
    final pin = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _c.cardBg,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: _c.border),
        ),
        title: Row(
          children: [
            Icon(Icons.pin_rounded, color: _c.gold, size: 20),
            SizedBox(width: 8),
            Text(
              'PIN Tripper Pod',
              style: TextStyle(
                color: _c.textPrimary,
                fontSize: 16,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Si tu Tripper Pod muestra un código numérico de 6 dígitos en la pantalla redonda durante la vinculación, ingrésalo aquí para autenticar la sesión BLE.',
              style: TextStyle(
                color: _c.textSecondary,
                fontSize: 12,
                height: 1.35,
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: controller,
              keyboardType: TextInputType.number,
              maxLength: 6,
              style: TextStyle(
                color: _c.gold,
                fontSize: 22,
                fontWeight: FontWeight.bold,
                letterSpacing: 4,
              ),
              decoration: InputDecoration(
                filled: true,
                fillColor: _c.fieldBg,
                labelText: 'PIN de 6 dígitos',
                labelStyle: TextStyle(color: _c.textSecondary),
                counterStyle: TextStyle(color: _c.textSecondary),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: _c.borderStrong),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: _c.gold),
                ),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(
              'Cancelar',
              style: TextStyle(color: _c.textSecondary),
            ),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: _c.gold,
              foregroundColor: Colors.black,
            ),
            onPressed: () => Navigator.of(ctx).pop(controller.text.trim()),
            child: const Text('Enviar PIN'),
          ),
        ],
      ),
    );

    if (pin != null && pin.isNotEmpty) {
      final success = await widget.bleService.sendPin(pin);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              success
                  ? 'PIN de 6 dígitos enviado correctamente.'
                  : 'Fallo al enviar PIN al dispositivo.',
            ),
            backgroundColor: success ? Colors.green : AppColors.error,
          ),
        );
      }
    }
  }

  Widget _buildSafetyNoticeCard() {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.blueGrey.shade900.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.blueGrey.shade600),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.two_wheeler_rounded,
            color: _c.gold,
            size: 22,
          ),
          SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'CONDICIONES DE PRUEBA FÍSICA SEGURA',
                  style: TextStyle(
                    color: _c.gold,
                    fontSize: 11.5,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 0.5,
                  ),
                ),
                SizedBox(height: 4),
                Text(
                  'Realiza la sincronización con la motocicleta estacionada, ignición ON y el Tripper activo. REstelar opera en modo seguro sin modificar la ECU ni el velocímetro. No manipules el smartphone mientras conduces.',
                  style: TextStyle(
                    color: _c.textSecondary,
                    fontSize: 11,
                    height: 1.35,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildConnectionTelemetryCard() {
    final dev = widget.bleService.connectedDevice;
    final isReady = _connectionState.isReadyForNavigation;
    final durationStr = widget.bleService.connectedSince != null
        ? _formatDuration(
            DateTime.now().difference(widget.bleService.connectedSince!),
          )
        : '00:00';
    final lastHex = widget.bleService.lastPacketSentHex ?? 'Ninguno';
    final lastRes = widget.bleService.lastTransmissionResult ?? 'Sin envíos';
    final lastStage = widget.bleService.lastErrorStage;
    final lastDetail = widget.bleService.lastErrorDetail;

    Color badgeColor;
    if (isReady) {
      badgeColor = _c.success;
    } else if (_connectionState == TripperConnectionState.connecting ||
        _connectionState == TripperConnectionState.gattConnected ||
        _connectionState == TripperConnectionState.servicesDiscovered ||
        _connectionState == TripperConnectionState.characteristicIdentified ||
        _connectionState == TripperConnectionState.authPending) {
      badgeColor = _c.gold;
    } else if (_connectionState == TripperConnectionState.error) {
      badgeColor = _c.danger;
    } else {
      badgeColor = _c.textSecondary;
    }

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _c.cardBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isReady
              ? _c.success.withValues(alpha: 0.4)
              : _c.border,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.sensors_rounded,
                color: _c.accent,
                size: 18,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Telemetría de Conexión BLE',
                  style: TextStyle(
                    color: _c.textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: badgeColor.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: badgeColor.withValues(alpha: 0.4)),
                ),
                child: Text(
                  _connectionState.displayName.toUpperCase(),
                  style: TextStyle(
                    color: badgeColor,
                    fontSize: 10,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              _buildMetricChip(
                label: 'Dispositivo',
                value: dev?.name ?? 'Sin enlace',
                icon: Icons.two_wheeler_rounded,
              ),
              const SizedBox(width: 8),
              _buildMetricChip(
                label: 'Dirección MAC',
                value: dev?.id ?? 'No enlazado',
                icon: Icons.fingerprint_rounded,
              ),
              const SizedBox(width: 8),
              _buildMetricChip(
                label: 'Señal RSSI',
                value: dev != null ? '${dev.rssi} dBm' : 'N/A',
                icon: Icons.signal_cellular_alt_rounded,
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              _buildMetricChip(
                label: 'Enlace GATT',
                value:
                    (_connectionState == TripperConnectionState.gattConnected ||
                        isReady)
                    ? 'GATT ACTIVO'
                    : 'SIN CONEXIÓN',
                icon: Icons.link_rounded,
              ),
              const SizedBox(width: 8),
              _buildMetricChip(
                label: 'Servicios GATT',
                value: '${_gattServices.length} servicios',
                icon: Icons.account_tree_outlined,
              ),
              const SizedBox(width: 8),
              _buildMetricChip(
                label: 'Tiempo Enlace',
                value: durationStr,
                icon: Icons.timer_outlined,
              ),
            ],
          ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: _c.border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      'Última trama enviada (20B HEX):',
                      style: TextStyle(
                        color: _c.textSecondary,
                        fontSize: 10.5,
                      ),
                    ),
                    const Spacer(),
                    Text(
                      lastRes,
                      style: TextStyle(
                        color:
                            lastRes.contains('Aceptada') ||
                                lastRes.contains('OK')
                            ? _c.success
                            : _c.textSecondary,
                        fontSize: 10.5,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  lastHex,
                  style: TextStyle(
                    color: _c.accent,
                    fontSize: 11,
                    fontFamily: 'monospace',
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (!isReady && (lastStage != null || lastDetail != null)) ...[
                  Divider(color: _c.border, height: 12),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.error_outline_rounded,
                        color: _c.danger,
                        size: 14,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          'Etapa: ${lastStage ?? "N/A"} — ${lastDetail ?? ""}',
                          style: TextStyle(
                            color: _c.danger,
                            fontSize: 10.5,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCode147TroubleshootingCard() {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.orange.shade900.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _c.gold.withValues(alpha: 0.6)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.warning_amber_rounded,
                color: _c.gold,
                size: 20,
              ),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'DIAGNÓSTICO TÉCNICO: Timeout de Conexión GATT (Código 147)',
                  style: TextStyle(
                    color: _c.gold,
                    fontSize: 13,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            'Significado técnico (Android / Fluoride BLE): El stack Bluetooth del sistema operativo agotó el tiempo de espera intentando establecer el enlace físico con el dispositivo periférico (GATT_CONNECTION_TIMEOUT). Ocurre cuando el dispositivo no responde a las solicitudes de conexión, o cuando un enlace previo no se cerró limpiamente en el controlador de radio.',
            style: TextStyle(
              color: _c.textSecondary,
              fontSize: 11.5,
              height: 1.35,
            ),
          ),
          const SizedBox(height: 10),
          Text(
            'Pasos de verificación técnica:',
            style: TextStyle(
              color: _c.gold,
              fontSize: 11.5,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 6),
          _buildStepRow(
            '1',
            'Verifica que el Tripper Pod esté encendido (llave en ON y display iluminado).',
          ),
          _buildStepRow(
            '2',
            'Comprueba la proximidad física entre el teléfono y el Tripper (señal RSSI adecuada).',
          ),
          _buildStepRow(
            '3',
            'Revisa en Ajustes > Bluetooth de Android si "RE_DISP" aparece emparejado o con enlace residual.',
          ),
          _buildStepRow(
            '4',
            'Si hubo un intento fallido previo, apaga y vuelve a encender el Bluetooth del teléfono para reiniciar el stack de radio de Android.',
          ),
          _buildStepRow(
            '5',
            'Reintenta la conexión desde RoadCompanion Blue.',
          ),
        ],
      ),
    );
  }

  Future<void> _handleSendTestManeuver() async {
    final prevLogCount = widget.bleService.diagnosticLogs.length;
    bool ok = false;
    String? errorDetail;
    try {
      ok = await widget.bleService.sendTestMessage();
    } catch (e) {
      errorDetail = e.toString();
      ok = false;
    }
    if (!mounted) return;
    final currentLogs = List<String>.from(widget.bleService.diagnosticLogs);
    final currentState = widget.bleService.currentState;
    if (currentLogs.length == prevLogCount) {
      final ts = DateTime.now().toIso8601String().substring(11, 23);
      currentLogs.add(
        '[$ts] [TEST_TX_UI] origin=button_500m | state=${currentState.name} | '
        'isReadyForNavigation=${currentState.isReadyForNavigation} | '
        'result=${ok ? "accepted" : "rejected_or_failed"}'
        '${errorDetail != null ? " | error=$errorDetail" : ""}',
      );
    }
    setState(() {
      _connectionState = currentState;
      _logs = currentLogs;
    });
    _scrollToBottom();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          ok
              ? (widget.bleService.isTestManeuverActive
                    ? 'Prueba iniciada: Maniobra 500m recto enviada a cola BLE (refresco cada 2s).'
                    : 'Prueba finalizada: Tramas de pantalla detenidas. Enlace BLE en reposo con PING_FW.')
              : 'Envío de prueba bloqueado/fallido (estado: ${currentState.name}). Revisa TEST_TX_* en consola.',
        ),
        backgroundColor: ok ? Colors.green : AppColors.error,
      ),
    );
  }

  Future<void> _handleSyncClockCommand() async {
    final prevLogCount = widget.bleService.diagnosticLogs.length;
    final now = DateTime.now();
    final timePacket = TripperProtocol.buildSetTimePacket(
      now.hour,
      now.minute,
      false,
    );
    bool ok = false;
    String? errorDetail;
    try {
      final ble = widget.bleService;
      if (ble is FlutterBluePlusTripperService) {
        ok = await ble.sendRawPacket(timePacket, isTestTx: true);
      } else {
        ok = await ble.sendRawPacket(timePacket);
      }
    } catch (e) {
      errorDetail = e.toString();
      ok = false;
    }
    if (!mounted) return;
    final currentLogs = List<String>.from(widget.bleService.diagnosticLogs);
    final currentState = widget.bleService.currentState;
    if (currentLogs.length == prevLogCount) {
      final ts = DateTime.now().toIso8601String().substring(11, 23);
      currentLogs.add(
        '[$ts] [TEST_TX_UI] origin=button_sync_clock | state=${currentState.name} | '
        'isReadyForNavigation=${currentState.isReadyForNavigation} | '
        'bytes=${TripperProtocol.toHexString(timePacket)} | '
        'result=${ok ? "accepted" : "rejected_or_failed"}'
        '${errorDetail != null ? " | error=$errorDetail" : ""}',
      );
    }
    setState(() {
      _connectionState = currentState;
      _logs = currentLogs;
    });
    _scrollToBottom();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          ok
              ? 'Comando de reloj 0x50 enviado a cola BLE.'
              : 'Sincronización de hora bloqueada/fallida (estado: ${currentState.name}). Revisa TEST_TX_* en consola.',
        ),
        backgroundColor: ok ? Colors.green : AppColors.error,
      ),
    );
  }

  Widget _buildManualTestingSection() {
    final bool hasActiveGatt =
        _connectionState.isReadyForNavigation ||
        _connectionState == TripperConnectionState.characteristicIdentified ||
        _connectionState == TripperConnectionState.authPending ||
        _connectionState == TripperConnectionState.servicesDiscovered ||
        _connectionState == TripperConnectionState.gattConnected;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _c.cardBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.send_rounded, color: _c.gold, size: 18),
              SizedBox(width: 8),
              Text(
                'Pruebas de Intercambio Real con el Tablero',
                style: TextStyle(
                  color: _c.textPrimary,
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'Envía tramas certificadas de 20 bytes con CRC16 para verificar que el hardware del Tripper responde físicamente.',
            style: TextStyle(
              color: _c.textSecondary,
              fontSize: 11.5,
              height: 1.3,
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: hasActiveGatt
                      ? (widget.bleService.isTestManeuverActive
                            ? _c.gold
                            : _c.gold)
                      : _c.border,
                  foregroundColor: hasActiveGatt
                      ? Colors.black
                      : _c.textSecondary,
                  minimumSize: const Size(0, 38),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                icon: Icon(
                  widget.bleService.isTestManeuverActive
                      ? Icons.stop_circle_rounded
                      : Icons.navigation_rounded,
                  size: 16,
                ),
                label: Text(
                  widget.bleService.isTestManeuverActive
                      ? 'Detener prueba pantalla (modo reposo)'
                      : 'Enviar maniobra prueba (500m recto con refresco 2s)',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                onPressed: _handleSendTestManeuver,
              ),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: hasActiveGatt
                      ? _c.accent
                      : _c.textSecondary,
                  side: BorderSide(
                    color: hasActiveGatt
                        ? _c.accent
                        : _c.borderStrong,
                  ),
                  minimumSize: const Size(0, 38),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                icon: const Icon(Icons.access_time_rounded, size: 16),
                label: const Text(
                  'Sincronizar reloj (CMD 0x50)',
                  style: TextStyle(fontSize: 12),
                ),
                onPressed: _handleSyncClockCommand,
              ),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: _c.gold,
                  side: BorderSide(color: _c.gold),
                  minimumSize: const Size(0, 38),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                icon: const Icon(Icons.pin_rounded, size: 16),
                label: const Text(
                  'Ingresar PIN / Handshake',
                  style: TextStyle(fontSize: 12),
                ),
                onPressed: _showPinDialog,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildWazeBridgeMonitorSection() {
    final lastInst = _bridge.lastInstruction;
    final lastEvt = _bridge.lastEvent;
    final isGranted =
        _notificationPermissionStatus == BridgePermissionStatus.granted;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _c.cardBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.alt_route_rounded,
                color: _c.accent,
                size: 18,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Monitor Waze → REstelar → Tripper',
                  style: TextStyle(
                    color: _c.textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: _bridge.isListening
                      ? Colors.green.withValues(alpha: 0.15)
                      : _c.surfaceInset,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(
                    color: _bridge.isListening
                        ? _c.success
                        : _c.borderStrong,
                  ),
                ),
                child: Text(
                  _bridge.isListening ? 'ESCUCHANDO' : 'DETENIDO',
                  style: TextStyle(
                    color: _bridge.isListening
                        ? _c.success
                        : _c.textSecondary,
                    fontSize: 10,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            'Captura notificaciones de navegación de Waze y Google Maps en segundo plano para transmitirlas al Tripper.',
            style: TextStyle(
              color: _c.textSecondary,
              fontSize: 11.5,
              height: 1.3,
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              _buildStatusPill(
                label: 'Acceso Notificaciones',
                status: isGranted ? 'CONCEDIDO' : 'PENDIENTE',
                isOk: isGranted,
              ),
              if (!isGranted) ...[
                const SizedBox(width: 8),
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _c.gold,
                    foregroundColor: Colors.black,
                    visualDensity: VisualDensity.compact,
                  ),
                  icon: const Icon(
                    Icons.notifications_active_rounded,
                    size: 14,
                  ),
                  label: const Text(
                    'Conceder permiso',
                    style: TextStyle(fontSize: 11),
                  ),
                  onPressed: () =>
                      _nativeChannel.openNotificationAccessSettings(),
                ),
              ],
            ],
          ),
          const SizedBox(height: 12),
          if (lastInst == null)
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: _c.surfaceInset,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.info_outline_rounded,
                    size: 16,
                    color: _c.textSecondary,
                  ),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Inicia una ruta en Waze para ver las indicaciones capturadas aquí.',
                      style: TextStyle(
                        color: _c.textSecondary,
                        fontSize: 11,
                      ),
                    ),
                  ),
                ],
              ),
            )
          else
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: _c.surfaceInset,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: _c.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: _c.accent.withValues(alpha: 0.2),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          lastInst.source.displayName,
                          style: TextStyle(
                            color: _c.accent,
                            fontSize: 10,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      const Spacer(),
                      Text(
                        lastInst.distanceMeters != null
                            ? '${lastInst.distanceMeters!.round()} m'
                            : 'Sin distancia',
                        style: TextStyle(
                          color: _c.gold,
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    lastInst.rawTitle ??
                        lastInst.destinationStreet ??
                        'Sin título',
                    style: TextStyle(
                      color: _c.textPrimary,
                      fontSize: 12.5,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  if (lastInst.rawText.isNotEmpty)
                    Text(
                      lastInst.rawText,
                      style: TextStyle(
                        color: _c.textSecondary,
                        fontSize: 11,
                      ),
                    ),
                  Divider(color: _c.border, height: 14),
                  Row(
                    children: [
                      Text(
                        'Adaptación Tripper: ',
                        style: TextStyle(
                          color: _c.textSecondary,
                          fontSize: 10.5,
                        ),
                      ),
                      Text(
                        (lastEvt?.transmittedToTripper ?? false)
                            ? 'TRANSMITIDO A PANTALLA'
                            : (lastEvt?.adaptationResult.isSupported ?? false)
                            ? 'ESPERANDO CONEXIÓN BLE'
                            : (lastEvt != null
                                  ? 'NO COMPATIBLE'
                                  : 'PROCESANDO'),
                        style: TextStyle(
                          color: (lastEvt?.transmittedToTripper ?? false)
                              ? _c.success
                              : _c.gold,
                          fontSize: 10.5,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                  if (lastEvt != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        lastEvt.adaptationResult.description,
                        style: TextStyle(
                          color: _c.textMuted,
                          fontSize: 10,
                        ),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tracker = widget.activeTracker;
    final settings = AppSettingsScope.maybeOf(context);
    final isDevMode =
        widget.developerModeOverride ??
        (settings?.developerModeEnabled ?? (settings == null));
    final String? currentUserEmail = _authService.isSignedIn
        ? _authService.session?.email
        : null;
    final bool isAdminTester =
        currentUserEmail?.trim().toLowerCase() ==
        AdminTripperSignageTestPanel.allowedAdminEmail;

    return Scaffold(
      backgroundColor: _c.pageBg,
      appBar: AppBar(
        backgroundColor: _c.appBarBg,
        foregroundColor: _c.appBarFg,
        elevation: 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Conectar mi Tripper',
              style: TextStyle(
                color: _c.textPrimary,
                fontSize: 16,
                fontWeight: FontWeight.bold,
              ),
            ),
            Text(
              isDevMode
                  ? 'Laboratorio Tripper & GPS'
                  : 'Royal Enfield Tripper Pod',
              style: TextStyle(
                color: _c.textSecondary,
                fontSize: 11,
              ),
            ),
          ],
        ),
        actions: [
          if (_connectionState.isReadyForNavigation)
            const Padding(
              padding: EdgeInsets.only(right: 4),
              child: Center(child: TripperConnectedBadge()),
            ),
          IconButton(
            key: const Key('tripper_signage_guide_help_btn'),
            icon: Icon(
              Icons.help_outline_rounded,
              color: _c.accent,
            ),
            tooltip: '¿Qué significa cada símbolo en mi Tripper?',
            onPressed: () => TripperSignageGuideSheet.show(context),
          ),
          IconButton(
            icon: Icon(
              Icons.info_outline_rounded,
              color: _c.gold,
            ),
            tooltip: 'Información de Segundo Plano',
            onPressed: () => BackgroundTrackingInfoDialog.show(context),
          ),
          if (isDevMode)
            IconButton(
              icon: Icon(Icons.copy_rounded, color: _c.textPrimary),
              tooltip: 'Copiar diagnóstico',
              onPressed: _copyLogsToClipboard,
            ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildSafetyNoticeCard(),
            const SizedBox(height: 14),
            _buildHardwareAndPermissionsSection(),
            if (isDevMode) ...[
              const SizedBox(height: 14),
              _buildConnectionTelemetryCard(),
            ],
            if (_hasCode147Error()) ...[
              const SizedBox(height: 14),
              _buildCode147TroubleshootingCard(),
            ],
            if (isDevMode) ...[
              const SizedBox(height: 14),
              _buildGpsStatusSection(tracker),
            ],
            const SizedBox(height: 14),
            _buildBleSection(isDevMode: isDevMode),
            const SizedBox(height: 14),
            _buildDiagnosticReportExportCard(),
            if (isAdminTester) ...[
              const SizedBox(height: 14),
              AdminTripperSignageTestPanel(
                currentUserEmail: currentUserEmail,
                bleService: widget.bleService,
              ),
            ],
            if (isDevMode) ...[
              const SizedBox(height: 14),
              _buildManualTestingSection(),
              const SizedBox(height: 14),
              NavigationSimulationPanel(
                simulator: _simulator,
                bleService: widget.bleService,
              ),
              const SizedBox(height: 14),
              _buildWazeBridgeMonitorSection(),
              const SizedBox(height: 14),
              _buildGattServicesSection(),
              const SizedBox(height: 14),
              _buildVoiceTestSection(),
              const SizedBox(height: 14),
              _buildProtocolStagesSection(),
              const SizedBox(height: 14),
              _buildDiagnosticConsoleSection(),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildDiagnosticReportExportCard() {
    return Container(
      key: const Key('diagnostic_report_export_card'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _c.cardBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.support_agent_rounded,
                color: _c.accent,
                size: 18,
              ),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Soporte y diagnóstico',
                  style: TextStyle(
                    color: _c.textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'Si tienes algún problema con tu Tripper Pod o el GPS, exporta el reporte de diagnóstico para compartirlo con el equipo de REstelar.',
            style: TextStyle(
              color: _c.textSecondary,
              fontSize: 12,
              height: 1.35,
            ),
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              key: const Key('export_diagnostic_report_button'),
              style: OutlinedButton.styleFrom(
                foregroundColor: _c.accent,
                side: BorderSide(
                  color: _c.accent.withValues(alpha: 0.55),
                ),
                padding: const EdgeInsets.symmetric(vertical: 11),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              icon: const Icon(Icons.ios_share_rounded, size: 17),
              label: const Text(
                'Exportar reporte de diagnóstico',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.bold),
              ),
              onPressed: _exportDiagnosticReport,
            ),
          ),
          const SizedBox(height: 6),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              key: const Key('clear_diagnostic_logs_button'),
              style: TextButton.styleFrom(
                foregroundColor: _c.textSecondary,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                minimumSize: const Size(0, 32),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              icon: const Icon(Icons.delete_sweep_outlined, size: 16),
              label: const Text(
                'Limpiar logs',
                style: TextStyle(fontSize: 12),
              ),
              onPressed: _clearAllDiagnosticLogs,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHardwareAndPermissionsSection() {
    final bool isLocGranted =
        _locationPermission == LocationPermission.whileInUse ||
        _locationPermission == LocationPermission.always;
    final bool isNotifGranted =
        _notificationPermissionStatus == BridgePermissionStatus.granted;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _c.cardBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.security_rounded,
                color: _c.accent,
                size: 18,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Permisos y Sensores',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: _c.textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              if (_isCheckingPermissions)
                SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: _c.accent,
                  ),
                )
              else
                IconButton(
                  icon: Icon(
                    Icons.refresh_rounded,
                    size: 18,
                    color: _c.textSecondary,
                  ),
                  tooltip: 'Actualizar estado',
                  onPressed: _refreshHardwareAndPermissions,
                ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              _buildStatusPill(
                label: 'GPS Físico',
                status: _isGpsServiceEnabled ? 'ENCENDIDO' : 'APAGADO',
                isOk: _isGpsServiceEnabled,
              ),
              const SizedBox(width: 8),
              _buildStatusPill(
                label: 'Ubicación',
                status: isLocGranted ? 'CONCEDIDO' : 'DENEGADO',
                isOk: isLocGranted,
              ),
              const SizedBox(width: 8),
              _buildStatusPill(
                label: 'Bluetooth',
                status: _isBluetoothAvailable ? 'DISPONIBLE' : 'INACTIVO',
                isOk: _isBluetoothAvailable,
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              _buildStatusPill(
                label: 'Notificaciones Waze',
                status: isNotifGranted ? 'CONCEDIDO' : 'PENDIENTE',
                isOk: isNotifGranted,
              ),
            ],
          ),
          if (!isLocGranted ||
              !_isGpsServiceEnabled ||
              !_isBluetoothAvailable ||
              !isNotifGranted) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                if (!_isGpsServiceEnabled)
                  TextButton.icon(
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                    icon: Icon(
                      Icons.settings,
                      size: 14,
                      color: _c.gold,
                    ),
                    label: Text(
                      'Ajustes GPS',
                      style: TextStyle(
                        fontSize: 11,
                        color: _c.gold,
                      ),
                    ),
                    onPressed: () => Geolocator.openLocationSettings(),
                  ),
                if (!isLocGranted)
                  TextButton.icon(
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                    icon: Icon(
                      Icons.app_settings_alt,
                      size: 14,
                      color: _c.accent,
                    ),
                    label: Text(
                      'Ajustes App',
                      style: TextStyle(
                        fontSize: 11,
                        color: _c.accent,
                      ),
                    ),
                    onPressed: () => Geolocator.openAppSettings(),
                  ),
                if (!isNotifGranted)
                  TextButton.icon(
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                    icon: Icon(
                      Icons.notifications_active_rounded,
                      size: 14,
                      color: _c.gold,
                    ),
                    label: Text(
                      'Permiso Notificaciones',
                      style: TextStyle(
                        fontSize: 11,
                        color: _c.gold,
                      ),
                    ),
                    onPressed: () =>
                        _nativeChannel.openNotificationAccessSettings(),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildStatusPill({
    required String label,
    required String status,
    required bool isOk,
  }) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        decoration: BoxDecoration(
          color: isOk
              ? _c.success.withValues(alpha: 0.1)
              : _c.danger.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: isOk
                ? _c.success.withValues(alpha: 0.3)
                : _c.danger.withValues(alpha: 0.3),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style: TextStyle(
                fontSize: 9.5,
                color: _c.textSecondary,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              status,
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.bold,
                color: isOk ? _c.success : _c.danger,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildGpsStatusSection(GpxRouteTracker? tracker) {
    final bool isTracking = tracker?.isTracking ?? false;
    final int savedPoints = tracker?.recordedPositions.length ?? 0;
    final double? accuracy = tracker?.currentPosition?.accuracyMeters;
    final String accuracyStr = accuracy != null
        ? '±${accuracy.toStringAsFixed(1)} m'
        : 'Sin señal';

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _c.cardBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isTracking ? _c.gold : _c.border,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.satellite_alt_rounded,
                color: isTracking
                    ? _c.gold
                    : _c.textSecondary,
                size: 18,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Módulo GPS',
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: _c.textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: (tracker?.isBackgroundEnabled ?? false)
                      ? _c.gold.withValues(alpha: 0.2)
                      : _c.surfaceInset,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  (tracker?.isBackgroundEnabled ?? false)
                      ? 'SEGUNDO PLANO ACTIVO'
                      : 'PRIMER PLANO',
                  style: TextStyle(
                    fontSize: 9.5,
                    fontWeight: FontWeight.bold,
                    color: (tracker?.isBackgroundEnabled ?? false)
                        ? _c.gold
                        : _c.textSecondary,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              _buildMetricChip(
                label: 'Precisión',
                value: accuracyStr,
                icon: Icons.gps_fixed_rounded,
              ),
              const SizedBox(width: 8),
              _buildMetricChip(
                label: 'Puntos Guardados',
                value: '$savedPoints',
                icon: Icons.pin_drop_rounded,
              ),
              const SizedBox(width: 8),
              _buildMetricChip(
                label: 'Duración',
                value: _formatDuration(
                  tracker?.sessionDuration ?? Duration.zero,
                ),
                icon: Icons.timer_outlined,
              ),
            ],
          ),
        ],
      ),
    );
  }

  String _getPhaseLabel(String? phase) {
    switch (phase) {
      case 'deteniendo_escaneo':
        return 'Liberando radio...';
      case 'solicitando_enlace':
        return 'Enlazando...';
      case 'esperando_confirmacion':
        return 'Esperando conexión...';
      case 'descubriendo_servicios':
        return 'Leyendo GATT...';
      case 'conectado':
        return 'Conectado';
      case 'error':
        return 'Error de enlace';
      case 'cancelado':
        return 'Cancelado';
      default:
        return 'Conectando...';
    }
  }

  String _getAdapterStateLabel() {
    switch (_adapterState) {
      case BluetoothAdapterState.on:
        return 'Encendido';
      case BluetoothAdapterState.off:
        return 'Apagado';
      case BluetoothAdapterState.unavailable:
        return 'No disponible';
      case BluetoothAdapterState.unauthorized:
        return 'Sin autorización';
      default:
        return 'Verificando...';
    }
  }

  Color _getAdapterStateColor() {
    switch (_adapterState) {
      case BluetoothAdapterState.on:
        return _c.success;
      case BluetoothAdapterState.off:
        return _c.gold;
      case BluetoothAdapterState.unavailable:
        return _c.danger;
      case BluetoothAdapterState.unauthorized:
        return _c.danger;
      default:
        return _c.textSecondary;
    }
  }

  String _getPermissionsLabel() {
    if (_bleScanStatus.isGranted && _bleConnectStatus.isGranted) {
      return 'Concedidos';
    }
    if (_bleScanStatus.isPermanentlyDenied ||
        _bleConnectStatus.isPermanentlyDenied) {
      return 'Denegados (Ajustes)';
    }
    if (_bleScanStatus.isDenied || _bleConnectStatus.isDenied) {
      return 'Denegados';
    }
    return 'Pendientes';
  }

  Color _getPermissionsColor() {
    if (_bleScanStatus.isGranted && _bleConnectStatus.isGranted) {
      return _c.success;
    }
    if (_bleScanStatus.isPermanentlyDenied ||
        _bleConnectStatus.isPermanentlyDenied) {
      return _c.danger;
    }
    if (_bleScanStatus.isDenied || _bleConnectStatus.isDenied) {
      return _c.gold;
    }
    return _c.textSecondary;
  }

  Widget _buildStepRow(String stepNumber, String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 18,
            height: 18,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: _c.gold.withValues(alpha: 0.2),
              shape: BoxShape.circle,
            ),
            child: Text(
              stepNumber,
              style: TextStyle(
                color: _c.gold,
                fontSize: 10,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                color: _c.textSecondary,
                fontSize: 11.5,
                height: 1.3,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyDeviceState(bool isScanning) {
    if (isScanning) {
      return Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: _c.surfaceInset,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: _c.border),
        ),
        child: Row(
          children: [
            SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: _c.accent,
              ),
            ),
            SizedBox(width: 12),
            Expanded(
              child: Text(
                'Buscando todos los periféricos BLE cercanos sin filtros...',
                style: TextStyle(color: _c.accent, fontSize: 12),
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _c.surfaceInset,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: _c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.info_outline_rounded,
                color: _c.gold,
                size: 18,
              ),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Sin dispositivos detectados',
                  style: TextStyle(
                    color: _c.textPrimary,
                    fontSize: 13,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            'Pasos para conectar tu Tripper Pod:',
            style: TextStyle(
              color: _c.textSecondary,
              fontSize: 12,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          _buildStepRow(
            '1',
            'Gira la llave de ignición de tu Royal Enfield a la posición ON.',
          ),
          _buildStepRow(
            '2',
            'Observa que la pantalla circular del Tripper encienda.',
          ),
          _buildStepRow(
            '3',
            'Toca "Buscar Tripper" (el Tripper anuncia BLE durante los primeros 120 segundos).',
          ),
        ],
      ),
    );
  }

  Widget _buildBleSection({required bool isDevMode}) {
    final bool isScanning = _connectionState == TripperConnectionState.scanning;
    final bool isConnected = _connectionState.isReadyForNavigation;
    final bool isConnecting =
        _connectionState == TripperConnectionState.connecting;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _c.cardBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.bluetooth_searching_rounded,
                color: _c.accent,
                size: 20,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Conectar mi Tripper',
                      style: TextStyle(
                        color: _c.textPrimary,
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    Text(
                      'Royal Enfield Tripper Pod',
                      style: TextStyle(
                        color: _c.gold,
                        fontSize: 10.5,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
              ),
              if (isScanning)
                SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: _c.accent,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'Enciende la moto y el Tripper para buscar dispositivos cercanos.',
            style: TextStyle(
              color: _c.textSecondary,
              fontSize: 12,
              height: 1.3,
            ),
          ),
          const SizedBox(height: 12),
          // Estado de Adaptador y Permisos
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: _getAdapterStateColor().withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: _getAdapterStateColor().withValues(alpha: 0.3),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.bluetooth_rounded,
                      size: 14,
                      color: _getAdapterStateColor(),
                    ),
                    const SizedBox(width: 4),
                    Text(
                      'Bluetooth: ${_getAdapterStateLabel()}',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        color: _getAdapterStateColor(),
                      ),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: _getPermissionsColor().withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: _getPermissionsColor().withValues(alpha: 0.3),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.security_rounded,
                      size: 14,
                      color: _getPermissionsColor(),
                    ),
                    const SizedBox(width: 4),
                    Text(
                      'Permisos BLE: ${_getPermissionsLabel()}',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        color: _getPermissionsColor(),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          // Reconexión rápida en 1 toque cuando hay Tripper guardado, Bluetooth ON y desconectado
          if (_reconnectionCoordinator.primaryDevice != null &&
              !isConnected &&
              (_isBluetoothAvailable ||
                  _adapterState == BluetoothAdapterState.on)) ...[
            TripperQuickReconnectCard(
              device: _reconnectionCoordinator.primaryDevice!,
              isConnecting: isConnecting || _reconnectionCoordinator.isConnecting,
              statusMessage: _reconnectionCoordinator.lastReconnectMessage,
              onReconnectPressed: _handleQuickReconnect,
            ),
            const SizedBox(height: 12),
          ],
          // Botones de acción principales
          Row(
            children: [
              Expanded(
                child: ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: isScanning
                        ? Colors.red.shade800
                        : _c.accent,
                    foregroundColor: Colors.white,
                    minimumSize: const Size(0, 44),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                  ),
                  icon: Icon(
                    isScanning ? Icons.stop_rounded : Icons.search_rounded,
                    size: 18,
                  ),
                  label: Text(
                    isScanning ? 'Cancelar búsqueda' : 'Buscar Tripper',
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  onPressed: () {
                    if (isScanning) {
                      widget.bleService.stopScan();
                    } else {
                      _handleStartBleScan();
                    }
                  },
                ),
              ),
              if (isConnected || isConnecting) const SizedBox(width: 10),
              if (isConnected || isConnecting)
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: _c.danger,
                    side: BorderSide(color: _c.danger),
                    minimumSize: const Size(0, 44),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  icon: const Icon(Icons.bluetooth_disabled_rounded, size: 16),
                  label: const Text(
                    'Desconectar',
                    style: TextStyle(fontSize: 12),
                  ),
                  onPressed: () => widget.bleService.disconnect(),
                ),
            ],
          ),
          if (isDevMode) ...[
            const SizedBox(height: 8),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: _c.accent,
                side: BorderSide(
                  color: _c.accent.withValues(alpha: 0.5),
                ),
                minimumSize: const Size.fromHeight(38),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              icon: const Icon(Icons.description_outlined, size: 16),
              label: const Text(
                'Copiar Informe Técnico BLE Completo',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
              ),
              onPressed: _copyLogsToClipboard,
            ),
          ],
          if (!_connectionState.isReadyForNavigation && _scanError != null) ...[
            Container(
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: _c.danger.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: _c.danger.withValues(alpha: 0.4),
                ),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.error_outline_rounded,
                    color: _c.danger,
                    size: 18,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _scanError!,
                      style: TextStyle(
                        color: _c.danger,
                        fontSize: 11.5,
                        height: 1.3,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: Icon(
                      Icons.close_rounded,
                      size: 14,
                      color: _c.textSecondary,
                    ),
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(),
                    onPressed: () => setState(() => _scanError = null),
                  ),
                ],
              ),
            ),
          ],
          if (_devices.isEmpty)
            _buildEmptyDeviceState(isScanning)
          else ...[
            Row(
              children: [
                Text(
                  'Dispositivos encontrados (${_devices.length})',
                  style: TextStyle(
                    color: _c.textPrimary,
                    fontSize: 13,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const Spacer(),
                if (isScanning) ...[
                  SizedBox(
                    width: 12,
                    height: 12,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.5,
                      color: _c.accent,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    'Actualizando en vivo...',
                    style: TextStyle(
                      color: _c.accent,
                      fontSize: 11,
                    ),
                  ),
                ] else ...[
                  Icon(
                    Icons.check_circle_outline_rounded,
                    color: _c.success,
                    size: 14,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    'Búsqueda finalizada',
                    style: TextStyle(color: _c.success, fontSize: 11),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 8),
            Builder(
              builder: (context) {
                final settings = AppSettingsScope.maybeOf(context);
                final savedTripperMac = settings?.motorcycleTripperMac;
                final hasSavedTripperMac =
                    TripperDeviceSorter.normalizeMacForComparison(
                      savedTripperMac,
                    ).isNotEmpty;
                final activeMotoName = settings?.activeMotorcycle.displayName;
                final sortedDevices = TripperDeviceSorter.sortDiscoveredDevices(
                  _devices,
                  activeMotorcycleTripperMac: savedTripperMac,
                );
                return Column(
                  children: sortedDevices
                      .map(
                        (d) => _buildDeviceItem(
                          d,
                          isMyTripper: TripperDeviceSorter.matchesSavedMac(
                            d,
                            savedTripperMac,
                          ),
                          hasSavedTripperMac: hasSavedTripperMac,
                          activeMotoName: activeMotoName,
                        ),
                      )
                      .toList(),
                );
              },
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildDeviceItem(
    TripperDevice device, {
    bool isMyTripper = false,
    bool hasSavedTripperMac = false,
    String? activeMotoName,
  }) {
    final bool isThisConnected =
        widget.bleService.connectedDevice?.id == device.id &&
        _connectionState.isReadyForNavigation;
    final bool isThisConnecting =
        widget.bleService.connectedDevice?.id == device.id &&
        _connectionState == TripperConnectionState.connecting;

    final bool isUnnamed =
        device.name.trim().isEmpty ||
        device.name == 'Dispositivo BLE sin nombre';
    final String effectiveName = isUnnamed
        ? 'Dispositivo BLE sin nombre'
        : device.name.trim();
    final String effectiveId = device.id.trim().isEmpty
        ? 'ID no disponible'
        : device.id.trim();
    final bool isOtherNearbyTripper =
        !isMyTripper && device.isTripperCandidate && hasSavedTripperMac;
    final String cleanMotoName = (activeMotoName ?? '').trim();
    final String myTripperBadgeLabel = cleanMotoName.isNotEmpty
        ? 'Mi Tripper · $cleanMotoName'
        : 'Mi Tripper';

    Color rssiColor;
    if (device.rssi >= -65) {
      rssiColor = _c.success;
    } else if (device.rssi >= -80) {
      rssiColor = _c.gold;
    } else {
      rssiColor = _c.gold;
    }

    final Color cardBgColor = isMyTripper
        ? _c.accent.withValues(alpha: 0.12)
        : (isOtherNearbyTripper
              ? _c.surfaceInset
              : (device.isTripperCandidate
                    ? _c.gold.withValues(alpha: 0.08)
                    : _c.surfaceInset));
    final Color cardBorderColor = isMyTripper
        ? _c.accent.withValues(alpha: 0.78)
        : (isOtherNearbyTripper
              ? _c.borderStrong
              : (device.isTripperCandidate
                    ? _c.gold.withValues(alpha: 0.4)
                    : _c.border));
    final Color leadingIconColor = isMyTripper
        ? _c.accent
        : (isOtherNearbyTripper
              ? _c.textSecondary
              : (device.isTripperCandidate ? _c.gold : _c.textSecondary));

    return Container(
      key: ValueKey('discovered_ble_device_${device.id}'),
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: cardBgColor,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: cardBorderColor,
          width: isMyTripper ? 1.5 : 1.0,
        ),
      ),
      child: Row(
        children: [
          Icon(
            (isMyTripper || device.isTripperCandidate)
                ? Icons.two_wheeler_rounded
                : Icons.bluetooth_rounded,
            color: leadingIconColor,
            size: 24,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      effectiveName,
                      style: TextStyle(
                        color: isUnnamed ? _c.textSecondary : _c.textPrimary,
                        fontWeight: isUnnamed
                            ? FontWeight.normal
                            : FontWeight.bold,
                        fontStyle: isUnnamed
                            ? FontStyle.italic
                            : FontStyle.normal,
                        fontSize: 13,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (isMyTripper)
                      Container(
                        key: ValueKey('my_tripper_badge_${device.id}'),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: _c.accent.withValues(alpha: 0.18),
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(
                            color: _c.accent.withValues(alpha: 0.65),
                          ),
                        ),
                        child: Text(
                          myTripperBadgeLabel,
                          style: TextStyle(
                            color: _c.accent,
                            fontSize: 9.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      )
                    else if (isOtherNearbyTripper)
                      Container(
                        key: ValueKey('other_tripper_badge_${device.id}'),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: _c.border.withValues(alpha: 0.45),
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: _c.borderStrong),
                        ),
                        child: Text(
                          'Otro Tripper cercano',
                          style: TextStyle(
                            color: _c.textSecondary,
                            fontSize: 9.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      )
                    else if (device.isTripperCandidate)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: _c.gold.withValues(alpha: 0.2),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          'CANDIDATO TRIPPER (${device.confidenceLevel})',
                          style: TextStyle(
                            color: _c.gold,
                            fontSize: 9,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 3),
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        'ID: $effectiveId',
                        style: TextStyle(
                          color: _c.textSecondary,
                          fontSize: 11,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      '•',
                      style: TextStyle(color: _c.borderStrong, fontSize: 11),
                    ),
                    const SizedBox(width: 6),
                    Icon(
                      Icons.signal_cellular_alt_rounded,
                      size: 12,
                      color: rssiColor,
                    ),
                    const SizedBox(width: 3),
                    Text(
                      '${device.rssi} dBm',
                      style: TextStyle(
                        color: rssiColor,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
                if (device.technicalEvidence.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    device.technicalEvidence,
                    style: TextStyle(
                      color: device.isTripperCandidate
                          ? _c.gold.withValues(alpha: 0.9)
                          : _c.textMuted,
                      fontSize: 10,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (isThisConnected)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: Colors.green.shade900.withValues(alpha: 0.4),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: _c.success),
              ),
              child: Text(
                'CONECTADO',
                style: TextStyle(
                  color: _c.success,
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                ),
              ),
            )
          else if (isThisConnecting)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: _c.gold.withValues(alpha: 0.2),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: _c.gold),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        width: 10,
                        height: 10,
                        child: CircularProgressIndicator(
                          strokeWidth: 1.5,
                          color: _c.gold,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        _getPhaseLabel(
                          widget.bleService.currentConnectionPhase,
                        ),
                        style: TextStyle(
                          color: _c.gold,
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                IconButton(
                  tooltip: 'Cancelar conexión',
                  icon: Icon(
                    Icons.cancel_outlined,
                    color: _c.danger,
                    size: 20,
                  ),
                  visualDensity: VisualDensity.compact,
                  onPressed: () => widget.bleService.cancelPendingConnection(),
                ),
              ],
            )
          else
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: _c.accent,
                    side: BorderSide(color: _c.accent),
                    minimumSize: const Size(0, 36),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                  ),
                  onPressed: widget.bleService.isConnecting
                      ? null
                      : () => widget.bleService.probeGattOnly(device),
                  child: const Text(
                    'Sonda GATT',
                    style: TextStyle(fontSize: 11),
                  ),
                ),
                const SizedBox(width: 8),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: isMyTripper
                        ? _c.accent
                        : (isOtherNearbyTripper
                              ? _c.borderStrong
                              : (device.isTripperCandidate
                                    ? _c.gold
                                    : _c.border)),
                    foregroundColor: isMyTripper
                        ? _c.onAccent
                        : (isOtherNearbyTripper
                              ? _c.textPrimary
                              : (device.isTripperCandidate
                                    ? _c.pageBg
                                    : _c.textPrimary)),
                    minimumSize: const Size(0, 36),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                  ),
                  onPressed: widget.bleService.isConnecting
                      ? null
                      : () => unawaited(_handleConnectDevice(device)),
                  child: const Text('Conectar', style: TextStyle(fontSize: 12)),
                ),
              ],
            ),
        ],
      ),
    );
  }

  /// Guarda inmediatamente la MAC del Tripper Pod en la moto activa y en
  /// `paired_devices` al primer intento de conexión (sin esperar confirmación
  /// GATT completa) antes de invocar el enlace BLE.
  Future<void> _handleConnectDevice(TripperDevice device) async {
    try {
      final settings = AppSettingsScope.maybeRead(context);
      if (settings != null) {
        await settings.bindTripperMacOnConnectionAttempt(device.id);
      }
    } catch (_) {}
    try {
      await _reconnectionCoordinator.rememberDeviceOnAttempt(device);
    } catch (_) {}
    await widget.bleService.connect(device);
  }

  Widget _buildGattServicesSection() {
    final bool isConnected = _connectionState.isReadyForNavigation;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _c.cardBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.account_tree_outlined,
                color: _c.accent,
                size: 18,
              ),
              const SizedBox(width: 8),
              Text(
                'Servicios y Características GATT',
                style: TextStyle(
                  color: _c.textPrimary,
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const Spacer(),
              Text(
                isConnected
                    ? '${_gattServices.length} servicios'
                    : 'Sin enlace',
                style: TextStyle(
                  fontSize: 11,
                  color: isConnected
                      ? _c.success
                      : _c.textSecondary,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (!isConnected)
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: _c.surfaceInset,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                'Conecta un dispositivo BLE para inspeccionar su árbol de servicios, UUIDs y permisos.',
                style: TextStyle(
                  color: _c.textSecondary,
                  fontSize: 11.5,
                ),
              ),
            )
          else if (_gattServices.isEmpty)
            Text(
              'Leyendo servicios GATT del dispositivo...',
              style: TextStyle(color: _c.gold, fontSize: 11.5),
            )
          else
            Column(
              children: _gattServices.map((service) {
                return Container(
                  margin: const EdgeInsets.only(top: 8),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: _c.surfaceInset,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: _c.border),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Servicio UUID: ${service.uuid}',
                        style: TextStyle(
                          color: _c.accent,
                          fontSize: 11.5,
                          fontWeight: FontWeight.bold,
                          fontFamily: 'monospace',
                        ),
                      ),
                      const SizedBox(height: 6),
                      ...service.characteristics.map((char) {
                        return Padding(
                          padding: const EdgeInsets.only(left: 8, bottom: 4),
                          child: Text(
                            '• Char: ${char.uuid}\n  [${char.propertiesSummary}]',
                            style: TextStyle(
                              color: _c.textSecondary,
                              fontSize: 10,
                              fontFamily: 'monospace',
                            ),
                          ),
                        );
                      }),
                    ],
                  ),
                );
              }).toList(),
            ),
        ],
      ),
    );
  }

  Widget _buildVoiceTestSection() {
    final vs = widget.voiceService;
    final status = vs?.status ?? VoiceServiceStatus.uninitialized;
    final statusStr = _formatVoiceStatus(status);
    final statusColor = _getVoiceStatusColor(status);

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _c.cardBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.record_voice_over_rounded,
                color: _c.accent,
                size: 18,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Motor de Voz TTS',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: _c.textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: statusColor.withValues(alpha: 0.4)),
                ),
                child: Text(
                  statusStr,
                  maxLines: 1,
                  softWrap: false,
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.bold,
                    color: statusColor,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            vs?.statusMessage ??
                'Permite verificar que el sintetizador pronuncie español correctamente antes de salir a carretera.',
            style: TextStyle(
              color: _c.textSecondary,
              fontSize: 11.5,
              height: 1.3,
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: _c.accent,
                  foregroundColor: _c.onAccent,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                ),
                icon: Icon(
                  _isTestingVoice
                      ? Icons.hourglass_top_rounded
                      : Icons.volume_up_rounded,
                  size: 16,
                ),
                label: Text(
                  _isTestingVoice ? 'Probando...' : 'Probar voz',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                onPressed: _isTestingVoice ? null : _handleTestVoice,
              ),
              if (vs != null) ...[
                const SizedBox(width: 10),
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: vs.isMuted
                        ? _c.textSecondary
                        : _c.accent,
                    side: BorderSide(
                      color: vs.isMuted
                          ? _c.borderStrong
                          : _c.accent,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  icon: Icon(
                    vs.isMuted
                        ? Icons.volume_off_rounded
                        : Icons.volume_up_rounded,
                    size: 16,
                  ),
                  label: Text(
                    vs.isMuted ? 'Desilenciar' : 'Silenciar',
                    style: const TextStyle(fontSize: 12),
                  ),
                  onPressed: () {
                    setState(() {
                      vs.toggleMute();
                    });
                  },
                ),
              ],
            ],
          ),
          if (_voiceTestResult != null) ...[
            const SizedBox(height: 8),
            Text(
              _voiceTestResult!,
              style: TextStyle(
                fontSize: 11,
                color: _c.gold,
              ),
            ),
          ],
        ],
      ),
    );
  }

  String _formatVoiceStatus(VoiceServiceStatus s) {
    switch (s) {
      case VoiceServiceStatus.uninitialized:
        return 'Sin inicializar';
      case VoiceServiceStatus.initializing:
        return 'Inicializando voz';
      case VoiceServiceStatus.ready:
        return 'Voz lista';
      case VoiceServiceStatus.muted:
        return 'Voz silenciada';
      case VoiceServiceStatus.error:
        return 'Error de voz';
    }
  }

  Color _getVoiceStatusColor(VoiceServiceStatus s) {
    switch (s) {
      case VoiceServiceStatus.ready:
        return _c.success;
      case VoiceServiceStatus.muted:
        return _c.gold;
      case VoiceServiceStatus.initializing:
        return _c.accent;
      case VoiceServiceStatus.error:
        return _c.danger;
      case VoiceServiceStatus.uninitialized:
        return _c.textSecondary;
    }
  }

  Widget _buildProtocolStagesSection() {
    final bool isConnected = _connectionState.isReadyForNavigation;
    final bool hasCandidates = _devices.any((d) => d.isTripperCandidate);

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _c.cardBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.checklist_rounded,
                color: _c.accent,
                size: 18,
              ),
              SizedBox(width: 8),
              Text(
                'Fases de Validación — Royal Enfield Tripper',
                style: TextStyle(
                  color: _c.textPrimary,
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          _buildStageRow(
            stageNum: '1',
            title: 'Detección BLE (RE_DISP)',
            description:
                'Identificación de RE_DISP, prefijo OUI NXP 00:60:37 y servicio 01FF0100.',
            status: hasCandidates
                ? 'DETECTADO'
                : (_devices.isNotEmpty ? 'DISPOSITIVOS' : 'PENDIENTE'),
            isSuccess: _devices.isNotEmpty,
          ),
          Divider(color: _c.border, height: 16),
          _buildStageRow(
            stageNum: '2',
            title: 'Conexión GATT (Wireless UART)',
            description:
                'Enlace GATT sobre servicio 01ff0100 y característica 01ff0101.',
            status: isConnected ? 'ENLAZADO' : 'PENDIENTE',
            isSuccess: isConnected,
          ),
          Divider(color: _c.border, height: 16),
          _buildStageRow(
            stageNum: '3',
            title: 'Handshake, Reloj & Keepalive',
            description:
                'Trama resume (0x21 0x00), ajuste horario (0x50) y latido periódico cada 2s (0x03).',
            status: _connectionState.isReadyForNavigation
                ? 'ACTIVO (VERIFICADO)'
                : 'PENDIENTE',
            isSuccess: _connectionState.isReadyForNavigation,
          ),
          Divider(color: _c.border, height: 16),
          _buildStageRow(
            stageNum: '4',
            title: 'Protocolo de Navegación 20B',
            description:
                'Envío de maniobras (0x10 0x11), distancias y ETA con CRC16/CCITT-FALSE verificado.',
            status: widget.bleService.lastTransmissionResult != null
                ? 'TRANSMISIÓN PROBADA'
                : 'LISTO PARA ENVÍO',
            isSuccess: widget.bleService.lastTransmissionResult != null,
            highlightColor: _c.gold,
          ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Colors.amber.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: Colors.amber.withValues(alpha: 0.3)),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.shield_outlined,
                  color: _c.gold,
                  size: 18,
                ),
                SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'REstelar opera en modo de diagnóstico seguro no destructivo. No emite tramas de bytes especulativas ni altera la ECU o el velocímetro de la motocicleta.',
                    style: TextStyle(
                      color: _c.textSecondary,
                      fontSize: 11,
                      height: 1.3,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStageRow({
    required String stageNum,
    required String title,
    required String description,
    required String status,
    required bool isSuccess,
    Color? highlightColor,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 22,
          height: 22,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: isSuccess
                ? _c.success.withValues(alpha: 0.2)
                : _c.surfaceInset,
            shape: BoxShape.circle,
            border: Border.all(
              color: isSuccess ? _c.success : _c.borderStrong,
            ),
          ),
          child: Text(
            stageNum,
            style: TextStyle(
              color: isSuccess ? _c.success : _c.textSecondary,
              fontSize: 11,
              fontWeight: FontWeight.bold,
            ),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      color: _c.textPrimary,
                      fontSize: 12.5,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const Spacer(),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color:
                          (highlightColor ??
                                  (isSuccess
                                      ? _c.success
                                      : _c.borderStrong))
                              .withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      status,
                      style: TextStyle(
                        color:
                            highlightColor ??
                            (isSuccess ? _c.success : Colors.white60),
                        fontSize: 9,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 2),
              Text(
                description,
                style: TextStyle(
                  color: _c.textSecondary,
                  fontSize: 11,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildDiagnosticConsoleSection() {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _c.cardBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.terminal_rounded,
                color: _c.gold,
                size: 18,
              ),
              const SizedBox(width: 8),
              Text(
                'Consola de Diagnóstico en Vivo',
                style: TextStyle(
                  color: _c.textPrimary,
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const Spacer(),
              TextButton.icon(
                icon: Icon(
                  Icons.delete_sweep_outlined,
                  size: 16,
                  color: _c.textSecondary,
                ),
                label: Text(
                  'Limpiar',
                  style: TextStyle(
                    color: _c.textSecondary,
                    fontSize: 11,
                  ),
                ),
                onPressed: _clearAllDiagnosticLogs,
              ),
            ],
          ),
          const SizedBox(height: 8),
          Container(
            height: 180,
            width: double.infinity,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.7),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: _c.surfaceInset),
            ),
            child: _logs.isEmpty
                ? Text(
                    'Esperando eventos de navegación y Bluetooth...',
                    style: TextStyle(
                      color: _c.textMuted,
                      fontSize: 11,
                      fontFamily: 'monospace',
                    ),
                  )
                : ListView.builder(
                    controller: _logScrollController,
                    itemCount: _logs.length,
                    itemBuilder: (context, i) {
                      final log = _logs[i];
                      Color logColor = _c.textSecondary;
                      if (log.contains('TEST_TX_REJECTED') ||
                          log.contains('TEST_TX_WRITE_FAILED') ||
                          log.contains('Error') ||
                          log.contains('desactivado')) {
                        logColor = _c.danger;
                      } else if (log.contains('TEST_TX_WRITE_SUCCESS')) {
                        logColor = _c.success;
                      } else if (log.contains('TEST_TX_') ||
                          log.contains('CANDIDATO') ||
                          log.contains('VALIDADA')) {
                        logColor = _c.gold;
                      } else if (log.contains('MANIOBRA') ||
                          log.contains('UUID')) {
                        logColor = _c.accent;
                      }
                      return Text(
                        log,
                        style: TextStyle(
                          color: logColor,
                          fontSize: 10.5,
                          fontFamily: 'monospace',
                          height: 1.35,
                        ),
                      );
                    },
                  ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: _c.textPrimary,
                side: BorderSide(color: _c.borderStrong),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
              icon: const Icon(Icons.copy_rounded, size: 16),
              label: const Text(
                'Copiar diagnóstico completo al portapapeles',
                style: TextStyle(fontSize: 12),
              ),
              onPressed: _copyLogsToClipboard,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMetricChip({
    required String label,
    required String value,
    required IconData icon,
  }) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: _c.surfaceInset,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 12, color: _c.textSecondary),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: _c.textSecondary,
                      fontSize: 10,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: _c.textPrimary,
                fontSize: 12,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _formatDuration(Duration d) {
    final m = d.inMinutes;
    final s = d.inSeconds % 60;
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }
}
