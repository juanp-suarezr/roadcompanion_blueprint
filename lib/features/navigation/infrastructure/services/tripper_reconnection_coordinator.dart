import 'dart:async';
import 'package:flutter/foundation.dart';

import '../../domain/entities/paired_tripper_device.dart';
import '../../domain/entities/tripper_connection_state.dart';
import '../../domain/entities/tripper_device.dart';
import '../../domain/repositories/paired_device_repository.dart';
import '../../domain/services/tripper_ble_service.dart';
import '../repositories/shared_preferences_paired_device_repository.dart';
import 'flutter_blue_plus_tripper_service.dart';

/// Coordinador de dispositivos Tripper emparejados (`paired_devices`),
/// reconexión rápida en un toque y gancho controlado de auto-reconexión con backoff.
///
/// No modifica el protocolo GATT ni los paquetes BLE de [FlutterBluePlusTripperService];
/// únicamente observa los estados de conexión, persiste el último `RE_DISP` validado
/// y dispara conexiones directas por `deviceId` (sin escaneo masivo).
class TripperReconnectionCoordinator extends ChangeNotifier {
  /// Intervalos de backoff suave para auto-reconexión (máx. 3 intentos).
  static const List<Duration> defaultBackoffDelays = [
    Duration(seconds: 3),
    Duration(seconds: 8),
    Duration(seconds: 15),
  ];

  static TripperReconnectionCoordinator? _instance;

  static TripperReconnectionCoordinator get instance =>
      _instance ??= TripperReconnectionCoordinator(
        bleService: FlutterBluePlusTripperService(),
        repository: SharedPreferencesPairedDeviceRepository.instance,
      );

  @visibleForTesting
  static void setMockInstance(TripperReconnectionCoordinator? mock) {
    _instance = mock;
  }

  @visibleForTesting
  static void resetForTesting() {
    _instance?.dispose();
    _instance = null;
  }

  final TripperBleService _bleService;
  final PairedDeviceRepository _repository;
  final List<Duration> _backoffDelays;
  final DateTime Function() _clock;
  final Future<bool> Function() _bluetoothChecker;

  StreamSubscription<TripperConnectionState>? _stateSubscription;
  Timer? _autoReconnectTimer;

  PairedTripperDevice? _primaryDevice;
  bool _initialized = false;
  bool _isDisposed = false;
  bool _autoReconnectEnabled;
  bool _isQuickReconnecting = false;
  bool _isAutoReconnecting = false;
  bool _autoReconnectExhausted = false;
  bool _wasConnectedInSession = false;
  bool _attemptInFlight = false;
  int _autoReconnectAttempts = 0;
  String? _lastReconnectMessage;
  String? _lastAttemptedDeviceId;
  String? _lastSavedSessionDeviceId;
  DateTime? _lastSavedSessionAt;

  TripperReconnectionCoordinator({
    required TripperBleService bleService,
    required PairedDeviceRepository repository,
    bool autoReconnectEnabled = false,
    List<Duration> backoffDelays = defaultBackoffDelays,
    DateTime Function()? clock,
    Future<bool> Function()? bluetoothChecker,
  }) : _bleService = bleService,
       _repository = repository,
       _autoReconnectEnabled = autoReconnectEnabled,
       _backoffDelays = List<Duration>.unmodifiable(backoffDelays),
       _clock = clock ?? DateTime.now,
       _bluetoothChecker = bluetoothChecker ?? bleService.isBluetoothAvailable;

  TripperBleService get bleService => _bleService;
  PairedDeviceRepository get repository => _repository;
  PairedTripperDevice? get primaryDevice => _primaryDevice;
  bool get isInitialized => _initialized;
  bool get autoReconnectEnabled => _autoReconnectEnabled;
  set autoReconnectEnabled(bool value) {
    unawaited(setAutoReconnectEnabled(value));
  }
  bool get isQuickReconnecting => _isQuickReconnecting;
  bool get isAutoReconnecting => _isAutoReconnecting;
  int get autoReconnectAttempts => _autoReconnectAttempts;
  int get maxAutoReconnectAttempts => _backoffDelays.length;
  String? get lastReconnectMessage => _lastReconnectMessage;
  String? get lastAttemptedDeviceId => _lastAttemptedDeviceId;

  bool get isConnected => _bleService.currentState.isReadyForNavigation;

