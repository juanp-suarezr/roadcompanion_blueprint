import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../../../core/services/persistent_diagnostic_log_store.dart';
import '../../alerts/tripper_display_arbiter.dart';
import '../../domain/entities/tripper_connection_state.dart';
import '../../domain/entities/tripper_device.dart';
import '../../domain/entities/tripper_gatt_info.dart';
import '../../domain/entities/tripper_maneuver_payload.dart';
import '../../domain/services/navigation_diagnostic_logger.dart';
import '../../domain/services/tripper_ble_service.dart';
import '../../domain/services/tripper_protocol.dart';

/// Implementación de producción de [TripperBleService] empleando `flutter_blue_plus`.
///
/// Gestiona descubrimiento seguro, evaluación técnica de candidatos, enlace BLE
/// con el Tripper Pod de la Meteor 350 y registro de diagnóstico en tiempo real.
class FlutterBluePlusTripperService implements TripperBleService {
  static FlutterBluePlusTripperService? _instance;

  factory FlutterBluePlusTripperService() {
    return _instance ??= FlutterBluePlusTripperService._internal();
  }

  FlutterBluePlusTripperService._internal() {
    _log(
      'Servicio Tripper BLE inicializado. Plataforma: ${kIsWeb ? "Web" : Platform.operatingSystem}',
    );
  }

  /// Permite reiniciar la instancia en entornos de pruebas unitarias.
  @visibleForTesting
  static void resetInstance() {
    _instance?.dispose();
    _instance = null;
  }

  final _stateController = StreamController<TripperConnectionState>.broadcast();
  final _devicesController = StreamController<List<TripperDevice>>.broadcast();
  final _gattServicesController =
      StreamController<List<TripperGattService>>.broadcast();
  final _logController = StreamController<String>.broadcast();
  final _errorController = StreamController<String?>.broadcast();

  final List<String> _diagnosticLogs = [];
  final List<TripperDevice> _discoveredDevices = [];
  final List<TripperGattService> _discoveredGattServices = [];
  final List<TripperGattService> _lastDiscoveredGattServices = [];
  TripperConnectionState _currentState = TripperConnectionState.idle;
  TripperDevice? _connectedDevice;
  BluetoothDevice? _activeBleDevice;
  BluetoothCharacteristic? _writeCharacteristic;
  Timer? _keepAliveTimer;
  Timer? _probeRetentionTimer;
  int _probeRetentionSeconds = 0;
  DateTime? _lastPacketSentTime;
  DateTime? _lastPacketReceivedTime;
  DateTime? _lastNavPacketSentTime;
  String? _lastNavPacketSentHex;
  DateTime? _lastKeepAliveSentTime;
  bool _isLocalDisconnectRequested = false;
  DateTime? _connectedSince;
  int _disconnectCount = 0;
  static const String code19AuthErrorStage = 'autenticacion_codigo_19';
  static const String code19CycleSwitchGuidance =
      'El Tripper Pod cerró la conexión en frío (Código 19). '
      'Apaga el switch de la moto ~15 segundos y vuelve a encenderlo para liberar la sesión retenida.';

  String? _lastPacketSentHex;
  String? _lastTransmissionResult;
  String? _lastErrorStage;
  String? _lastErrorDetail;
  int? _lastDisconnectCode;
  bool _hadConnectedSession = false;
  bool _hasSentAppTrafficInSession = false;

  final List<_QueuedPacket> _packetQueue = [];
  bool _isProcessingQueue = false;
  bool _isNativeWriteInFlight = false;
  bool _isGattBusyOrCompromised = false;
  int _gattSessionEpoch = 0;
  int _connectionAttemptId = 0;
  Uint8List? _activeNavPacket;
  String? _activeNavDescription;
  bool _isNavScreenActive = false;
  bool _isTestManeuverActive = false;
  String? _nextCorrelationId;
  TripperDisplayArbiter? _displayArbiter;

  TripperDisplayArbiter get _arbiter =>
      _displayArbiter ?? TripperDisplayArbiter.instance;

  /// Permite inyectar un [TripperDisplayArbiter] específico en pruebas unitarias.
  @visibleForTesting
  void setDisplayArbiter(TripperDisplayArbiter? arbiter) {
    _displayArbiter = arbiter;
  }

  void setNextCorrelationId(String? correlationId) {
    _nextCorrelationId = correlationId;
  }

  @override
  bool get isNavScreenActive => _isNavScreenActive;

  @override
  bool get isTestManeuverActive => _isTestManeuverActive;

  static const MethodChannel _controlChannel = MethodChannel(
    'es.estela/bridge_controls',
  );
  static const MethodChannel _foregroundServiceChannel = MethodChannel(
    'es.estela/tripper_foreground_service',
  );
  static const EventChannel _gattServerEventChannel = EventChannel(
    'es.estela/tripper_gatt_server_events',
  );
  StreamSubscription? _gattServerSubscription;
  bool _isForegroundSessionActive = false;

  @visibleForTesting
  bool enableForegroundServiceChannelInTests = false;

  StreamSubscription? _scanSubscription;
  StreamSubscription? _deviceStateSubscription;
  String? _lastScanError;
  bool _isConnecting = false;
  bool _isCancelRequested = false;
  String? _currentConnectionPhase;

  bool isLocalGattServerEnabled = true;

  @visibleForTesting
  Future<void> Function(BluetoothDevice bleDevice)? testDeviceConnector;

  @visibleForTesting
  Future<void> Function(BluetoothDevice bleDevice)? testDeviceDisconnector;

  @visibleForTesting
  Future<List<BluetoothService>> Function(
    BluetoothDevice bleDevice,
    TripperDevice device,
  )?
  testServicesDiscoverer;

  @visibleForTesting
  bool Function(BluetoothDevice bleDevice)? testIsConnectedOverride;

  @visibleForTesting
  Stream<BluetoothConnectionState>? testConnectionStateStream;

  @visibleForTesting
  Future<void> Function(List<int> bytes, {required bool withoutResponse})?
  testCharacteristicWriter;

  @visibleForTesting
  BluetoothBondState Function(BluetoothDevice bleDevice)? testBondStateOverride;

  @visibleForTesting
  Stream<BluetoothBondState>? testBondStateStream;

  @visibleForTesting
  DisconnectReason? Function(BluetoothDevice bleDevice)?
  testDisconnectReasonOverride;

  /// Enfriamiento tras liberar handle GATT antes del reintento único ante Código 19 en autenticación.
  @visibleForTesting
  Duration code19AuthRetryDelay = const Duration(milliseconds: 1800);

  Future<void> startLocalGattServer() async {
    await _ensureLocalGattServerStarted();
  }

  Future<void> stopLocalGattServer() async {
    if (kIsWeb || !Platform.isAndroid) return;
    try {
      await _controlChannel.invokeMethod('stopTripperGattServer');
      await _gattServerSubscription?.cancel();
      _gattServerSubscription = null;
      _log('[GATT-SERVER-LOCAL] Servidor GATT local detenido limpiamente.');
    } catch (e) {
      _log('[GATT-SERVER-LOCAL] Aviso al detener servidor GATT local: $e');
    }
  }

  Future<void> _ensureLocalGattServerStarted() async {
    if (kIsWeb || !Platform.isAndroid) return;
    try {
      final res = await _controlChannel.invokeMethod<Map>(
        'startTripperGattServer',
      );
      final msg = res?['message'] ?? 'OK';
      final ok = res?['success'] ?? false;
      _log('[GATT-SERVER-LOCAL] ${ok ? "Iniciado" : "Aviso"}: $msg');

      _gattServerSubscription ??= _gattServerEventChannel
          .receiveBroadcastStream()
          .listen(
            (dynamic event) {
              if (event is Map) {
                final type = event['type'];
                if (type == 'data') {
                  final hex = event['hex'];
                  final addr = event['address'];
                  _lastPacketReceivedTime = DateTime.now();
                  _log('[RX-GATT-SERVER] ($addr): $hex');
                } else if (type == 'connection') {
                  final state = event['state'];
                  final addr = event['address'];
                  _log('[GATT-SERVER-LOCAL] Periférico ($addr) estado: $state');
                }
              }
            },
            onError: (err) {
              _log('[GATT-SERVER-LOCAL] Error en stream de eventos: $err');
            },
          );
    } catch (e) {
      _log('[GATT-SERVER-LOCAL] No se pudo inicializar: $e');
    }
  }

  @override
  bool get isConnecting => _isConnecting;

  @override
  String? get currentConnectionPhase => _currentConnectionPhase;

  @override
  Stream<TripperConnectionState> get stateStream => _stateController.stream;

  @override
  TripperConnectionState get currentState => _currentState;

  @override
  TripperDevice? get connectedDevice => _connectedDevice;

  @override
  Stream<List<TripperDevice>> get discoveredDevicesStream =>
      _devicesController.stream;

  @override
  List<TripperDevice> get discoveredDevices =>
      List.unmodifiable(_discoveredDevices);

  @override
  Stream<List<TripperGattService>> get discoveredGattServicesStream =>
      _gattServicesController.stream;

  @override
  List<TripperGattService> get discoveredGattServices =>
      _discoveredGattServices.isNotEmpty
          ? List.unmodifiable(_discoveredGattServices)
          : List.unmodifiable(_lastDiscoveredGattServices);

  @override
  Stream<String> get diagnosticLogStream => _logController.stream;

  @override
  List<String> get diagnosticLogs => List.unmodifiable(_diagnosticLogs);

  @override
  String? get lastScanError => _lastScanError;

  @override
  Stream<String?> get scanErrorStream => _errorController.stream;

  @override
  String? get lastPacketSentHex => _lastPacketSentHex;

  @override
  DateTime? get lastNavPacketSentTime => _lastNavPacketSentTime;

  @override
  String? get lastNavPacketSentHex => _lastNavPacketSentHex;

  @override
  DateTime? get lastKeepAliveSentTime => _lastKeepAliveSentTime;

  @override
  bool get isLocalDisconnectRequested => _isLocalDisconnectRequested;

  @override
  String? get lastTransmissionResult => _lastTransmissionResult;

  @override
  DateTime? get connectedSince => _connectedSince;

  @override
  int get disconnectCount => _disconnectCount;

  @override
  String? get lastErrorStage => _lastErrorStage;

  @override
  String? get lastErrorDetail => _lastErrorDetail;

  void _setState(TripperConnectionState state) {
    _currentState = state;
    if (state.isReadyForNavigation) {
      _hadConnectedSession = true;
      // Limpia el estado de error visible en UI cuando el enlace ya está activo
      // (el historial completo permanece intacto en _diagnosticLogs).
      _lastErrorStage = null;
      _lastErrorDetail = null;
      _lastScanError = null;
    }
    if (!_stateController.isClosed) {
      _stateController.add(state);
    }
    _log('Estado conexión BLE: ${state.displayName} (${state.name})');
    if (state == TripperConnectionState.connected ||
        state == TripperConnectionState.bidirectionalVerified ||
        state == TripperConnectionState.testMessageSent ||
        state == TripperConnectionState.disconnected ||
        state == TripperConnectionState.error) {
      final extra = state == TripperConnectionState.disconnected
          ? (_lastDisconnectCode != null
                ? ' | code=$_lastDisconnectCode | phase=${_currentConnectionPhase ?? "n/a"}'
                : ' | phase=${_currentConnectionPhase ?? "n/a"}')
          : (state == TripperConnectionState.error
                ? ' | stage=${_lastErrorStage ?? "n/a"} | detail=${_lastErrorDetail ?? "n/a"}'
                : (_connectedDevice != null
                      ? ' | dev=${_connectedDevice!.name} (${_connectedDevice!.id})'
                      : ''));
      PersistentDiagnosticLogStore.instance.recordBleEvent(
        'STATE=${state.name}$extra',
      );
    }
    _syncForegroundServiceForState(state);
    if (state == TripperConnectionState.disconnected ||
        state == TripperConnectionState.idle) {
      try {
        _arbiter.onNavigationStopped(fromDisconnect: true);
      } catch (_) {}
    }
  }

  void _syncForegroundServiceForState(TripperConnectionState state) {
    if (state == TripperConnectionState.connected ||
        state == TripperConnectionState.testMessageSent ||
        state == TripperConnectionState.bidirectionalVerified) {
      unawaited(_startForegroundSession());
    } else if (state == TripperConnectionState.disconnected ||
        state == TripperConnectionState.idle) {
      unawaited(_stopForegroundSession());
    }
  }

  Future<void> _startForegroundSession() async {
    if (_isForegroundSessionActive) return;
    if (kIsWeb ||
        (!Platform.isAndroid && !enableForegroundServiceChannelInTests)) {
      return;
    }
    _isForegroundSessionActive = true;
    try {
      final res = await _foregroundServiceChannel.invokeMethod<dynamic>(
        'startForegroundSession',
      );
      if (res is Map && res['success'] == false) {
        _isForegroundSessionActive = false;
        _log(
          '[FOREGROUND-SERVICE] Aviso al iniciar sesión en primer plano: ${res['message'] ?? 'rechazado por el sistema'}. La conexión BLE continúa activa.',
        );
      } else {
        _log(
          '[FOREGROUND-SERVICE] Sesión BLE en primer plano iniciada (TripperForegroundService).',
        );
      }
    } catch (e) {
      _isForegroundSessionActive = false;
      _log(
        '[FOREGROUND-SERVICE] No se pudo iniciar ForegroundService ($e). La conexión BLE continúa activa sin interrupción.',
      );
    }
  }

  Future<void> _stopForegroundSession() async {
    if (!_isForegroundSessionActive) return;
    _isForegroundSessionActive = false;
    if (kIsWeb ||
        (!Platform.isAndroid && !enableForegroundServiceChannelInTests)) {
      return;
    }
    try {
      await _foregroundServiceChannel.invokeMethod<dynamic>(
        'stopForegroundSession',
      );
      _log(
        '[FOREGROUND-SERVICE] Sesión BLE en primer plano detenida (TripperForegroundService).',
      );
    } catch (e) {
      _log(
        '[FOREGROUND-SERVICE] Aviso al detener ForegroundService: $e',
      );
    }
  }