  bool get isConnecting =>
      _isQuickReconnecting ||
      _bleService.isConnecting ||
      _bleService.currentState == TripperConnectionState.connecting ||
      _bleService.currentState == TripperConnectionState.gattConnected ||
      _bleService.currentState == TripperConnectionState.servicesDiscovered ||
      _bleService.currentState ==
          TripperConnectionState.characteristicIdentified ||
      _bleService.currentState == TripperConnectionState.authPending;

  /// Inicializa la carga del dispositivo principal y la escucha de eventos BLE.
  /// Es idempotente y segura para llamarse al inicio de la app.
  Future<void> initialize() async {
    if (_isDisposed) return;

    if (!_initialized) {
      _initialized = true;
      _stateSubscription = _bleService.stateStream.listen(
        _onBleStateChanged,
        onError: (_) {},
      );
    }

    await refreshPrimaryDevice();

    if (_bleService.currentState.isReadyForNavigation &&
        _bleService.connectedDevice != null) {
      await _persistConnectedDevice(_bleService.connectedDevice!);
    } else if (_autoReconnectEnabled) {
      await triggerAutoReconnectIfEligible();
    }
  }

  /// Recarga el dispositivo principal desde [PairedDeviceRepository].
  Future<PairedTripperDevice?> refreshPrimaryDevice() async {
    if (_isDisposed) return null;
    try {
      _primaryDevice = await _repository.getPrimaryDevice();
      _safeNotifyListeners();
    } catch (_) {}
    return _primaryDevice;
  }

  /// Habilita o deshabilita el hook de reconexión automática (preparado para entitlements).
  Future<void> setAutoReconnectEnabled(bool enabled) async {
    if (_isDisposed) return;
    final currentPrimary = _primaryDevice;
    if (_autoReconnectEnabled == enabled &&
        (currentPrimary == null ||
            currentPrimary.autoReconnectEnabled == enabled)) {
      return;
    }

    _autoReconnectEnabled = enabled;

    if (currentPrimary != null &&
        currentPrimary.autoReconnectEnabled != enabled) {
      final updated = currentPrimary.copyWith(autoReconnectEnabled: enabled);
      _primaryDevice = updated;
      try {
        await _repository.saveDevice(updated);
      } catch (_) {}
    }

    if (!enabled) {
      cancelAutoReconnect();
    } else {
      _autoReconnectExhausted = false;
      _autoReconnectAttempts = 0;
      await triggerAutoReconnectIfEligible();
    }
    _safeNotifyListeners();
  }

  /// Persiste inmediatamente el Tripper seleccionado en `paired_devices` al primer
  /// intento de conexión (sin esperar a completar el handshake GATT) para evitar
  /// que se pierda su dirección MAC si el enlace inicial se interrumpe.
  Future<void> rememberDeviceOnAttempt(TripperDevice device) async {
    if (_isDisposed) return;
    final normalizedId = device.id.trim().toUpperCase();
    if (normalizedId.isEmpty) return;

    _lastAttemptedDeviceId = normalizedId;
    final displayName = device.name.trim().isNotEmpty
        ? device.name.trim()
        : (_primaryDevice?.deviceId.toUpperCase() == normalizedId
              ? _primaryDevice!.displayName
              : 'RE_DISP');

    final paired = PairedTripperDevice(
      deviceId: normalizedId,
      displayName: displayName,
      isPrimary: true,
      lastConnectedAt: _clock(),
      autoReconnectEnabled: _autoReconnectEnabled,
    );
    _primaryDevice = paired;
    try {
      await _repository.saveDevice(paired);
    } catch (_) {}
    _safeNotifyListeners();
  }

  /// Reconexión rápida en 1 toque hacia el [primaryDevice] guardado sin escaneo general.
  Future<bool> reconnectPrimaryDevice() async {
    if (_isDisposed) return false;
    _autoReconnectExhausted = false;
    cancelAutoReconnect();

    final device = _primaryDevice ?? await refreshPrimaryDevice();
    if (device == null) {
      _lastReconnectMessage = 'No hay ningún Tripper guardado para reconectar.';
      _safeNotifyListeners();
      return false;
    }

    if (isConnected) {
      _lastReconnectMessage = null;
      _safeNotifyListeners();
      return true;
    }

    if (_attemptInFlight || _bleService.isConnecting) {
      return false;
    }

    final btOn = await _safeIsBluetoothOn();
    if (!btOn) {
      _lastReconnectMessage =
          'Enciende el Bluetooth para reconectar con ${device.displayName}.';
      _safeNotifyListeners();
      return false;
    }

    _isQuickReconnecting = true;
    _attemptInFlight = true;
    _lastAttemptedDeviceId = device.deviceId.trim().toUpperCase();
    _lastReconnectMessage = 'Conectando directamente a ${device.displayName}...';
    _safeNotifyListeners();

    try {
      final ok = await _bleService.connectByDeviceId(
        device.deviceId,
        displayName: device.displayName,
      );
      if (_isDisposed) return false;

      if (ok) {
        _lastReconnectMessage = null;
      } else if (_bleService.lastErrorStage ==
              FlutterBluePlusTripperService.code19AuthErrorStage &&
          _bleService.lastErrorDetail != null &&
          _bleService.lastErrorDetail!.trim().isNotEmpty) {
        _lastReconnectMessage = _bleService.lastErrorDetail;
      } else {
        _lastReconnectMessage =
            'No se pudo conectar a ${device.displayName}. Verifica que la moto esté encendida y cerca.';
      }
      return ok;
    } catch (_) {
      if (_isDisposed) return false;
      _lastReconnectMessage =
          'No se pudo conectar a ${device.displayName}. Intenta nuevamente cerca de la moto.';
      return false;
    } finally {
      _isQuickReconnecting = false;
      _attemptInFlight = false;
      _safeNotifyListeners();
    }
  }