  void _log(String message) {
    final now = DateTime.now();
    final timestamp = now.toIso8601String().substring(11, 23);
    final entry = '[$timestamp] $message';
    _diagnosticLogs.add(entry);
    if (_diagnosticLogs.length > 500) {
      _diagnosticLogs.removeAt(0);
    }
    if (!_logController.isClosed) {
      _logController.add(entry);
    }
  }

  @override
  Future<bool> isBluetoothAvailable() async {
    try {
      if (kIsWeb) return false;
      final supported = await FlutterBluePlus.isSupported;
      if (!supported) {
        _log('Bluetooth LE no está soportado en este hardware.');
        return false;
      }
      final adapterState = await FlutterBluePlus.adapterState.first;
      final isAvailable = adapterState == BluetoothAdapterState.on;
      _log('Estado adaptador Bluetooth: ${adapterState.name}');
      return isAvailable;
    } catch (e) {
      _log('Aviso al comprobar disponibilidad Bluetooth: $e');
      return false;
    }
  }

  @override
  Future<void> startScan({
    Duration timeout = const Duration(seconds: 15),
  }) async {
    try {
      _lastScanError = null;
      _errorController.add(null);
      _discoveredDevices.clear();
      _devicesController.add(List.unmodifiable(_discoveredDevices));
      _setState(TripperConnectionState.scanning);
      _log(
        '[SCAN-INICIO] Preparando búsqueda BLE (duración máxima: ${timeout.inSeconds}s)...',
      );

      final isAvailable = await isBluetoothAvailable();
      if (!isAvailable) {
        _setState(TripperConnectionState.bluetoothDisabled);
        _log(
          '[SCAN-ERROR] No se puede escanear: el Bluetooth está desactivado.',
        );
        return;
      }

      // Detener cualquier escaneo residual previo en el adaptador Android
      if (!kIsWeb && FlutterBluePlus.isScanningNow) {
        _log(
          '[SCAN-RESET] Deteniendo escaneo previo activo en el adaptador Bluetooth...',
        );
        try {
          await FlutterBluePlus.stopScan();
          await Future.delayed(const Duration(milliseconds: 150));
        } catch (stopErr) {
          _log(
            '[SCAN-RESET] Aviso al reiniciar adaptador de escaneo: $stopErr',
          );
        }
      }

      // Auditoría de permisos en Android 12+ (BLUETOOTH_SCAN, BLUETOOTH_CONNECT)
      if (!kIsWeb && Platform.isAndroid) {
        try {
          final scanPerm = await Permission.bluetoothScan.status;
          final connectPerm = await Permission.bluetoothConnect.status;
          _log(
            '[SCAN-PERMISOS] Estado permisos Android: Scan=${scanPerm.name}, Connect=${connectPerm.name}',
          );
        } catch (permErr) {
          _log('[SCAN-PERMISOS] Info consulta permisos: $permErr');
        }
      }

      // Consulta preventiva de dispositivos vinculados en el sistema (por si RE_DISP ya está emparejado en el OS)
      if (!kIsWeb && Platform.isAndroid) {
        try {
          final bonded = await FlutterBluePlus.bondedDevices;
          if (bonded.isNotEmpty) {
            _log(
              '[SCAN-VINCULADOS] Consultando ${bonded.length} periférico(s) vinculado(s) en Android...',
            );
            for (final b in bonded) {
              final rawName = b.platformName.trim().isNotEmpty
                  ? b.platformName
                  : (b.advName.trim().isNotEmpty ? b.advName : '');
              final devId = b.remoteId.str.trim();
              if (devId.isNotEmpty) {
                final evaluated = TripperDevice.evaluate(
                  id: devId,
                  name: rawName,
                  rssi: -50,
                );
                final idx = _discoveredDevices.indexWhere(
                  (d) => d.id == evaluated.id,
                );
                if (idx < 0) {
                  _discoveredDevices.add(evaluated);
                  _log(
                    '[SCAN-VINCULADO] Dispositivo vinculado registrado: "${evaluated.name}" [ID: ${evaluated.id}] (Candidato: ${evaluated.isTripperCandidate})',
                  );
                }
              }
            }
            _devicesController.add(List.unmodifiable(_discoveredDevices));
          }
        } catch (bErr) {
          _log('[SCAN-VINCULADOS] Info consulta vinculados: $bErr');
        }
      }

      await _scanSubscription?.cancel();
      _scanSubscription = FlutterBluePlus.scanResults.listen(
        (results) {
          for (final r in results) {
            try {
              final rawName = r.advertisementData.advName.trim().isNotEmpty
                  ? r.advertisementData.advName
                  : (r.device.platformName.trim().isNotEmpty
                        ? r.device.platformName
                        : (r.device.advName.trim().isNotEmpty
                              ? r.device.advName
                              : ''));

              final deviceId = r.device.remoteId.str.trim().isNotEmpty
                  ? r.device.remoteId.str.trim()
                  : 'ID_NO_DISPONIBLE';

              final List<String> serviceUuids = [];
              try {
                for (final u in r.advertisementData.serviceUuids) {
                  serviceUuids.add(u.toString());
                }
              } catch (uErr) {
                _log(
                  '[SCAN-UUID-AVISO] Error al extraer UUIDs para $deviceId: $uErr',
                );
              }

              final evaluated = TripperDevice.evaluate(
                id: deviceId,
                name: rawName,
                rssi: r.rssi,
                serviceUuids: serviceUuids,
                manufacturerData: r.advertisementData.manufacturerData,
              );

              final existingIndex = _discoveredDevices.indexWhere(
                (d) => d.id == evaluated.id,
              );
              if (existingIndex >= 0) {
                // Actualizar RSSI y nombre sin duplicar el identificador
                final old = _discoveredDevices[existingIndex];
                final shouldUpdate =
                    old.rssi != evaluated.rssi ||
                    old.name != evaluated.name ||
                    (!old.isTripperCandidate && evaluated.isTripperCandidate);
                if (shouldUpdate) {
                  _discoveredDevices[existingIndex] = evaluated;
                  if (!old.isTripperCandidate && evaluated.isTripperCandidate) {
                    _log(
                      '[SCAN-CANDIDATO] ¡CANDIDATO TRIPPER IDENTIFICADO!: "${evaluated.name}" (${evaluated.id}) RSSI: ${evaluated.rssi} dBm [Confianza: ${evaluated.confidenceLevel}]',
                    );
                  } else if (evaluated.isTripperCandidate || evaluated.name.toUpperCase().contains('RE_DISP')) {
                    _log(
                      '[SCAN-TELEMETRIA-RSSI] Anuncio actualizado de "${evaluated.name}" (${evaluated.id}): RSSI ${evaluated.rssi} dBm (previo: ${old.rssi} dBm)',
                    );
                  }
                }
              } else {
                _discoveredDevices.add(evaluated);
                _log(
                  '[SCAN-RESULTADO] Dispositivo detectado: "${evaluated.name}" [ID: ${evaluated.id}] RSSI: ${evaluated.rssi} dBm',
                );
                if (evaluated.isTripperCandidate) {
                  _log(
                    '¡CANDIDATO TRIPPER DETECTADO!: "${evaluated.name}" (${evaluated.id}) RSSI: ${evaluated.rssi} dBm [Confianza: ${evaluated.confidenceLevel}]',
                  );
                }
              }
            } catch (itemErr) {
              final errMsg =
                  'Error al procesar dispositivo BLE (${r.device.remoteId.str}): $itemErr';
              _log('[SCAN-ITEM-ERROR] $errMsg');
              _lastScanError = errMsg;
              _errorController.add(errMsg);
            }
          }
          _devicesController.add(List.unmodifiable(_discoveredDevices));
        },
        onError: (e) {
          final errMsg = 'Error en flujo de resultados de escaneo BLE: $e';
          _log('[SCAN-STREAM-ERROR] $errMsg');
          _lastScanError = errMsg;
          _errorController.add(errMsg);
        },
      );

      // androidLegacy: true fuerza al radio BLE a escanear paquetes publicitarios estándar 1M PHY (Bluetooth 4.2 LE),
      // lo cual es indispensable para el Royal Enfield Tripper Pod y evita anomalías en controladores BLE Samsung/Android 14.
      _log(
        '[SCAN-RADIO] Iniciando escáner BLE en modo legacy 1M PHY (timeout: ${timeout.inSeconds}s)...',
      );
      await FlutterBluePlus.startScan(
        timeout: timeout,
        androidLegacy: true,
        androidScanMode: AndroidScanMode.lowLatency,
      );

      try {
        await FlutterBluePlus.isScanning
            .where((s) => !s)
            .first
            .timeout(timeout + const Duration(seconds: 2));
      } catch (_) {
        _log('[SCAN-TIMEOUT] Límite de tiempo agotado. Deteniendo escáner...');
        await FlutterBluePlus.stopScan();
      }

      await _scanSubscription?.cancel();
      _scanSubscription = null;

      if (_currentState == TripperConnectionState.scanning) {
        _setState(TripperConnectionState.idle);
        _devicesController.add(List.unmodifiable(_discoveredDevices));
        _log(
          '[SCAN-FINALIZADO] Escaneo BLE completado. Dispositivos totales detectados: ${_discoveredDevices.length}',
        );
      }
    } catch (e) {
      _setState(TripperConnectionState.error);
      final errMsg = 'Error durante el escaneo BLE: $e';
      _log('[SCAN-ERROR] $errMsg');
      _lastScanError = errMsg;
      _errorController.add(errMsg);
    }
  }

  @override
  Future<void> stopScan() async {
    try {
      _log('[SCAN-CANCEL] Cancelando escaneo BLE a solicitud del usuario...');
      await FlutterBluePlus.stopScan();
      await _scanSubscription?.cancel();
      _scanSubscription = null;
      if (_currentState == TripperConnectionState.scanning) {
        _setState(TripperConnectionState.idle);
        _devicesController.add(List.unmodifiable(_discoveredDevices));
        _log(
          '[SCAN-CANCEL] Escaneo BLE detenido manualmente. Dispositivos detectados: ${_discoveredDevices.length}',
        );
      }
    } catch (e) {
      _log('[SCAN-ERROR] Aviso al detener escaneo BLE: $e');
    }
  }

  @override
  void clearDiscoveredDevices() {
    _discoveredDevices.clear();
    _devicesController.add(List.unmodifiable(_discoveredDevices));
    _log('Lista de dispositivos descubiertos reiniciada.');
  }

  void dispose() {
    unawaited(_stopForegroundSession());
    _probeRetentionTimer?.cancel();
    _probeRetentionTimer = null;
    _keepAliveTimer?.cancel();
    _keepAliveTimer = null;
    _scanSubscription?.cancel();
    _scanSubscription = null;
    _deviceStateSubscription?.cancel();
    _deviceStateSubscription = null;
    _gattServerSubscription?.cancel();
    _gattServerSubscription = null;
    _clearQueue(reason: 'Servicio desechado (dispose)');
    _stateController.close();
    _devicesController.close();
    _gattServicesController.close();
    _logController.close();
    _errorController.close();
  }

  @override
  Future<void> cancelPendingConnection() async {
    if (!_isConnecting) return;
    _isCancelRequested = true;
    _gattSessionEpoch++;
    _currentConnectionPhase = 'cancelado';
    _log(
      '[CONEXION-CANCEL] Cancelación de conexión solicitada expresamente por el usuario (epoch avanzado a $_gattSessionEpoch).',
    );
    try {
      await _activeBleDevice?.disconnect();
    } catch (_) {}
    _isConnecting = false;
    _setState(TripperConnectionState.idle);
  }

  @override
  Future<bool> probeGattOnly(TripperDevice device) async {
    return _connectInternal(device, probeOnly: true, retryAttempt: 0);
  }

  @override
  Future<bool> connect(TripperDevice device) async {
    return _connectInternal(device, probeOnly: false, retryAttempt: 0);
  }

  /// Conecta directamente al dispositivo identificado por [deviceId] (MAC)
  /// reutilizando [connect] sin iniciar un escaneo BLE general.
  Future<bool> connectByDeviceId(
    String deviceId, {
    String displayName = 'RE_DISP',
  }) async {
    final normalizedId = deviceId.trim();
    if (normalizedId.isEmpty) return false;
    final device = TripperDevice.evaluate(
      id: normalizedId,
      name: displayName.trim().isNotEmpty ? displayName.trim() : 'RE_DISP',
      rssi: 0,
    );
    return connect(device);
  }

  void _handleDeviceDisconnection({
    required bool wasLocal,
    DisconnectReason? reason,
    int? overrideCode,
    String? overrideDescription,
    String? contextPhase,
    bool hadActiveNavigation = false,
  }) {
    final now = DateTime.now();
    final msSinceLastTx = _lastPacketSentTime != null
        ? now.difference(_lastPacketSentTime!).inMilliseconds
        : -1;
    final msSinceLastRx = _lastPacketReceivedTime != null
        ? now.difference(_lastPacketReceivedTime!).inMilliseconds
        : -1;
    final msSinceLastNav = _lastNavPacketSentTime != null
        ? now.difference(_lastNavPacketSentTime!).inMilliseconds
        : -1;
    final msSinceLastKeepAlive = _lastKeepAliveSentTime != null
        ? now.difference(_lastKeepAliveSentTime!).inMilliseconds
        : -1;

    final effectiveCode = reason?.code ?? overrideCode;
    final effectiveDesc = reason?.description ?? overrideDescription;

    _disconnectCount++;
    if (effectiveCode != null) {
      _lastDisconnectCode = effectiveCode;
    }
    if (effectiveCode == 8) {
      _hadConnectedSession = true;
    }
    if (wasLocal) {
      _hadConnectedSession = false;
    }
    _probeRetentionTimer?.cancel();
    _probeRetentionTimer = null;
    _keepAliveTimer?.cancel();
    _keepAliveTimer = null;
    _writeCharacteristic = null;
    _connectedDevice = null;
    _activeBleDevice = null;
    _activeNavPacket = null;
    _activeNavDescription = null;
    _isNavScreenActive = false;
    _isTestManeuverActive = false;
    _gattSessionEpoch++;
    _isNativeWriteInFlight = false;
    _isGattBusyOrCompromised = false;
    _clearQueue(reason: 'Desconexión de enlace BLE');
    _discoveredGattServices.clear();
    _gattServicesController.add(const []);
    _currentConnectionPhase = 'desconectado';
    _setState(TripperConnectionState.disconnected);

    final reasonStr = effectiveCode != null
        ? ' [Código nativo: $effectiveCode - ${effectiveDesc ?? "desconocido"}]'
        : '';

    PersistentDiagnosticLogStore.instance.recordBleEvent(
      'DISCONNECT code=${effectiveCode ?? "N/A"} (${effectiveDesc ?? "N/A"}) | '
      'local=$wasLocal | navActive=$hadActiveNavigation | phase=${contextPhase ?? "n/a"}',
    );

    if (wasLocal) {
      _log(
        '[BLE-DISCONNECT-EVENT: LOCAL_REQUESTED] Desconexión completada tras solicitud local. '
        'Fase previa: ${contextPhase ?? "desconocida"} | '
        'Desconexión acumulada #$_disconnectCount | '
        'Tiempo desde último TX: ${msSinceLastTx >= 0 ? "${msSinceLastTx}ms" : "N/A"} | '
        'Tiempo desde último RX: ${msSinceLastRx >= 0 ? "${msSinceLastRx}ms" : "N/A"}',
      );
    } else if (hadActiveNavigation) {
      final isWatchdog = msSinceLastNav >= 4000;
      _log(
        '[BLE-DISCONNECT-EVENT: REMOTE_PEER_DURING_NAV]$reasonStr El enlace BLE fue terminado durante navegación activa. '
        'Fase previa: ${contextPhase ?? "navegacion"} | '
        'Desconexión acumulada #$_disconnectCount | '
        'Tiempo desde última trama navegación (0x10 0x11): ${msSinceLastNav >= 0 ? "${msSinceLastNav}ms" : "N/A"} | '
        'Tiempo desde último keepalive (PING_FW): ${msSinceLastKeepAlive >= 0 ? "${msSinceLastKeepAlive}ms" : "N/A"} | '
        'Última trama enviada: ${_lastPacketSentHex ?? "ninguna"}'
        '${isWatchdog ? " | DIAGNÓSTICO: Posible expiración de watchdog de pantalla del firmware del Tripper Pod (cesaron tramas de navegación hace ${msSinceLastNav}ms)." : ""}',
      );
    } else {
      _log(
        '[BLE-DISCONNECT-EVENT: REMOTE_PEER_OR_STACK]$reasonStr El enlace BLE fue terminado por el periférico o la pila nativa fuera de navegación activa. '
        'Fase previa: ${contextPhase ?? "reposo"} | '
        'Desconexión acumulada #$_disconnectCount | '
        'Tiempo desde último TX: ${msSinceLastTx >= 0 ? "${msSinceLastTx}ms" : "N/A"} | '
        'Tiempo desde último RX: ${msSinceLastRx >= 0 ? "${msSinceLastRx}ms" : "N/A"} | '
        'Última trama enviada: ${_lastPacketSentHex ?? "ninguna"}',
      );

      if (effectiveCode == 19) {
        final elapsedActive = _connectedSince != null
            ? now.difference(_connectedSince!).inMilliseconds
            : -1;
        _log(
          '[BLE-DISCONNECT-DIAGNOSTICO: CODIGO_19] Causa nativa: REMOTE_USER_TERMINATED_CONNECTION (0x13). '
          'El microcontrolador del Tripper Pod envió activamente un paquete LL_TERMINATE_IND para cerrar el enlace. '
          'Fase en que ocurrió: "${contextPhase ?? _currentState.name}" | '
          'Tiempo de conexión activa retenida: ${elapsedActive >= 0 ? "${elapsedActive}ms" : "N/A"}.',
        );
        if (!_hasSentAppTrafficInSession) {
          _log(
            '-> Hecho comprobado: La desconexión ocurrió antes de emitir tramas de aplicación (handshake/navegación). '
            'El socket no cayó por pérdida de señal RF (RSSI registrado previamente: favorable) ni por timeout local de Android.',
          );
        } else {
          _log(
            '-> Hecho comprobado: La desconexión ocurrió después de haber emitido tramas de aplicación (CMD_SET_TIME, alertas o PING_FW; '
            'último TX hace ${msSinceLastTx >= 0 ? "${msSinceLastTx}ms" : "N/A"}, último keepalive hace ${msSinceLastKeepAlive >= 0 ? "${msSinceLastKeepAlive}ms" : "N/A"}).',
          );
        }
        _log(
          '-> Hipótesis técnica: El firmware del Tripper Pod cerró la sesión por decisión interna (posible requisito de vinculación OS / bonding previo en el Bluetooth del teléfono, o expiración de temporizador de enlace en frío sin tráfico).',
        );
      }
    }
    _isLocalDisconnectRequested = false;
  }