  /// Evalúa condiciones de elegibilidad e inicia el ciclo de auto-reconexión con backoff.
  Future<bool> triggerAutoReconnectIfEligible() async {
    if (_isDisposed) return false;
    if (!_autoReconnectEnabled) return false;
    if (_bleService.isLocalDisconnectRequested) {
      cancelAutoReconnect();
      return false;
    }
    if (isConnected || _bleService.isConnecting || _attemptInFlight) {
      return false;
    }
    if (_autoReconnectTimer != null && _autoReconnectTimer!.isActive) {
      return true;
    }
    if (_autoReconnectExhausted ||
        _backoffDelays.isEmpty ||
        _autoReconnectAttempts >= _backoffDelays.length) {
      return false;
    }

    final device = _primaryDevice ?? await refreshPrimaryDevice();
    if (device == null) return false;

    final btOn = await _safeIsBluetoothOn();
    if (!btOn) return false;

    _scheduleNextAutoReconnectAttempt();
    return true;
  }

  /// Cancela cualquier intento pendiente de auto-reconexión y reinicia contadores.
  void cancelAutoReconnect({bool clearMessage = false}) {
    _autoReconnectTimer?.cancel();
    _autoReconnectTimer = null;
    _isAutoReconnecting = false;
    _autoReconnectAttempts = 0;
    if (clearMessage) {
      _lastReconnectMessage = null;
    }
    _safeNotifyListeners();
  }

  /// Elimina el dispositivo guardado actualmente.
  Future<void> forgetPrimaryDevice() async {
    cancelAutoReconnect(clearMessage: true);
    final current = _primaryDevice;
    if (current != null) {
      await _repository.removeDevice(current.deviceId);
    }
    _primaryDevice = await _repository.getPrimaryDevice();
    _safeNotifyListeners();
  }

  void _onBleStateChanged(TripperConnectionState state) {
    if (_isDisposed) return;

    if (state.isReadyForNavigation) {
      _wasConnectedInSession = true;
      _autoReconnectExhausted = false;
      cancelAutoReconnect(clearMessage: true);
      final connected = _bleService.connectedDevice;
      if (connected != null) {
        unawaited(_persistConnectedDevice(connected));
      }
      _safeNotifyListeners();
      return;
    }

    if (state == TripperConnectionState.disconnecting) {
      if (_bleService.isLocalDisconnectRequested) {
        cancelAutoReconnect();
      }
      _safeNotifyListeners();
      return;
    }

    if (state == TripperConnectionState.disconnected ||
        state == TripperConnectionState.idle) {
      final wasConnected = _wasConnectedInSession;
      _wasConnectedInSession = false;
      if (_bleService.isLocalDisconnectRequested) {
        cancelAutoReconnect();
      } else if (state == TripperConnectionState.disconnected &&
          wasConnected &&
          _autoReconnectEnabled &&
          !_autoReconnectExhausted &&
          !_isAutoReconnecting &&
          !_attemptInFlight) {
        _autoReconnectAttempts = 0;
        unawaited(triggerAutoReconnectIfEligible());
      }
      _safeNotifyListeners();
      return;
    }

    _safeNotifyListeners();
  }