  Future<bool> _connectInternal(
    TripperDevice device, {
    required bool probeOnly,
    int retryAttempt = 0,
  }) async {
    if (_isConnecting) {
      _log('Intento de conexión ignorado: ya existe una conexión en curso.');
      return false;
    }

    _isConnecting = true;
    _isCancelRequested = false;
    _lastDisconnectCode = null;
    _hasSentAppTrafficInSession = false;
    if (retryAttempt == 0) {
      _lastErrorStage = null;
      _lastErrorDetail = null;
    }
    _connectionAttemptId++;
    final attemptId = _connectionAttemptId;
    _gattSessionEpoch++;
    final sessionEpoch = _gattSessionEpoch;
    _isNativeWriteInFlight = false;
    _isGattBusyOrCompromised = false;
    final stopwatch = Stopwatch()..start();

    final nowIso = DateTime.now().toIso8601String();
    _log(
      '=== INTENTO DE CONEXIÓN BLE #$attemptId (Reintento: $retryAttempt, Epoch: $sessionEpoch) ${probeOnly ? "(MODO SONDA GATT AISLADA)" : "(PROTOCOLO COMPLETO)"} ===',
    );
    _log(
      'Hora: $nowIso | Dispositivo: "${device.name}" | ID: ${device.id} | RSSI: ${device.rssi} dBm',
    );
    _log(
      'Candidato Tripper: ${device.isTripperCandidate} (Confianza: ${device.confidenceLevel})',
    );
    if (device.name.toUpperCase().contains('RE_DISP')) {
      _log(
        'NOTA: Dispositivo detectado coincide con el candidato RE_DISP. Identidad NO confirmada hasta verificar especificación GATT.',
      );
    }

    StreamSubscription<BluetoothBondState>? bondSubscription;

    try {
      // 0. Servidor GATT local: aislado del cliente GATT para evitar colisiones nativas en Android 16
      if (isLocalGattServerEnabled) {
        _log('[GATT-SERVER-LOCAL] Inicializando servidor GATT local opcional...');
        await _ensureLocalGattServerStarted();
      } else {
        _log(
          '[GATT-SERVER-LOCAL] Servidor GATT local desactivado (aislamiento estricto de cliente central BLE para evitar colisiones de tabla de atributos).',
        );
      }

      // 1. Detener el escaneo previo y esperar estabilización del stack nativo
      _currentConnectionPhase = 'deteniendo_escaneo';
      _log(
        'Fase 1/6: Deteniendo escaneo BLE previo para liberar el controlador Bluetooth...',
      );
      if (FlutterBluePlus.isScanningNow) {
        await FlutterBluePlus.stopScan();
        try {
          await FlutterBluePlus.isScanning
              .where((s) => !s)
              .first
              .timeout(const Duration(seconds: 3));
        } catch (_) {}
      }
      await _scanSubscription?.cancel();
      _scanSubscription = null;

      // Holgura imprescindible para Samsung Galaxy / Android 16 antes de iniciar conexión directa
      await Future.delayed(const Duration(milliseconds: 350));

      if (_isCancelRequested) {
        _log('[CONEXION-ABORTADA] Conexión cancelada por el usuario antes de iniciar el enlace.');
        _currentConnectionPhase = 'cancelado';
        _isConnecting = false;
        _setState(TripperConnectionState.idle);
        return false;
      }

      if (sessionEpoch != _gattSessionEpoch) {
        _log(
          '[CONEXION-ABORTADA] Sesión invalidada antes de iniciar el enlace (epoch inicial: $sessionEpoch vs actual: $_gattSessionEpoch).',
        );
        _currentConnectionPhase = 'cancelado';
        _isConnecting = false;
        _setState(TripperConnectionState.idle);
        return false;
      }

      // 2. Solicitud de enlace GATT
      _currentConnectionPhase = 'solicitando_enlace';
      _setState(TripperConnectionState.connecting);
      _log(
        'Fase 2/6: Solicitando enlace GATT con ${device.id} (autoConnect: false, Timeout 30s) [Intento #$attemptId, Epoch: $sessionEpoch]...',
      );

      final bleDevice = BluetoothDevice.fromId(device.id);
      _activeBleDevice = bleDevice;

      try {
        final bStream = testBondStateStream ??
            (!kIsWeb && Platform.isAndroid ? bleDevice.bondState : null);
        if (bStream != null) {
          bondSubscription = bStream.listen((bState) {
            _log(
              '[+${stopwatch.elapsedMilliseconds}ms] [BLE-TELEMETRY: SECURITY_EVENT] Evento de bonding/seguridad: ${bState.name}',
            );
          });
        }
      } catch (e) {
        _log('[+${stopwatch.elapsedMilliseconds}ms] [BLE-TELEMETRY: SECURITY_EVENT] No fue posible suscribir al stream de bonding: $e');
      }

      Future<void> safeDisconnect(String context) async {
        try {
          await _deviceStateSubscription?.cancel();
          _deviceStateSubscription = null;
          await bondSubscription?.cancel();
          bondSubscription = null;
          if (testDeviceDisconnector != null) {
            await testDeviceDisconnector!(bleDevice);
          } else {
            await bleDevice.disconnect();
          }
          _log('[+${stopwatch.elapsedMilliseconds}ms] [BLE-CLEANUP] Handle GATT nativo liberado formalmente tras $context.');
        } catch (e) {
          _log('[+${stopwatch.elapsedMilliseconds}ms] [BLE-CLEANUP] Handle GATT nativo liberado formalmente tras $context (excepción contenida: $e).');
        } finally {
          _activeBleDevice = null;
        }
      }

      await _deviceStateSubscription?.cancel();
      final connStateStream =
          testConnectionStateStream ??
          (testDeviceConnector != null
              ? const Stream<BluetoothConnectionState>.empty()
              : bleDevice.connectionState);

      bool hasConnectedAtLeastOnce = false;

      _deviceStateSubscription = connStateStream.listen((state) {
        final currentEpoch = _gattSessionEpoch;
        final isEpochValid = (sessionEpoch == currentEpoch);
        DisconnectReason? reason;
        try {
          reason = testDisconnectReasonOverride != null
              ? testDisconnectReasonOverride!(bleDevice)
              : bleDevice.disconnectReason;
        } catch (_) {}
        final reasonCode = reason?.code;
        final reasonDesc = reason?.description;

        _log(
          '[+${stopwatch.elapsedMilliseconds}ms] [REstelar:BLE] [GATT_CONNECTION_STATE] Intento: #$attemptId | '
          'Estado máquina: ${_currentState.name} | '
          'Estado nativo: ${state.name} | '
          'Epoch callback: $sessionEpoch | Epoch actual: $currentEpoch | '
          'Razón nativa: ${reasonCode != null ? "$reasonCode ($reasonDesc)" : "ninguna"} | '
          '${isEpochValid ? "ACEPTADO" : "DESCARTADO (epoch obsoleto)"}',
        );

        if (!isEpochValid) {
          _log(
            '[REstelar:BLE] [SESSION-GUARD] Callback nativo ${state.name} descartado por pertenecer a sesión obsoleta (epoch $sessionEpoch vs actual $currentEpoch).',
          );
          return;
        }

        if (state == BluetoothConnectionState.connected) {
          hasConnectedAtLeastOnce = true;
          _log(
            '[REstelar:BLE] [SESSION-EVENT] Enlace físico establecido para intento #$attemptId (epoch $sessionEpoch).',
          );
        } else if (state == BluetoothConnectionState.disconnected) {
          _log(
            '[+${stopwatch.elapsedMilliseconds}ms] [BLE-TELEMETRY: DISCONNECTED] Desconexión nativa recibida | '
            'Código: ${reasonCode ?? "no informado"} (${reasonDesc ?? "ninguna"}) | '
            'Fase en curso: $_currentConnectionPhase | Epoch: $sessionEpoch',
          );

          // Si estamos en proceso de conexión y NUNCA se ha confirmado un estado connected previo:
          if (!hasConnectedAtLeastOnce &&
              (_currentState == TripperConnectionState.connecting ||
               _currentConnectionPhase == 'solicitando_enlace' ||
               _currentConnectionPhase == 'esperando_confirmacion_gatt')) {
            _log(
              '[REstelar:BLE] [SESSION-EVENT] Estado inicial/transitorio "disconnected" recibido durante fase de enlace (#$attemptId). '
              'Ignorando evento preliminar para no invalidar prematuramente la sesión antes de completar connect().',
            );
            return;
          }

          // Si ya hubo una conexión activa previa o el estado indica que el enlace estaba establecido:
          if (hasConnectedAtLeastOnce ||
              _currentState.isReadyForNavigation ||
              _currentState == TripperConnectionState.gattConnected ||
              _currentState == TripperConnectionState.servicesDiscovered ||
              _currentState == TripperConnectionState.characteristicIdentified ||
              _currentState == TripperConnectionState.authPending ||
              _currentState == TripperConnectionState.disconnecting) {
            final wasLocal = _isLocalDisconnectRequested;
            _handleDeviceDisconnection(
              wasLocal: wasLocal,
              reason: reason,
              contextPhase: _currentConnectionPhase,
              hadActiveNavigation: (_isNavScreenActive || _activeNavPacket != null),
            );
          }
        }
      });

      // 3. Conexión física con timeout de 30 segundos
      // IMPORTANTE: mtu: null es OBLIGATORIO para el Tripper Pod.
      // Por defecto FlutterBluePlus solicita MTU 512 en Android. El microcontrolador NXP
      // del Tripper Pod opera en MTU estándar de 23 bytes (20 bytes de carga útil) y
      // desconecta la sesión si el cliente intenta negociar MTU expandido (código 147 / requestMtu error).
      _currentConnectionPhase = 'esperando_confirmacion_gatt';
      _log(
        'Fase 3/6: Solicitando enlace GATT con MTU estándar fijo (sin negociación 512)...',
      );

      if (testDeviceConnector != null) {
        await testDeviceConnector!(bleDevice);
      } else {
        await bleDevice.connect(
          license: License.nonprofit,
          autoConnect: false,
          mtu: null,
          timeout: const Duration(seconds: 30),
        );
      }

      // Telemetría 4: Estado de bonding del dispositivo en el SO
      BluetoothBondState currentBond = BluetoothBondState.none;
      try {
        if (testBondStateOverride != null) {
          currentBond = testBondStateOverride!(bleDevice);
        } else if (!kIsWeb && Platform.isAndroid) {
          final prev = bleDevice.prevBondState;
          if (prev != null) {
            currentBond = prev;
          }
        }
      } catch (_) {}
      _log(
        '[+${stopwatch.elapsedMilliseconds}ms] [BLE-TELEMETRY: BOND_STATE] Estado de emparejamiento SO: ${currentBond.name}',
      );

      if (_isCancelRequested) {
        _log('[CONEXION-ABORTADA] Conexión cancelada expresamente por el usuario tras enlace.');
        await safeDisconnect('cancelación de usuario tras enlace');
        _currentConnectionPhase = 'cancelado';
        _isConnecting = false;
        _setState(TripperConnectionState.idle);
        return false;
      }

      if (sessionEpoch != _gattSessionEpoch) {
        _log(
          '[CONEXION-ABORTADA] Sesión invalidada tras enlace por cambio de epoch (epoch inicial: $sessionEpoch vs actual: $_gattSessionEpoch). '
          'Origen: desconexión terminal confirmada o sustitución de sesión.',
        );
        await safeDisconnect('cambio de epoch tras enlace');
        _currentConnectionPhase = 'cancelado';
        _isConnecting = false;
        _setState(TripperConnectionState.idle);
        return false;
      }

      // Verificación inmediata de conectividad nativa
      final isDevConnected = testIsConnectedOverride != null
          ? testIsConnectedOverride!(bleDevice)
          : bleDevice.isConnected;

      if (!isDevConnected ||
          _currentState == TripperConnectionState.disconnected) {
        _log(
          '[+${stopwatch.elapsedMilliseconds}ms] [BLE-CONNECT-EARLY-FAIL] bleDevice.connect() finalizó pero el socket nativo no está conectado.',
        );
        await safeDisconnect('fallo temprano');
        _activeBleDevice = null;
        _isConnecting = false;
        _setState(TripperConnectionState.disconnected);

        if (!probeOnly && retryAttempt < 1 && !_isCancelRequested) {
          _log(
            '[+${stopwatch.elapsedMilliseconds}ms] [BLE-RETRY] Reconexión limpia inmediata tras desconexión rápida (intento 2 de 2)...',
          );
          await Future.delayed(const Duration(milliseconds: 600));
          if (!_isCancelRequested) {
            return await _connectInternal(
              device,
              probeOnly: false,
              retryAttempt: retryAttempt + 1,
            );
          }
        }
        return false;
      }

      _connectedSince = DateTime.now();
      _setState(TripperConnectionState.gattConnected);
      _log('[+${stopwatch.elapsedMilliseconds}ms] [BLE-TELEMETRY: GATT_CONNECTED] Enlace GATT físico establecido con ${device.id} (duración: ${stopwatch.elapsedMilliseconds} ms)');
      _log('[+${stopwatch.elapsedMilliseconds}ms] ¡Enlace GATT establecido físicamente!');

      // Pausa preventiva reducida a 50 ms (Prueba BLE B: estabilización mínima rápida para anticipar watchdog)
      _log(
        '[+${stopwatch.elapsedMilliseconds}ms] [BLE-TELEMETRY: STABILIZATION_WAIT_START] Iniciando espera de estabilización de socket GATT (50 ms)...',
      );
      await Future.delayed(const Duration(milliseconds: 50));
      _log(
        '[+${stopwatch.elapsedMilliseconds}ms] [BLE-TELEMETRY: STABILIZATION_WAIT_END] Espera de estabilización de socket GATT finalizada.',
      );

      // Verificación ESTRICTA post-pausa: evitar llamar a discoverServices si ya se desconectó
      final isStillConnected = testIsConnectedOverride != null
          ? testIsConnectedOverride!(bleDevice)
          : bleDevice.isConnected;

      if (_isCancelRequested ||
          sessionEpoch != _gattSessionEpoch ||
          _currentState == TripperConnectionState.disconnected ||
          _activeBleDevice == null ||
          !isStillConnected) {
        DisconnectReason? reason;
        try {
          reason = testDisconnectReasonOverride != null
              ? testDisconnectReasonOverride!(bleDevice)
              : bleDevice.disconnectReason;
        } catch (_) {}
        _log(
          '[+${stopwatch.elapsedMilliseconds}ms] [BLE-CONNECT-EARLY-DISCONNECT] El enlace GATT se desconectó durante la estabilización inicial (antes de descubrir servicios). '
          'Razón nativa: ${reason != null ? "${reason.code} - ${reason.description}" : "no informada"}. Abortando descubrimiento para evitar excepción.',
        );

        // OBLIGATORIO: Liberar explícitamente el handle GATT nativo en Android (Fluoride / btif_gattc)
        // antes de cualquier retraso o reintento. Sin esta llamada, el stack nativo de Android retiene
        // el registro del cliente GATT y el segundo intento culmina en GATT_CONNECTION_TIMEOUT (código 147).
        await safeDisconnect('desconexión temprana');

        _activeBleDevice = null;
        _isConnecting = false;
        if (_currentState != TripperConnectionState.disconnected) {
          _setState(TripperConnectionState.disconnected);
        }

        if (!probeOnly && retryAttempt < 1 && !_isCancelRequested) {
          _log(
            '[+${stopwatch.elapsedMilliseconds}ms] [BLE-RETRY] Intentando reconexión limpia en 600ms (intento ${retryAttempt + 2} de 2)...',
          );
          await Future.delayed(const Duration(milliseconds: 600));
          if (!_isCancelRequested) {
            return await _connectInternal(
              device,
              probeOnly: false,
              retryAttempt: retryAttempt + 1,
            );
          }
        }
        return false;
      }

      // 4. Descubrimiento de servicios y características GATT
      // IMPORTANTE: subscribeToServicesChanged: false evita la excepción PlatformException(setNotifyValue)
      _currentConnectionPhase = 'descubriendo_servicios';
      _log(
        '[+${stopwatch.elapsedMilliseconds}ms] Fase 4/6: Enlace GATT confirmado y estable. Descubriendo servicios y características...',
      );
      _log(
        '[+${stopwatch.elapsedMilliseconds}ms] [BLE-TELEMETRY: DISCOVERY_START] Iniciando discoverServices() en ${device.id}...',
      );

      List<BluetoothService> services;
      try {
        services = await _discoverAndRecordServices(bleDevice, device);
        _log(
          '[+${stopwatch.elapsedMilliseconds}ms] [BLE-TELEMETRY: DISCOVERY_END] discoverServices() finalizado (${services.length} servicios).',
        );
      } catch (discErr) {
        _log('[+${stopwatch.elapsedMilliseconds}ms] [GATT-DISCOVERY-ERROR] Excepción durante discoverServices: $discErr');
        await safeDisconnect('error en discoverServices');
        _activeBleDevice = null;
        _isConnecting = false;
        _setState(TripperConnectionState.error);
        return false;
      }

      final isConnAfterDiscovery = testIsConnectedOverride != null
          ? testIsConnectedOverride!(bleDevice)
          : bleDevice.isConnected;
      if (sessionEpoch != _gattSessionEpoch ||
          _isCancelRequested ||
          !isConnAfterDiscovery ||
          _currentState == TripperConnectionState.disconnected) {
        _log('[+${stopwatch.elapsedMilliseconds}ms] [GATT-DISCOVERY-ABORT] Dispositivo desconectado tras descubrir servicios.');
        await safeDisconnect('abort en descubrimiento');
        _activeBleDevice = null;
        _isConnecting = false;
        _setState(TripperConnectionState.disconnected);
        return false;
      }

      _setState(TripperConnectionState.servicesDiscovered);
      _log(
        '[+${stopwatch.elapsedMilliseconds}ms] [BLE-TELEMETRY: SERVICES_DISCOVERED] Servicios descubiertos (${services.length}): ${services.map((s) => s.uuid.toString()).join(", ")}',
      );

      // Telemetría: Estado de bonding tras descubrimiento de servicios
      BluetoothBondState postDiscBond = BluetoothBondState.none;
      try {
        if (testBondStateOverride != null) {
          postDiscBond = testBondStateOverride!(bleDevice);
        } else if (!kIsWeb && Platform.isAndroid) {
          final prev = bleDevice.prevBondState;
          if (prev != null) {
            postDiscBond = prev;
          }
        }
      } catch (_) {}
      _log(
        '[+${stopwatch.elapsedMilliseconds}ms] [BLE-TELEMETRY: BOND_STATE_POST_DISCOVERY] Estado de emparejamiento SO (post-discovery): ${postDiscBond.name}',
      );

      // 5. Identificación de la característica de comunicación NXP Wireless UART
      _currentConnectionPhase = 'identificando_caracteristica';
      _log(
        'Fase 5/6: Localizando característica NXP Wireless UART (UUID 01FF0101)...',
      );

      BluetoothCharacteristic? targetChar;
      for (final s in services) {
        final sUuid = s.uuid.toString().toLowerCase();
        if (sUuid.contains('01ff0100') || sUuid.contains('fee7')) {
          for (final c in s.characteristics) {
            final cUuid = c.uuid.toString().toLowerCase();
            if (cUuid.contains('01ff0101') ||
                cUuid.contains('fec7') ||
                c.properties.write ||
                c.properties.writeWithoutResponse) {
              targetChar = c;
              break;
            }
          }
        }
      }

      // Fallback si el UUID no tuvo coincidencia exacta
      if (targetChar == null) {
        for (final s in services) {
          for (final c in s.characteristics) {
            if (c.properties.write || c.properties.writeWithoutResponse) {
              targetChar = c;
              _log(
                'Aviso técnico: UUID exacto NXP no encontrado en publicidad. Empleando característica con soporte de escritura: ${c.uuid}',
              );
              break;
            }
          }
          if (targetChar != null) break;
        }
      }

      if (targetChar == null) {
        throw Exception(
          'No se localizó ninguna característica GATT con permiso de escritura en el periférico.',
        );
      }

      _writeCharacteristic = targetChar;
      _setState(TripperConnectionState.characteristicIdentified);
      _log(
        '[+${stopwatch.elapsedMilliseconds}ms] [BLE-TELEMETRY: CHAR_IDENTIFIED] Característica de comunicación identificada: ${targetChar.uuid} (Write: ${targetChar.properties.write}, WriteNoResp: ${targetChar.properties.writeWithoutResponse})',
      );

      // Configurar notificaciones si la característica lo soporta (sin abortar si falla)
      if (targetChar.properties.notify) {
        try {
          await targetChar.setNotifyValue(true);
          _log('[+${stopwatch.elapsedMilliseconds}ms] Suscripción a notificaciones configurada con éxito en ${targetChar.uuid}');
        } catch (notifyErr) {
          _log('[+${stopwatch.elapsedMilliseconds}ms] Aviso: setNotifyValue no requerido o no soportado ($notifyErr). Operando en modo escritura directa.');
        }
      }

      if (probeOnly) {
        _connectedDevice = device;
        _currentConnectionPhase = 'sonda_completada';
        stopwatch.stop();

        _log('=============================================');
        _log('¡SONDA GATT AISLADA EXITOSA (SIN TRÁFICO NI HANDSHAKE)!');
        _log('Dispositivo: "${device.name}" (${device.id})');
        _log('Servicios descubiertos: ${services.length}');
        _log('Característica identificada: ${targetChar.uuid}');
        _log(
          'Duración hasta enlace, descubrimiento e identificación: ${stopwatch.elapsedMilliseconds} ms (${(stopwatch.elapsedMilliseconds / 1000).toStringAsFixed(1)} s)',
        );
        _log(
          'Manteniendo conexión abierta sin emitir tramas para monitorizar si el Tripper desconecta por inactividad o requisito de vinculación...',
        );
        _log('=============================================');

        _probeRetentionSeconds = 0;
        _probeRetentionTimer?.cancel();
        _probeRetentionTimer = Timer.periodic(const Duration(seconds: 1), (
          timer,
        ) {
          _probeRetentionSeconds++;
          if (_probeRetentionSeconds % 5 == 0 || _probeRetentionSeconds <= 5) {
            _log(
              '[SONDA-GATT] Enlace retenido de forma estable sin tráfico: ${_probeRetentionSeconds}s (coexistencia activa con audio BT clásico)',
            );
          }
        });

        _isConnecting = false;
        return true;
      }

      // 6. Autenticación y Handshake inmediato (Prueba BLE B: sin espera de 200 ms para anticipar el watchdog)
      _currentConnectionPhase = 'autenticacion';
      _setState(TripperConnectionState.authPending);

      Future<bool> abortAuthAndMaybeRetryCode19({
        required String abortLog,
        required String disconnectReasonLabel,
        required bool setCancelledPhaseOnNonCode19,
      }) async {
        DisconnectReason? reason;
        try {
          reason = testDisconnectReasonOverride != null
              ? testDisconnectReasonOverride!(bleDevice)
              : bleDevice.disconnectReason;
        } catch (_) {}
        final effectiveCode = reason?.code ?? _lastDisconnectCode;
        final isCode19 = effectiveCode == 19;

        _log(abortLog);
        await safeDisconnect(disconnectReasonLabel);
        _writeCharacteristic = null;
        _connectedDevice = null;
        _activeBleDevice = null;
        _currentConnectionPhase =
            (!isCode19 && setCancelledPhaseOnNonCode19)
                ? 'cancelado'
                : 'desconectado';
        _isConnecting = false;
        if (_currentState != TripperConnectionState.disconnected &&
            _currentState != TripperConnectionState.idle) {
          _setState(TripperConnectionState.disconnected);
        }

        if (isCode19 && !probeOnly && !_isCancelRequested) {
          if (retryAttempt < 1) {
            final delayMs = code19AuthRetryDelay.inMilliseconds;
            _log(
              '[BLE-RETRY-CODE19] Cierre en frío Código 19 (REMOTE_USER_TERMINATED_CONNECTION) '
              'en fase autenticacion antes de completar CMD_SET_TIME. '
              'Esperando ${delayMs}ms de enfriamiento tras liberar handle GATT para reintento único automático (intento 2 de 2)...',
            );
            await Future.delayed(code19AuthRetryDelay);
            if (_isCancelRequested) {
              _log(
                '[BLE-RETRY-CODE19] Reintento cancelado por el usuario durante enfriamiento.',
              );
              return false;
            }
            final retryOk = await _connectInternal(
              device,
              probeOnly: false,
              retryAttempt: retryAttempt + 1,
            );
            _log(
              '[BLE-RETRY-CODE19] Resultado del reintento único automático: '
              '${retryOk ? "EXITOSO" : "FALLIDO"}',
            );
            return retryOk;
          }

          // Segundo intento también falló con Código 19: evitar bucle infinito y notificar acción clara al usuario.
          _lastErrorStage = code19AuthErrorStage;
          _lastErrorDetail = code19CycleSwitchGuidance;
          _errorController.add(code19CycleSwitchGuidance);
          _log(
            '[BLE-RETRY-CODE19] El reintento único volvió a fallar con Código 19 (REMOTE_USER_TERMINATED_CONNECTION). '
            'Deteniendo reintentos (máximo 1). Acción recomendada: $code19CycleSwitchGuidance',
          );
        }

        return false;
      }

      final isConnBeforeHandshake = testIsConnectedOverride != null
          ? testIsConnectedOverride!(bleDevice)
          : bleDevice.isConnected;

      if (_isCancelRequested ||
          sessionEpoch != _gattSessionEpoch ||
          !isConnBeforeHandshake ||
          _currentState == TripperConnectionState.disconnected ||
          _writeCharacteristic == null) {
        return await abortAuthAndMaybeRetryCode19(
          abortLog:
              '[+${stopwatch.elapsedMilliseconds}ms] Conexión cancelada, desconectada o característica no disponible antes del handshake.',
          disconnectReasonLabel: 'fallo previo al handshake',
          setCancelledPhaseOnNonCode19: true,
        );
      }

      bool isSessionStillValid() {
        final isDevConn = testIsConnectedOverride != null
            ? testIsConnectedOverride!(bleDevice)
            : bleDevice.isConnected;
        return !_isCancelRequested &&
            sessionEpoch == _gattSessionEpoch &&
            isDevConn &&
            _currentState != TripperConnectionState.disconnected &&
            _writeCharacteristic != null &&
            _activeBleDevice != null;
      }

      // Transmitir HANDSHAKE_RESUME (0x21 00 ... 40 45) inmediatamente tras identificación
      _log(
        '[+${stopwatch.elapsedMilliseconds}ms] [BLE-TELEMETRY: FIRST_PACKET_TX] Transmitiendo primer paquete (HANDSHAKE_RESUME 20 bytes)...',
      );
      final handshakeOk = await _enqueuePacket(
        TripperProtocol.packetHandshakeResume,
        description: 'HANDSHAKE_RESUME',
      );

      if (!handshakeOk || !isSessionStillValid()) {
        return await abortAuthAndMaybeRetryCode19(
          abortLog:
              '[+${stopwatch.elapsedMilliseconds}ms] [BLE-CONNECT-POST-HANDSHAKE-ABORT] Sesión no válida tras HANDSHAKE_RESUME '
              '(handshakeOk=$handshakeOk, epoch=$sessionEpoch vs $_gattSessionEpoch, state=${_currentState.name}, '
              'hasWriteChar=${_writeCharacteristic != null}, hasBleDev=${_activeBleDevice != null}). '
              'Abortando sin promover a authenticated/connected.',
          disconnectReasonLabel: 'sesión no válida tras handshake',
          setCancelledPhaseOnNonCode19: false,
        );
      }

      _setState(TripperConnectionState.authenticated);
      _log('[+${stopwatch.elapsedMilliseconds}ms] ¡Sesión autenticada mediante protocolo Tripper Pod!');

      // Esperar 150 ms antes de enviar la sincronización de hora
      await Future.delayed(const Duration(milliseconds: 150));

      if (!isSessionStillValid()) {
        return await abortAuthAndMaybeRetryCode19(
          abortLog:
              '[+${stopwatch.elapsedMilliseconds}ms] [BLE-CONNECT-POST-HANDSHAKE-ABORT] Sesión perdida antes de CMD_SET_TIME '
              '(epoch=$sessionEpoch vs $_gattSessionEpoch, state=${_currentState.name}, '
              'hasWriteChar=${_writeCharacteristic != null}, hasBleDev=${_activeBleDevice != null}). '
              'Abortando sin iniciar keepalive ni pasar a connected.',
          disconnectReasonLabel: 'desconexión post-handshake antes de CMD_SET_TIME',
          setCancelledPhaseOnNonCode19: false,
        );
      }

      final timePacket = TripperProtocol.buildSetTimeNowPacket();
      await _enqueuePacket(
        timePacket,
        description: 'CMD_SET_TIME (sincronización de reloj)',
      );

      if (!isSessionStillValid()) {
        return await abortAuthAndMaybeRetryCode19(
          abortLog:
              '[+${stopwatch.elapsedMilliseconds}ms] [BLE-CONNECT-POST-HANDSHAKE-ABORT] Sesión perdida durante CMD_SET_TIME '
              '(epoch=$sessionEpoch vs $_gattSessionEpoch, state=${_currentState.name}, '
              'hasWriteChar=${_writeCharacteristic != null}, hasBleDev=${_activeBleDevice != null}). '
              'Abortando sin iniciar keepalive ni pasar a connected.',
          disconnectReasonLabel: 'desconexión durante CMD_SET_TIME',
          setCancelledPhaseOnNonCode19: false,
        );
      }

      _connectedDevice = device;
      _currentConnectionPhase = 'conectado';
      _setState(TripperConnectionState.connected);

      // Iniciar el temporizador de watchdog Keepalive (PING_FW cada 2s o refresh si hay pantalla)
      _startKeepAliveTimer();
      stopwatch.stop();

      _log('=============================================');
      _log('¡CONEXIÓN Y SESIÓN TRIPPER POD EXITOSA!');
      _log('Dispositivo: "${device.name}" (${device.id})');
      _log('Servicios descubiertos: ${services.length}');
      _log('Característica de escritura activa: ${targetChar.uuid}');
      _log(
        'Duración total: ${stopwatch.elapsedMilliseconds} ms (${(stopwatch.elapsedMilliseconds / 1000).toStringAsFixed(1)} s)',
      );
      _log('Watchdog de keepalive activo: PING_FW cada 2000 ms.');
      _log('=============================================');

      _isConnecting = false;
      return true;
    } catch (e) {
      stopwatch.stop();
      final elapsedMs = stopwatch.elapsedMilliseconds;
      final elapsedSec = (elapsedMs / 1000).toStringAsFixed(1);
      final failedPhase = _currentConnectionPhase ?? 'desconocida';

      _lastErrorStage = failedPhase;
      _lastErrorDetail = e.toString();
      _probeRetentionTimer?.cancel();
      _probeRetentionTimer = null;
      _keepAliveTimer?.cancel();
      _keepAliveTimer = null;
      _writeCharacteristic = null;
      _connectedDevice = null;
      _discoveredGattServices.clear();
      _gattServicesController.add(const []);

      // Liberación preventiva y segura del socket nativo para evitar handles huérfanos en btif_gattc
      try {
        await bondSubscription?.cancel();
        bondSubscription = null;
      } catch (_) {}
      try {
        await _activeBleDevice?.disconnect();
      } catch (_) {}
      _activeBleDevice = null;

      _log('=============================================');
      _log('[ERROR-CONEXION] Fallo en etapa "$failedPhase"');
      _log('Dispositivo objetivo: "${device.name}" (${device.id})');
      _log('Duración hasta el fallo: $elapsedMs ms ($elapsedSec s)');
      _log('Excepción: $e');

      if (e is FlutterBluePlusException) {
        _log(
          'Detalles nativos: Código: ${e.code} | Descripción: ${e.description}',
        );
      }

      final errStr = e.toString();
      final isTimeout147 =
          errStr.contains('147') ||
          errStr.toLowerCase().contains('timeout') ||
          errStr.toLowerCase().contains('connection_timeout');

      if (isTimeout147) {
        _log('---------------------------------------------');
        _log(
          'DIAGNÓSTICO TÉCNICO: TIMEOUT GATT / CÓDIGO 147 (GATT_CONNECTION_TIMEOUT)',
        );
        _log(
          'HECHO OBSERVADO: El temporizador de conexión de Android expiró sin capturar paquetes publicitarios conectables del periférico objetivo.',
        );
        if (device.rssi == 0) {
          _log(
            'HECHO OBSERVADO: Sin lectura RSSI (reconexión directa por MAC, dispositivo posiblemente apagado o fuera de rango).',
          );
          _log(
            'HIPÓTESIS 1 (Reconexión directa por MAC sin lectura RSSI): Al conectar directo por MAC no hay medición previa de señal RF; es habitual si el Tripper está apagado o fuera de alcance.',
          );
        } else {
          _log(
            'HECHO OBSERVADO: Nivel RSSI registrado: ${device.rssi} dBm (atenuación severa frente a -37 dBm de pruebas en proximidad directa).',
          );
          _log(
            'HIPÓTESIS 1 (Atenuación RF o distancia física): A -85 dBm la relación señal/ruido se degrada drásticamente, incrementando la pérdida de paquetes (PER) cerca del umbral de sensibilidad (-90 dBm).',
          );
        }
        _log(
          'HIPÓTESIS 2 (Publicidad intermitente / Apagado): El periférico no estaba emitiendo paquetes conectables (ADV_IND) o se apagó durante la solicitud.',
        );
        _log(
          'HIPÓTESIS 3 (Estado del stack Bluetooth de Android): El controlador BLE local pudo retener una operación previa no resuelta.',
        );
        _log('---------------------------------------------');
      }

      // Reintento controlado para timeout de conexión (147) si no fue cancelado por el usuario
      if (!probeOnly && retryAttempt < 1 && !_isCancelRequested && isTimeout147) {
        _log(
          '[BLE-RETRY] Reintentando conexión tras timeout nativo 147 (intento 2 de 2, pausa de estabilización 1000ms)...',
        );
        _isConnecting = false;
        await Future.delayed(const Duration(milliseconds: 1000));
        if (!_isCancelRequested) {
          return await _connectInternal(
            device,
            probeOnly: false,
            retryAttempt: retryAttempt + 1,
          );
        }
      }

      _gattSessionEpoch++;
      _isNativeWriteInFlight = false;
      _isGattBusyOrCompromised = false;

      // Si venimos de una sesión previamente conectada (ej. apagado de moto / código 8)
      // o de una reconexión directa por MAC en frío (RSSI == 0) y el reintento culmina
      // en timeout 147, degradar a estado neutro disconnected sin banner de error rojo.
      if (isTimeout147 && (_hadConnectedSession || device.rssi == 0)) {
        _lastErrorStage = null;
        _lastErrorDetail = null;
        _lastScanError = null;
        _currentConnectionPhase = 'fuera_de_alcance';
        _log(
          '[BLE-STATE] Moto apagada o Tripper fuera de alcance tras timeout 147 (hadConnected=$_hadConnectedSession, rssi=${device.rssi}) -> pasando a estado neutro disconnected.',
        );
        _setState(TripperConnectionState.disconnected);
      } else {
        _currentConnectionPhase = 'error';
        _setState(TripperConnectionState.error);
      }
      _log('=============================================');
      _isConnecting = false;
      return false;
    }
  }

  void _startKeepAliveTimer() {
    _keepAliveTimer?.cancel();
    _log(
      '[REstelar:BLE] [KEEPALIVE_TIMER_STARTED] Temporizador de supervisión activo (tick cada 1000 ms, umbral refresh 2200 ms).',
    );
    _keepAliveTimer = Timer.periodic(const Duration(milliseconds: 1000), (
      _,
    ) async {
      _log(
        '[REstelar:BLE] [KEEPALIVE_TIMER_TICK] Tick de supervisión ejecutado.',
      );
      if (_currentState.isReadyForNavigation &&
          _writeCharacteristic != null &&
          _activeBleDevice != null) {
        final now = DateTime.now();
        final lastSent = _lastPacketSentTime;
        final msSinceLastTx = lastSent != null
            ? now.difference(lastSent).inMilliseconds
            : 999999;

        // Umbral de 2200 ms: garantiza que se envíe un paquete cada 2.2 - 3.2s,
        // otorgando margen amplio frente al watchdog de 5.0s del Tripper Pod.
        if (msSinceLastTx >= 2200) {
          if (_activeNavPacket != null) {
            _log(
              '[REstelar:BLE] [KEEPALIVE_TX_START] Motivo: Refresco pantalla navegación activa (delta=${msSinceLastTx}ms >= 2200ms)',
            );
            await _enqueuePacket(
              _activeNavPacket!,
              description:
                  'REFRESH_PANTALLA (${_activeNavDescription ?? "maniobra activa"})',
            );
          } else if (_isNavScreenActive) {
            final fallbackPacket = TripperProtocol.buildSafeTransitionPacket();
            _activeNavPacket = fallbackPacket;
            _activeNavDescription = 'REFRESH_SEGURIDAD_TRANSICION (0x1C)';
            _log(
              '[REstelar:BLE] [KEEPALIVE_TX_START] Motivo: Refresco transición 0x1C (delta=${msSinceLastTx}ms >= 2200ms)',
            );
            await _enqueuePacket(
              fallbackPacket,
              description: 'REFRESH_PANTALLA (seguridad transición 0x1C)',
            );
          } else {
            _log(
              '[REstelar:BLE] [KEEPALIVE_TX_START] Motivo: PING_FW reposo (delta=${msSinceLastTx}ms >= 2200ms)',
            );
            await _enqueuePacket(
              TripperProtocol.packetPingFw,
              description: 'PING_FW (watchdog keepalive reposo)',
            );
          }
        } else {
          _log(
            '[REstelar:BLE] [KEEPALIVE_SKIPPED] Transmisión omitida: delta=${msSinceLastTx}ms < 2200ms | Estado GATT: ${_currentState.name}',
          );
        }
      } else {
        _log(
          '[REstelar:BLE] [KEEPALIVE_SKIPPED] Keepalive omitido por sesión incompleta/inactiva '
          '(state=${_currentState.name}, isReady=${_currentState.isReadyForNavigation}, '
          'hasWriteChar=${_writeCharacteristic != null}, hasBleDev=${_activeBleDevice != null}, '
          'epoch=$_gattSessionEpoch).',
        );
        if (_writeCharacteristic == null || _activeBleDevice == null) {
          _keepAliveTimer?.cancel();
          _keepAliveTimer = null;
        }
      }
    });
  }