  Future<void> _persistConnectedDevice(TripperDevice connected) async {
    final normalizedId = connected.id.trim();
    if (normalizedId.isEmpty) return;

    final now = _clock();
    if (_lastSavedSessionDeviceId?.toUpperCase() ==
            normalizedId.toUpperCase() &&
        _lastSavedSessionAt != null &&
        now.difference(_lastSavedSessionAt!) < const Duration(seconds: 30)) {
      return;
    }

    final displayName = connected.name.trim().isNotEmpty
        ? connected.name.trim()
        : (_primaryDevice?.deviceId.toUpperCase() == normalizedId.toUpperCase()
              ? _primaryDevice!.displayName
              : 'RE_DISP');

    final paired = PairedTripperDevice(
      deviceId: normalizedId,
      displayName: displayName,
      isPrimary: true,
      lastConnectedAt: now,
      autoReconnectEnabled: _autoReconnectEnabled,
    );

    _lastSavedSessionDeviceId = normalizedId;
    _lastSavedSessionAt = now;
    _primaryDevice = paired;
    try {
      await _repository.saveDevice(paired);
    } catch (_) {}
    _safeNotifyListeners();
  }

  void _scheduleNextAutoReconnectAttempt() {
    if (_isDisposed) return;
    if (_autoReconnectAttempts >= _backoffDelays.length) {
      _isAutoReconnecting = false;
      _autoReconnectTimer = null;
      _lastReconnectMessage =
          'No se encontró tu Tripper tras ${_backoffDelays.length} intentos. Reconecta manualmente cuando la moto esté encendida.';
      _safeNotifyListeners();
      return;
    }

    final delay = _backoffDelays[_autoReconnectAttempts];
    _isAutoReconnecting = true;
    _autoReconnectTimer?.cancel();
    _autoReconnectTimer = Timer(delay, () {
      unawaited(_executeScheduledAutoReconnect());
    });
    _safeNotifyListeners();
  }

  Future<void> _executeScheduledAutoReconnect() async {
    _autoReconnectTimer = null;
    if (_isDisposed) return;

    // Revalidar todas las guardas justo antes de conectar
    if (!_autoReconnectEnabled ||
        _bleService.isLocalDisconnectRequested ||
        isConnected ||
        _bleService.isConnecting ||
        _attemptInFlight) {
      if (!_autoReconnectEnabled || _bleService.isLocalDisconnectRequested) {
        cancelAutoReconnect();
      }
      return;
    }

    final device = _primaryDevice;
    if (device == null) {
      cancelAutoReconnect();
      return;
    }

    final btOn = await _safeIsBluetoothOn();
    if (_isDisposed || !btOn) {
      cancelAutoReconnect();
      return;
    }

    _attemptInFlight = true;
    _autoReconnectAttempts++;
    final currentAttempt = _autoReconnectAttempts;
    _lastReconnectMessage =
        'Reintentando conexión automática ($currentAttempt/${_backoffDelays.length})...';
    _safeNotifyListeners();

    bool connected = false;
    try {
      connected = await _bleService.connectByDeviceId(
        device.deviceId,
        displayName: device.displayName,
      );
    } catch (_) {
      connected = false;
    } finally {
      _attemptInFlight = false;
    }

    if (_isDisposed) return;

    if (connected || isConnected) {
      cancelAutoReconnect(clearMessage: true);
      return;
    }

    if (!_autoReconnectEnabled || _bleService.isLocalDisconnectRequested) {
      cancelAutoReconnect();
      return;
    }

    if (_bleService.lastErrorStage ==
            FlutterBluePlusTripperService.code19AuthErrorStage &&
        _bleService.lastErrorDetail != null &&
        _bleService.lastErrorDetail!.trim().isNotEmpty) {
      _isAutoReconnecting = false;
      _autoReconnectExhausted = true;
      _lastReconnectMessage = _bleService.lastErrorDetail;
      _safeNotifyListeners();
      return;
    }

    if (_autoReconnectAttempts < _backoffDelays.length) {
      _scheduleNextAutoReconnectAttempt();
    } else {
      _isAutoReconnecting = false;
      _autoReconnectExhausted = true;
      _lastReconnectMessage =
          'Tripper fuera de alcance tras ${_backoffDelays.length} intentos. Usa "Reconectar a mi Tripper" cuando la moto esté encendida.';
      _safeNotifyListeners();
    }
  }

  Future<bool> _safeIsBluetoothOn() async {
    try {
      return await _bluetoothChecker();
    } catch (_) {
      return false;
    }
  }

  void _safeNotifyListeners() {
    if (!_isDisposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    if (_isDisposed) return;
    _isDisposed = true;
    _autoReconnectTimer?.cancel();
    _autoReconnectTimer = null;
    _stateSubscription?.cancel();
    _stateSubscription = null;
    super.dispose();
  }
}