  bool _isNativeDeviceConnected() {
    final dev = _activeBleDevice;
    if (dev == null) return false;
    try {
      return testIsConnectedOverride != null
          ? testIsConnectedOverride!(dev)
          : dev.isConnected;
    } catch (_) {
      return false;
    }
  }

  Future<bool> _enqueuePacket(
    List<int> bytes, {
    required String description,
    String? correlationId,
    String? testTxId,
  }) {
    // Registrar si en la sesión ya se emitió tráfico de aplicación distinto al handshake inicial (0x21)
    if (bytes.isNotEmpty && bytes[0] != 0x21) {
      _hasSentAppTrafficInSession = true;
    }
    // Si entra una instrucción de navegación o refresco, purgar de la cola refrescos o paquetes
    // obsoletos pendientes para evitar retraso acumulativo y contrapresión.
    final isNavOrRefresh =
        bytes.length == 20 &&
        ((bytes[0] == 0x10 && bytes[1] == 0x11) ||
            (bytes[0] == 0x03 && bytes[1] == 0x00));

    if (isNavOrRefresh) {
      _packetQueue.removeWhere((queued) {
        if (queued.description.startsWith('REFRESH_PANTALLA') ||
            queued.description.startsWith('PING_FW')) {
          queued.completer.complete(false);
          return true;
        }
        return false;
      });
    }

    final completer = Completer<bool>();
    _packetQueue.add(
      _QueuedPacket(
        bytes: bytes,
        description: description,
        completer: completer,
        correlationId: correlationId,
        testTxId: testTxId,
      ),
    );
    _log(
      '[REstelar:BLE] [BLE_QUEUE_STATE] Tamaño cola: ${_packetQueue.length} | Encolado: $description',
    );
    if (testTxId != null) {
      _log(
        '[REstelar:BLE] [TEST_TX_ENQUEUED] txId=$testTxId | queueSize=${_packetQueue.length} | description=$description | bytes=${TripperProtocol.toHexString(bytes)}',
      );
    }
    _pumpQueue();
    return completer.future;
  }

  void _clearQueue({required String reason}) {
    int cancelledCount = 0;
    for (final item in _packetQueue) {
      if (item.testTxId != null) {
        _log(
          '[REstelar:BLE] [TEST_TX_WRITE_FAILED] txId=${item.testTxId} | reason=queue_purged($reason) | bytes=${TripperProtocol.toHexString(item.bytes)}',
        );
      }
      if (!item.completer.isCompleted) {
        item.completer.complete(false);
        cancelledCount++;
      }
    }
    _packetQueue.clear();
    _isProcessingQueue = false;
    if (cancelledCount > 0) {
      _log(
        '[REstelar:BLE] [BLE_QUEUE_PURGE] Cola vaciada ($reason): $cancelledCount paquetes cancelados.',
      );
    }
  }

  Future<void> _pumpQueue() async {
    if (_isProcessingQueue) return;
    _isProcessingQueue = true;

    try {
      while (_packetQueue.isNotEmpty) {
        final currentEpoch = _gattSessionEpoch;

        if (_isGattBusyOrCompromised) {
          if (!_isNativeWriteInFlight) {
            _isGattBusyOrCompromised = false;
            _log(
              '[REstelar:BLE] [GATT-RECOVERY] No hay operaciones nativas en vuelo. Canal GATT descomprometido.',
            );
          } else {
            _clearQueue(
              reason:
                  'Canal GATT comprometido o bloqueado por timeout nativo previo',
            );
            break;
          }
        }

        final item = _packetQueue.removeAt(0);
        final eventId = item.correlationId ??
            'ble_nav@${DateTime.now().millisecondsSinceEpoch}';
        final char = _writeCharacteristic;
        if (char == null ||
            _currentState == TripperConnectionState.disconnected ||
            _activeBleDevice == null ||
            _gattSessionEpoch != currentEpoch) {
          final msg =
              'Fallo de transmisión: Característica GATT inactiva, dispositivo desconectado o cambio de sesión (epoch $currentEpoch vs $_gattSessionEpoch).';
          _lastTransmissionResult = msg;
          _log('[REstelar:BLE] [TX-ERROR] ${item.description} | $msg');
          if (item.testTxId != null) {
            _log(
              '[REstelar:BLE] [TEST_TX_WRITE_FAILED] txId=${item.testTxId} | reason=$msg | bytes=${TripperProtocol.toHexString(item.bytes)}',
            );
          }
          NavigationDiagnosticLogger.logCorrelatedEvent(
            step: CorrelatedBridgeTraceStep.navPacketRejected,
            eventId: eventId,
            source: 'TripperBleService',
            availableContent: TripperProtocol.toHexString(item.bytes),
            result: 'gatt_not_available',
            rejectionReason: msg,
          );
          item.completer.complete(false);
          continue;
        }

        final hex = TripperProtocol.toHexString(item.bytes);
        final isNav =
            item.bytes.length == 20 &&
            item.bytes[0] == 0x10 &&
            item.bytes[1] == 0x11;
        final isKeepAlive =
            item.bytes.length == 20 &&
            item.bytes[0] == 0x03 &&
            item.bytes[1] == 0x00;

        if (isNav) {
          NavigationDiagnosticLogger.logCorrelatedEvent(
            step: CorrelatedBridgeTraceStep.navPacketDequeued,
            eventId: eventId,
            source: 'TripperBleService',
            availableContent: hex,
            result: 'dequeued_for_tx',
          );
          _log(
            '[REstelar:BLE] [NAV_PACKET_TX_START] ${item.description} | Trama: $hex',
          );
        } else {
          _log('[REstelar:BLE] [TX-START] ${item.description} | Trama: $hex');
        }

        final sw = Stopwatch()..start();

        try {
          _lastPacketSentHex = hex;
          final withoutResponse = char.properties.writeWithoutResponse;
          _isNativeWriteInFlight = true;
          if (isNav) {
            NavigationDiagnosticLogger.logCorrelatedEvent(
              step: CorrelatedBridgeTraceStep.navWriteInvoked,
              eventId: eventId,
              source: 'TripperBleService',
              availableContent: hex,
              result: 'char_write_invoked',
            );
          }
          _log(
            '[+${sw.elapsedMilliseconds}ms] [BLE-TELEMETRY: WRITE_CHAR_INVOKED] Transmitiendo trama a característica ${char.uuid} | withoutResponse: $withoutResponse | Bytes: $hex',
          );
          if (item.testTxId != null) {
            _log(
              '[REstelar:BLE] [TEST_TX_WRITE_INVOKED] txId=${item.testTxId} | charUuid=${char.uuid} | withoutResponse=$withoutResponse | bytes=$hex',
            );
          }
          final writeFuture = testCharacteristicWriter != null
              ? testCharacteristicWriter!(item.bytes, withoutResponse: withoutResponse)
              : char.write(
                  item.bytes,
                  withoutResponse: withoutResponse,
                );
          writeFuture
              .then((_) {
                if (_gattSessionEpoch == currentEpoch) {
                  _isNativeWriteInFlight = false;
                  if (_isGattBusyOrCompromised) {
                    _isGattBusyOrCompromised = false;
                    _log(
                      '[REstelar:BLE] [GATT-RECOVERY] Escritura nativa completada tras timeout previo. Canal GATT recuperado.',
                    );
                    _pumpQueue();
                  }
                } else {
                  _log(
                    '[REstelar:BLE] [SESSION-GUARD] Callback nativo tardío de sesión previa (epoch $currentEpoch vs actual $_gattSessionEpoch) ignorado.',
                  );
                }
              })
              .catchError((_) {
                if (_gattSessionEpoch == currentEpoch) {
                  _isNativeWriteInFlight = false;
                  if (_isGattBusyOrCompromised) {
                    _isGattBusyOrCompromised = false;
                    _log(
                      '[REstelar:BLE] [GATT-RECOVERY] Escritura nativa liberada tras timeout previo con error. Canal GATT descomprometido.',
                    );
                  }
                }
              });

          // Timeout de 3000 ms: otorga margen frente al scheduling de audio ACL en Android sin bloquear el pipeline
          await writeFuture.timeout(const Duration(milliseconds: 3000));
          sw.stop();
          _log(
            '[+${sw.elapsedMilliseconds}ms] [BLE-TELEMETRY: WRITE_CHAR_SUCCESS] Trama transmitida exitosamente a ${char.uuid} (duración: ${sw.elapsedMilliseconds} ms)',
          );
          if (item.testTxId != null) {
            _log(
              '[REstelar:BLE] [TEST_TX_WRITE_SUCCESS] txId=${item.testTxId} | charUuid=${char.uuid} | durationMs=${sw.elapsedMilliseconds} | bytes=$hex',
            );
          }
          if (_gattSessionEpoch == currentEpoch) {
            _isNativeWriteInFlight = false;
          }
          _lastPacketSentTime = DateTime.now();

          if (isNav) {
            _lastNavPacketSentTime = _lastPacketSentTime;
            _lastNavPacketSentHex = hex;
            NavigationDiagnosticLogger.logCorrelatedEvent(
              step: CorrelatedBridgeTraceStep.navWriteSuccess,
              eventId: eventId,
              source: 'TripperBleService',
              availableContent: hex,
              result: 'write_success',
            );
            PersistentDiagnosticLogStore.instance.recordBleEvent(
              'NAV_WRITE_SUCCESS | ${item.description} | hex=$hex | ${sw.elapsedMilliseconds}ms',
            );
            _log(
              '[REstelar:BLE] [NAV_PACKET_TX_COMPLETE] ${item.description} | Resultado: OK | Duración: ${sw.elapsedMilliseconds} ms | Trama: $hex',
            );
          } else if (isKeepAlive) {
            _lastKeepAliveSentTime = _lastPacketSentTime;
            _log(
              '[REstelar:BLE] [KEEPALIVE_TX_COMPLETE] ${item.description} | Resultado: OK | Duración: ${sw.elapsedMilliseconds} ms | Trama: $hex',
            );
          } else {
            _log(
              '[REstelar:BLE] [TX-COMPLETE] ${item.description} | Resultado: OK | Duración: ${sw.elapsedMilliseconds} ms | Trama: $hex',
            );
          }
          _lastTransmissionResult = 'OK (${item.description})';
          item.completer.complete(true);
        } on TimeoutException {
          sw.stop();
          final errMsg =
              'Timeout (3000 ms) en escritura GATT para ${item.description} (operación nativa en vuelo: $_isNativeWriteInFlight)';
          _lastTransmissionResult = errMsg;
          _log('[REstelar:BLE] [KEEPALIVE_TX_ERROR] [TX-TIMEOUT] $errMsg');
          if (item.testTxId != null) {
            _log(
              '[REstelar:BLE] [TEST_TX_WRITE_FAILED] txId=${item.testTxId} | reason=$errMsg | bytes=$hex',
            );
          }
          if (isNav) {
            NavigationDiagnosticLogger.logCorrelatedEvent(
              step: CorrelatedBridgeTraceStep.navPacketRejected,
              eventId: eventId,
              source: 'TripperBleService',
              availableContent: hex,
              result: 'write_timeout',
              rejectionReason: errMsg,
            );
            PersistentDiagnosticLogStore.instance.recordBleEvent(
              'NAV_WRITE_TIMEOUT | ${item.description} | hex=$hex | $errMsg',
            );
          }
          item.completer.complete(false);

          if (_gattSessionEpoch == currentEpoch && _isNativeWriteInFlight) {
            _isGattBusyOrCompromised = true;
            _log(
              '[REstelar:BLE] [GATT-RECOVERY] Se detectó escritura nativa en vuelo tras timeout en epoch $currentEpoch. '
              'Canal GATT marcado como comprometido para evitar colisión de concurrencia nativa.',
            );
            _clearQueue(
              reason: 'Escritura nativa en vuelo bloqueada en stack Android',
            );
            break;
          }
          // Pausa de seguridad para evitar colisión en el driver Bluetooth nativo
          await Future.delayed(const Duration(milliseconds: 150));
        } catch (e) {
          sw.stop();
          if (_gattSessionEpoch == currentEpoch) {
            _isNativeWriteInFlight = false;
          }
          final errMsg = 'Error al escribir en característica GATT: $e';
          _lastTransmissionResult = errMsg;
          _log(
            '[REstelar:BLE] [KEEPALIVE_TX_ERROR] [TX-ERROR] ${item.description} | Resultado: FALLO ($e) | Duración: ${sw.elapsedMilliseconds} ms',
          );
          if (item.testTxId != null) {
            _log(
              '[REstelar:BLE] [TEST_TX_WRITE_FAILED] txId=${item.testTxId} | reason=$errMsg | bytes=$hex',
            );
          }
          if (isNav) {
            NavigationDiagnosticLogger.logCorrelatedEvent(
              step: CorrelatedBridgeTraceStep.navPacketRejected,
              eventId: eventId,
              source: 'TripperBleService',
              availableContent: hex,
              result: 'write_exception',
              rejectionReason: e.toString(),
            );
            PersistentDiagnosticLogStore.instance.recordBleEvent(
              'NAV_WRITE_ERROR | ${item.description} | hex=$hex | $e',
            );
          }
          item.completer.complete(false);
        }
      }
    } finally {
      _isProcessingQueue = false;
    }
  }

  @override
  Future<bool> sendRawPacket(
    List<int> bytes, {
    String? correlationId,
    bool isTestTx = false,
  }) async {
    final bool isManualOrTestTx =
        isTestTx || (correlationId == null && _nextCorrelationId == null);
    final eventId = correlationId ??
        _nextCorrelationId ??
        'ble_nav@${DateTime.now().millisecondsSinceEpoch}';
    _nextCorrelationId = null;

    final txId = isManualOrTestTx
        ? 'test_tx@${DateTime.now().millisecondsSinceEpoch}'
        : null;
    final hex = TripperProtocol.toHexString(bytes);

    if (isManualOrTestTx) {
      _log(
        '[REstelar:BLE] [TEST_TX_REQUESTED] txId=$txId | origin=sendRawPacket | length=${bytes.length}',
      );
    }

    final hasWriteChar = _writeCharacteristic != null;
    final hasActiveDev = _activeBleDevice != null;
    final nativeConnected = _isNativeDeviceConnected();
    final isReady = _currentState.isReadyForNavigation;
    final charUuid = _writeCharacteristic?.uuid.toString() ?? 'null';

    if (isManualOrTestTx) {
      _log(
        '[REstelar:BLE] [TEST_TX_VALIDATION] txId=$txId | '
        'internalState=${_currentState.name} | '
        'isReadyForNavigation=$isReady | '
        'hasActiveBleDevice=$hasActiveDev | '
        'nativeGattConnected=$nativeConnected | '
        'hasWriteCharacteristic=$hasWriteChar | '
        'writeCharUuid=$charUuid | '
        'gattSessionEpoch=$_gattSessionEpoch | '
        'isGattBusyOrCompromised=$_isGattBusyOrCompromised | '
        'serviceInstanceId=${identityHashCode(this)}',
      );
    }

    if (!hasWriteChar || !hasActiveDev || !nativeConnected) {
      final reasons = <String>[];
      if (!hasWriteChar) reasons.add('write_characteristic_null');
      if (!hasActiveDev) reasons.add('active_ble_device_null');
      if (hasActiveDev && !nativeConnected) {
        reasons.add('native_gatt_disconnected');
      }
      final exactReason = reasons.join(',');
      if (isManualOrTestTx) {
        _log(
          '[REstelar:BLE] [TEST_TX_REJECTED] txId=$txId | reason=$exactReason',
        );
      }
      _log(
        'No se puede enviar trama: periférico no enlazado. '
        '(reason=$exactReason, state=${_currentState.name}, hasChar=$hasWriteChar, hasDev=$hasActiveDev, nativeConn=$nativeConnected, epoch=$_gattSessionEpoch)',
      );
      NavigationDiagnosticLogger.logCorrelatedEvent(
        step: CorrelatedBridgeTraceStep.navPacketRejected,
        eventId: eventId,
        source: 'TripperBleService',
        availableContent: hex,
        result: !hasWriteChar ? 'write_char_null' : exactReason,
        rejectionReason:
            'Característica de escritura GATT no disponible (periférico no enlazado: $exactReason)',
      );
      return false;
    }

    if (isManualOrTestTx) {
      _log(
        '[REstelar:BLE] [TEST_TX_PACKET_BUILT] txId=$txId | length=${bytes.length} | bytes=$hex',
      );
    }

    // Si la trama es de navegación (0x10 0x11), la marcamos como paquete activo para el bucle de refresco (watchdog 2s)
    bool shouldExitTestState = false;
    if (bytes.length == 20 && bytes[0] == 0x10 && bytes[1] == 0x11) {
      // Capa aditiva de alertas Tripper (bypass inmediato si el toggle está apagado)
      try {
        final shouldTransmit = _arbiter.onOutgoingNavigationPacket(
          bytes,
          description: 'TRAMA_CRUDA_PANTALLA (0x10 0x11)',
          isManualTest: isManualOrTestTx,
        );
        if (!shouldTransmit) {
          return true;
        }
      } catch (_) {}

      final incomingHex = hex;
      final now = DateTime.now();
      _activeNavPacket = Uint8List.fromList(bytes);
      _activeNavDescription = 'TRAMA_CRUDA_PANTALLA (0x10 0x11)';
      _isNavScreenActive = true;
      if (_isTestManeuverActive) {
        _isTestManeuverActive = false;
        shouldExitTestState = true;
      }

      NavigationDiagnosticLogger.logCorrelatedEvent(
        step: CorrelatedBridgeTraceStep.navPacketEnqueued,
        eventId: eventId,
        source: 'TripperBleService',
        availableContent: incomingHex,
        result: 'enqueued_to_ble_queue',
      );

      // Deduplicación de ráfaga: si dos controladores (ej. Bridge y Diagnóstico) o notificaciones
      // redundantes solicitan escribir exactamente la misma trama 0x10 0x11 con menos de 400 ms de
      // diferencia, evitar escritura GATT duplicada (no aplica a pruebas manuales explícitas).
      if (!isManualOrTestTx &&
          _lastNavPacketSentHex == incomingHex &&
          _lastNavPacketSentTime != null &&
          now.difference(_lastNavPacketSentTime!).inMilliseconds < 400) {
        if (shouldExitTestState &&
            _currentState == TripperConnectionState.testMessageSent) {
          _setState(TripperConnectionState.connected);
        }
        return true;
      }
    } else if (bytes.length == 20 && bytes[0] == 0x50) {
      // Si es sincronización de hora (0x50), regresa a modo reloj
      _activeNavPacket = null;
      _isNavScreenActive = false;
      _isTestManeuverActive = false;
    }

    final ok = await _enqueuePacket(
      bytes,
      description: 'TRAMA_CRUDA_MANUAL',
      correlationId: eventId,
      testTxId: txId,
    );
    if (shouldExitTestState &&
        _currentState == TripperConnectionState.testMessageSent) {
      _setState(TripperConnectionState.connected);
    }
    return ok;
  }

  @override
  Future<bool> sendTestMessage() async {
    final txId = 'test_tx@${DateTime.now().millisecondsSinceEpoch}';
    final action = _isTestManeuverActive
        ? 'stop_test_maneuver'
        : 'start_test_maneuver_500m_straight';
    _log(
      '[REstelar:BLE] [TEST_TX_REQUESTED] txId=$txId | origin=sendTestMessage | action=$action',
    );

    final hasWriteChar = _writeCharacteristic != null;
    final hasActiveDev = _activeBleDevice != null;
    final nativeConnected = _isNativeDeviceConnected();
    final isReady = _currentState.isReadyForNavigation;
    final charUuid = _writeCharacteristic?.uuid.toString() ?? 'null';
    final isDisconnectedState =
        _currentState == TripperConnectionState.disconnected ||
        _currentState == TripperConnectionState.disconnecting;
    final gattAndCharActive =
        hasWriteChar && hasActiveDev && nativeConnected && !isDisconnectedState;

    _log(
      '[REstelar:BLE] [TEST_TX_VALIDATION] txId=$txId | '
      'internalState=${_currentState.name} | '
      'isReadyForNavigation=$isReady | '
      'gattAndCharActive=$gattAndCharActive | '
      'hasActiveBleDevice=$hasActiveDev | '
      'nativeGattConnected=$nativeConnected | '
      'hasWriteCharacteristic=$hasWriteChar | '
      'writeCharUuid=$charUuid | '
      'gattSessionEpoch=$_gattSessionEpoch | '
      'isGattBusyOrCompromised=$_isGattBusyOrCompromised | '
      'serviceInstanceId=${identityHashCode(this)}',
    );

    final reasons = <String>[];
    if (!hasWriteChar) reasons.add('write_characteristic_null');
    if (!hasActiveDev) reasons.add('active_ble_device_null');
    if (hasActiveDev && !nativeConnected) {
      reasons.add('native_gatt_disconnected');
    }
    if (isDisconnectedState) {
      reasons.add('state_disconnected(${_currentState.name})');
    }
    // No bloquear una prueba manual por bandera de autenticación si el enlace GATT
    // y _writeCharacteristic están activos. Solo reportar state_not_ready cuando el
    // enlace GATT/característica ya fallaron.
    if (reasons.isNotEmpty && !isReady) {
      reasons.add('state_not_ready(${_currentState.name})');
    }

    if (reasons.isNotEmpty) {
      final exactReason = reasons.join(',');
      _log(
        '[REstelar:BLE] [TEST_TX_REJECTED] txId=$txId | reason=$exactReason',
      );
      _log(
        'No se puede enviar indicación de prueba: periférico no enlazado o no autenticado.',
      );
      return false;
    }

    if (!isReady) {
      _log(
        '[REstelar:BLE] [TEST_TX_VALIDATION] txId=$txId | '
        'note=manual_test_allowed_with_active_gatt_and_char (state=${_currentState.name}, isReadyForNavigation=false)',
      );
    }

    if (_isTestManeuverActive) {
      _log('Finalizando modo prueba de pantalla. Volviendo a modo reloj...');
      return stopNavigation();
    }

    _log(
      'Iniciando maniobra de prueba en pantalla: Recto 500m (con refresco watchdog cada 2s)...',
    );
    final testNav = TripperProtocol.buildNavPacket(
      maneuver: TripperProtocol.maneuverStraight,
      distanceMeters: 500,
      nextManeuver: TripperProtocol.nextManeuverNone,
    );
    final hex = TripperProtocol.toHexString(testNav);
    _log(
      '[REstelar:BLE] [TEST_TX_PACKET_BUILT] txId=$txId | length=${testNav.length} | bytes=$hex',
    );

    _activeNavPacket = testNav;
    _activeNavDescription = 'PRUEBA_MANIOBRA_RECTO_500M';
    _isTestManeuverActive = true;
    _isNavScreenActive = true;

    final ok = await _enqueuePacket(
      testNav,
      description: 'PRUEBA_MANIOBRA_RECTO_500M',
      testTxId: txId,
    );
    if (ok) {
      _setState(TripperConnectionState.testMessageSent);
    } else {
      _isTestManeuverActive = false;
      _isNavScreenActive = false;
      _activeNavPacket = null;
    }
    return ok;
  }

  @override
  Future<bool> stopNavigation() async {
    _log(
      '[NAV-STOP-REQ] Solicitud de detención de navegación manual recibida.',
    );

    final lastNavHex = _lastNavPacketSentHex;
    final lastNavTime = _lastNavPacketSentTime;

    // 1. Desactivar banderas de refresco de pantalla
    _activeNavPacket = null;
    _activeNavDescription = null;
    _isNavScreenActive = false;
    _isTestManeuverActive = false;
    try {
      _arbiter.onNavigationStopped();
    } catch (_) {}

    // 2. Purgar de la cola cualquier trama de navegación (0x10 0x11) pendiente
    int purgedCount = 0;
    _packetQueue.removeWhere((item) {
      final isNav =
          item.bytes.length == 20 &&
          item.bytes[0] == 0x10 &&
          item.bytes[1] == 0x11;
      if (isNav) {
        purgedCount++;
        item.completer.complete(false);
        return true;
      }
      return false;
    });

    _log(
      '[NAV-STOP-PURGE] Refresco continuo de pantalla cancelado. '
      'Tramas de navegación purgadas de cola: $purgedCount. '
      'Última trama de navegación emitida: ${lastNavHex ?? "ninguna"} '
      '(${lastNavTime != null ? "${DateTime.now().difference(lastNavTime).inMilliseconds} ms atrás" : "N/A"}).',
    );

    if (_writeCharacteristic == null || !_currentState.isReadyForNavigation) {
      _log(
        '[NAV-STOP] Sesión BLE no activa o no lista. No se emite keepalive.',
      );
      return false;
    }

    // 3. Regresar al estado autenticado (enlace BLE activo en reposo)
    _setState(TripperConnectionState.authenticated);

    // 4. Salida formal y segura de la pantalla de navegación:
    // El firmware del Tripper Pod cuenta con un watchdog de pantalla de ~5s si está en modo 0x10 0x11.
    // Para retornar ordenadamente a la visualización del reloj nativo sin que el hardware aborte la conexión,
    // se emite un paquete formal de sincronización de hora (CMD_SET_TIME 0x50), seguido del keepalive de reposo PING_FW.
    _log(
      '[NAV-STOP-EXIT] Emitiendo CMD_SET_TIME para ordenar al Pod regresar al modo reloj nativo...',
    );
    final timePacket = TripperProtocol.buildSetTimeNowPacket();
    await _enqueuePacket(
      timePacket,
      description: 'CMD_SET_TIME (transición a reloj nativo post-navegación)',
    );

    _log(
      '[NAV-STOP-KEEPALIVE] Emitiendo PING_FW inmediato para mantener la conexión BLE en modo reposo...',
    );
    final pingOk = await _enqueuePacket(
      TripperProtocol.packetPingFw,
      description: 'PING_FW (mantenimiento enlace reposo post-navegación)',
    );

    _log(
      '[NAV-STOP-COMPLETE] Navegación detenida. Enlace BLE mantenido en reposo con reloj sincronizado y watchdog PING_FW cada 2s. '
      '(Resultado PING_FW inicial: ${pingOk ? "OK" : "FALLO"}).',
    );
    return true;
  }

  @override
  void clearActiveNavPacket({String? reason}) {
    if (_activeNavPacket != null) {
      _log(
        '[CLEAR_NAV] Limpiando trama activa de navegación (0x10 0x11): ${reason ?? "maniobra no transmitible / obsoleta"}.',
      );
      _activeNavPacket = null;
      _activeNavDescription = null;
      _isNavScreenActive = false;
      _isTestManeuverActive = false;
    }
    try {
      _arbiter.onNavigationStopped();
    } catch (_) {}
  }

  /// Envía una trama directa de 20 bytes emitida por [TripperDisplayArbiter]
  /// (alerta temporal o restauración instantánea de `lastNavPacket`) sin reingresar al árbitro.
  Future<bool> sendOverlayPacketDirect(
    List<int> bytes, {
    required String description,
  }) async {
    if (_writeCharacteristic == null ||
        _activeBleDevice == null ||
        !_isNativeDeviceConnected() ||
        !_currentState.isReadyForNavigation) {
      return false;
    }
    if (bytes.length == 20 && bytes[0] == 0x10 && bytes[1] == 0x11) {
      _activeNavPacket = Uint8List.fromList(bytes);
      _activeNavDescription = description;
      _isNavScreenActive = true;
      _isTestManeuverActive = false;
    }
    return _enqueuePacket(bytes, description: description);
  }

  void logAppLifecycleState(String lifecycleState) {
    _log(
      '[REstelar:LIFECYCLE] [APP_LIFECYCLE_STATE] Estado: $lifecycleState | GATT: ${_currentState.name} | Cola: ${_packetQueue.length}',
    );
  }

  @override
  Future<bool> sendPin(String pin) async {
    if (_writeCharacteristic == null) {
      _log('No se puede enviar PIN: periférico no enlazado.');
      return false;
    }
    final pinPacket = TripperProtocol.buildPinPacket(pin);
    return _enqueuePacket(pinPacket, description: 'PIN_AUTENTICACION');
  }

  @override
  Future<bool> sendManeuver(TripperManeuverPayload maneuver) async {
    if (!maneuver.isSupported) {
      _log(
        '[MANIOBRA-RECHAZADA] Maniobra desconocida o sin distancia válida (${maneuver.maneuverType.name}); no se envía trama al Tripper.',
      );
      clearActiveNavPacket(reason: 'Maniobra desconocida o no compatible');
      return false;
    }
    if (_writeCharacteristic == null || !_currentState.isReadyForNavigation) {
      _log('No se puede emitir maniobra: sesión Tripper Pod no autenticada.');
      return false;
    }

    _log(maneuver.toDiagnosticString());
    final bytes = maneuver.toProtocolPacket();
    // Capa aditiva de alertas Tripper (bypass inmediato si el toggle está apagado)
    try {
      final shouldTransmit = _arbiter.onOutgoingNavigationPacket(
        bytes,
        explicitDistanceMeters: maneuver.distanceMeters.round(),
        description: maneuver.toDiagnosticString(),
      );
      if (!shouldTransmit) {
        return true;
      }
    } catch (_) {}
    _activeNavPacket = Uint8List.fromList(bytes);
    _activeNavDescription = maneuver.toDiagnosticString();
    _isNavScreenActive = true;
    _isTestManeuverActive = false;
    return _enqueuePacket(bytes, description: maneuver.toDiagnosticString());
  }

  Future<List<BluetoothService>> _discoverAndRecordServices(
    BluetoothDevice bleDevice,
    TripperDevice device,
  ) async {
    if (testServicesDiscoverer != null) {
      final services = await testServicesDiscoverer!(bleDevice, device);
      _discoveredGattServices.clear();
      for (final service in services) {
        final charList = <TripperGattCharacteristic>[];
        for (final char in service.characteristics) {
          charList.add(
            TripperGattCharacteristic(
              uuid: char.uuid.toString(),
              canRead: char.properties.read,
              canWrite: char.properties.write,
              canWriteWithoutResponse: char.properties.writeWithoutResponse,
              canNotify: char.properties.notify,
              canIndicate: char.properties.indicate,
            ),
          );
        }
        _discoveredGattServices.add(
          TripperGattService(
            uuid: service.uuid.toString(),
            characteristics: charList,
          ),
        );
      }
      _lastDiscoveredGattServices.clear();
      _lastDiscoveredGattServices.addAll(_discoveredGattServices);
      _gattServicesController.add(List.unmodifiable(_discoveredGattServices));
      return services;
    }

    final isDevConnected = testIsConnectedOverride != null
        ? testIsConnectedOverride!(bleDevice)
        : bleDevice.isConnected;
    if (!isDevConnected) {
      throw FlutterBluePlusException(
        ErrorPlatform.fbp,
        "discoverServices",
        FbpErrorCode.deviceIsDisconnected.index,
        "device is not connected",
      );
    }

    final stopwatch = Stopwatch()..start();
    final services = await bleDevice.discoverServices(
      subscribeToServicesChanged: false,
      timeout: 15,
    );
    stopwatch.stop();
    _log(
      'Servicios GATT descubiertos: ${services.length} (duración: ${stopwatch.elapsedMilliseconds} ms)',
    );

    _discoveredGattServices.clear();
    for (final service in services) {
      _log('-> Servicio UUID: ${service.uuid}');
      final charList = <TripperGattCharacteristic>[];
      for (final char in service.characteristics) {
        _log(
          '   -> Característica UUID: ${char.uuid} [Lectura: ${char.properties.read}, Escritura: ${char.properties.write}, WriteNoResp: ${char.properties.writeWithoutResponse}, Notificación: ${char.properties.notify}, Indicación: ${char.properties.indicate}]',
        );
        charList.add(
          TripperGattCharacteristic(
            uuid: char.uuid.toString(),
            canRead: char.properties.read,
            canWrite: char.properties.write,
            canWriteWithoutResponse: char.properties.writeWithoutResponse,
            canNotify: char.properties.notify,
            canIndicate: char.properties.indicate,
          ),
        );
      }
      _discoveredGattServices.add(
        TripperGattService(
          uuid: service.uuid.toString(),
          characteristics: charList,
        ),
      );
    }
    _lastDiscoveredGattServices.clear();
    _lastDiscoveredGattServices.addAll(_discoveredGattServices);
    _gattServicesController.add(List.unmodifiable(_discoveredGattServices));
    return services;
  }

  @override
  Future<void> disconnect() async {
    _isLocalDisconnectRequested = true;
    _log(
      '[BLE-DISCONNECT-LOCAL-REQ] Solicitud local de desconexión BLE iniciada por el usuario o la aplicación.',
    );
    try {
      _setState(TripperConnectionState.disconnecting);
      _log('Desconectando dispositivo de forma segura...');
      _probeRetentionTimer?.cancel();
      _probeRetentionTimer = null;
      _keepAliveTimer?.cancel();
      _keepAliveTimer = null;
      _activeNavPacket = null;
      _isNavScreenActive = false;
      _isTestManeuverActive = false;
      _gattSessionEpoch++;
      _isNativeWriteInFlight = false;
      _isGattBusyOrCompromised = false;
      _clearQueue(reason: 'Desconexión manual solicitada');
      _writeCharacteristic = null;
      await _activeBleDevice?.disconnect();
      await _deviceStateSubscription?.cancel();
      _deviceStateSubscription = null;
      _activeBleDevice = null;
      _connectedDevice = null;
      _connectedSince = null;
      _discoveredGattServices.clear();
      _gattServicesController.add(const []);
      _currentConnectionPhase = null;
      _setState(TripperConnectionState.idle);
      _log('Desconexión completada.');
    } catch (e) {
      _log('Aviso al desconectar: $e');
      _probeRetentionTimer?.cancel();
      _probeRetentionTimer = null;
      _keepAliveTimer?.cancel();
      _keepAliveTimer = null;
      _activeNavPacket = null;
      _isNavScreenActive = false;
      _isTestManeuverActive = false;
      _gattSessionEpoch++;
      _isNativeWriteInFlight = false;
      _isGattBusyOrCompromised = false;
      _clearQueue(reason: 'Desconexión manual con error');
      _writeCharacteristic = null;
      _connectedSince = null;
      _discoveredGattServices.clear();
      _gattServicesController.add(const []);
      _currentConnectionPhase = null;
      _setState(TripperConnectionState.idle);
    }
  }

  @override
  void clearDiagnosticLogs() {
    _diagnosticLogs.clear();
    _log('Búfer de diagnóstico reiniciado.');
  }

  @override
  String exportFullDiagnosticReport() {
    final buffer = StringBuffer();
    final now = DateTime.now().toIso8601String();
    buffer.writeln('=== INFORME DE DIAGNÓSTICO BLE — RESTELAR ===');
    buffer.writeln('Fecha/Hora: $now');
    buffer.writeln('Plataforma: ${kIsWeb ? "Web" : Platform.operatingSystem}');
    buffer.writeln(
      'Estado de conexión: ${_currentState.name} (${_currentState.displayName})',
    );
    buffer.writeln('Fase de conexión: ${_currentConnectionPhase ?? "ninguna"}');
    buffer.writeln(
      'Tiempo conectado desde: ${_connectedSince?.toIso8601String() ?? "No conectado"}',
    );
    buffer.writeln('Contador de desconexiones: $_disconnectCount');
    buffer.writeln('Última etapa de error: ${_lastErrorStage ?? "ninguna"}');
    buffer.writeln('Último detalle de error: ${_lastErrorDetail ?? "ninguno"}');
    buffer.writeln('Última trama enviada: ${_lastPacketSentHex ?? "ninguna"}');
    buffer.writeln(
      'Última trama navegación: ${_lastNavPacketSentHex ?? "ninguna"} (${_lastNavPacketSentTime?.toIso8601String() ?? "N/A"})',
    );
    buffer.writeln(
      'Último keepalive (PING_FW): ${_lastKeepAliveSentTime?.toIso8601String() ?? "N/A"}',
    );
    buffer.writeln(
      'Desconexión local solicitada: $_isLocalDisconnectRequested',
    );
    buffer.writeln(
      'Resultado última transmisión: ${_lastTransmissionResult ?? "ninguno"}',
    );
    buffer.writeln(
      'Dispositivo conectado: ${_connectedDevice != null ? "${_connectedDevice!.name} (${_connectedDevice!.id})" : "Ninguno"}',
    );

    buffer.writeln('Dispositivos descubiertos (${_discoveredDevices.length}):');
    for (final d in _discoveredDevices) {
      buffer.writeln(
        ' - "${d.name}" | ID: ${d.id} | RSSI: ${d.rssi} dBm | Candidato: ${d.isTripperCandidate} (${d.confidenceLevel})',
      );
    }
    final services = _discoveredGattServices.isNotEmpty
        ? _discoveredGattServices
        : _lastDiscoveredGattServices;
    buffer.writeln(
      'Servicios GATT descubiertos (${services.length}):',
    );
    for (final s in services) {
      buffer.writeln(' [Servicio] ${s.uuid}');
      for (final c in s.characteristics) {
        buffer.writeln(
          '   [Caract] ${c.uuid} (R:${c.canRead}, W:${c.canWrite}, N:${c.canNotify})',
        );
      }
    }
    buffer.writeln('--- REGISTRO COMPLETO DE EVENTOS (LOGS) ---');
    for (final log in _diagnosticLogs) {
      buffer.writeln(log);
    }
    buffer.writeln('=== FIN DEL INFORME ===');
    return buffer.toString();
  }

  @visibleForTesting
  bool get isNativeWriteInFlight => _isNativeWriteInFlight;

  @visibleForTesting
  bool get isGattBusyOrCompromised => _isGattBusyOrCompromised;

  @visibleForTesting
  int get gattSessionEpoch => _gattSessionEpoch;

  @visibleForTesting
  void setGattCompromisedForTesting(bool value) {
    _isGattBusyOrCompromised = value;
  }

  @visibleForTesting
  void setNativeWriteInFlightForTesting(bool inFlight) {
    _isNativeWriteInFlight = inFlight;
  }

  @visibleForTesting
  bool get isProcessingQueue => _isProcessingQueue;

  @visibleForTesting
  void setIsProcessingQueueForTesting(bool value) {
    _isProcessingQueue = value;
  }

  @visibleForTesting
  void simulateDisconnectForTesting() {
    _gattSessionEpoch++;
    _isNativeWriteInFlight = false;
    _isGattBusyOrCompromised = false;
    _clearQueue(reason: 'Simulación de desconexión en pruebas');
    _setState(TripperConnectionState.disconnected);
  }

  @visibleForTesting
  void simulateLateNativeCallbackForTesting(int callbackEpoch) {
    if (_gattSessionEpoch == callbackEpoch) {
      _isNativeWriteInFlight = false;
    } else {
      _log(
        '[REstelar:BLE] [SESSION-GUARD] Callback nativo tardío de sesión previa (epoch $callbackEpoch vs actual $_gattSessionEpoch) ignorado.',
      );
    }
  }

  @visibleForTesting
  void simulateGattConnectedForTesting({required TripperDevice device}) {
    _connectedDevice = device;
    _setState(TripperConnectionState.gattConnected);
  }

  @visibleForTesting
  void simulateServicesDiscoveredForTesting({
    required List<TripperGattService> services,
  }) {
    _discoveredGattServices.clear();
    _discoveredGattServices.addAll(services);
    _lastDiscoveredGattServices.clear();
    _lastDiscoveredGattServices.addAll(services);
    _gattServicesController.add(List.unmodifiable(_discoveredGattServices));
    _setState(TripperConnectionState.servicesDiscovered);
  }

  @visibleForTesting
  void simulateAuthenticatedForTesting() {
    _setState(TripperConnectionState.authenticated);
  }

  @visibleForTesting
  void simulateDisconnectionWithReasonForTesting({
    int? code,
    String description = 'test',
    bool hadAppTraffic = false,
    bool wasLocal = false,
  }) {
    _hasSentAppTrafficInSession = hadAppTraffic;
    _handleDeviceDisconnection(
      wasLocal: wasLocal,
      overrideCode: code,
      overrideDescription: description,
      contextPhase: 'conectado',
      hadActiveNavigation: false,
    );
  }

  @visibleForTesting
  void resetDisconnectSessionFlagsForTesting() {
    _hadConnectedSession = false;
    _hasSentAppTrafficInSession = false;
    _lastErrorStage = null;
    _lastErrorDetail = null;
    _lastScanError = null;
  }
}

/// Elemento encolado para transmisión serializada hacia la característica GATT del Tripper Pod.
class _QueuedPacket {
  final List<int> bytes;
  final String description;
  final Completer<bool> completer;
  final String? correlationId;
  final String? testTxId;

  _QueuedPacket({
    required this.bytes,
    required this.description,
    required this.completer,
    this.correlationId,
    this.testTxId,
  });
}
