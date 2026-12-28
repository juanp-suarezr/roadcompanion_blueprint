import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:geolocator/geolocator.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../features/bridge/infrastructure/services/bridge_native_channel.dart';

/// Los 4 permisos/ajustes críticos para el funcionamiento completo de REstelar
/// en primer y segundo plano (GPS, Bluetooth BLE, puente Maps/Waze y batería).
enum EssentialPermissionType {
  backgroundBattery,
  bluetooth,
  notificationAccess,
  locationGps;

  String get title {
    switch (this) {
      case EssentialPermissionType.backgroundBattery:
        return 'Segundo plano y batería';
      case EssentialPermissionType.bluetooth:
        return 'Bluetooth';
      case EssentialPermissionType.notificationAccess:
        return 'Acceso a notificaciones';
      case EssentialPermissionType.locationGps:
        return 'GPS / Ubicación';
    }
  }

  String get description {
    switch (this) {
      case EssentialPermissionType.backgroundBattery:
        return 'Evita que Android/Samsung apague el GPS o el Tripper al bloquear la pantalla.';
      case EssentialPermissionType.bluetooth:
        return 'Necesario para buscar, vincular y reconectar tu Royal Enfield Tripper Pod.';
      case EssentialPermissionType.notificationAccess:
        return 'Permite leer indicaciones de Google Maps, Waze y alertas hacia el Tripper.';
      case EssentialPermissionType.locationGps:
        return 'Ubicación de alta precisión y en segundo plano para medir tus viajes.';
    }
  }
}

/// Fotografía inmutable del estado actual de los permisos esenciales aplicables
/// a la plataforma (4 en Android; 2 en iOS: Bluetooth y GPS / Ubicación).
class EssentialPermissionsSnapshot {
  static const List<EssentialPermissionType> iosRelevantTypes = [
    EssentialPermissionType.bluetooth,
    EssentialPermissionType.locationGps,
  ];

  final bool backgroundBatteryGranted;
  final bool bluetoothGranted;
  final bool notificationAccessGranted;
  final bool locationGpsGranted;
  final bool isLocationServiceEnabled;
  final bool isBluetoothAdapterOn;
  final bool isBackgroundLocationGranted;
  final List<EssentialPermissionType> relevantTypes;

  const EssentialPermissionsSnapshot({
    required this.backgroundBatteryGranted,
    required this.bluetoothGranted,
    required this.notificationAccessGranted,
    required this.locationGpsGranted,
    this.isLocationServiceEnabled = true,
    this.isBluetoothAdapterOn = true,
    this.isBackgroundLocationGranted = true,
    this.relevantTypes = EssentialPermissionType.values,
  });

  const EssentialPermissionsSnapshot.allReady({
    this.relevantTypes = EssentialPermissionType.values,
  }) : backgroundBatteryGranted = true,
       bluetoothGranted = true,
       notificationAccessGranted = true,
       locationGpsGranted = true,
       isLocationServiceEnabled = true,
       isBluetoothAdapterOn = true,
       isBackgroundLocationGranted = true;

  bool isGranted(EssentialPermissionType type) {
    switch (type) {
      case EssentialPermissionType.backgroundBattery:
        return backgroundBatteryGranted;
      case EssentialPermissionType.bluetooth:
        return bluetoothGranted;
      case EssentialPermissionType.notificationAccess:
        return notificationAccessGranted;
      case EssentialPermissionType.locationGps:
        return locationGpsGranted;
    }
  }

  int get totalCount => relevantTypes.length;

  int get grantedCount {
    var count = 0;
    for (final type in relevantTypes) {
      if (isGranted(type)) count++;
    }
    return count;
  }

  int get pendingCount => relevantTypes.length - grantedCount;
  bool get allGranted => pendingCount == 0;

  /// Detalle contextual opcional para orientar al usuario cuando un ítem está pendiente.
  String? detailHintFor(EssentialPermissionType type) {
    if (isGranted(type)) return null;
    switch (type) {
      case EssentialPermissionType.backgroundBattery:
        return 'Selecciona "Sin restricciones" o "Permitir" en optimización de batería.';
      case EssentialPermissionType.bluetooth:
        return !isBluetoothAdapterOn
            ? 'Enciende el Bluetooth del teléfono y concede permisos de dispositivos cercanos.'
            : 'Concede los permisos de escaneo y conexión Bluetooth.';
      case EssentialPermissionType.notificationAccess:
        return 'Activa el interruptor de "REstelar / ESTELA Bridge" en los ajustes de Android.';
      case EssentialPermissionType.locationGps:
        if (!isLocationServiceEnabled) {
          return 'Enciende el GPS del teléfono para registrar tus rutas.';
        }
        return !isBackgroundLocationGranted
            ? 'Recomendado: concede ubicación "Permitir todo el tiempo" y precisión exacta.'
            : 'Concede el permiso de ubicación con precisión alta.';
    }
  }
}

/// Contrato desacoplado de plataforma para consultar y activar permisos esenciales.
abstract class EssentialPermissionsBackend {
  bool get isSupportedPlatform;
  bool get isIosPlatform => false;
  List<EssentialPermissionType> get relevantPermissions => isIosPlatform
      ? EssentialPermissionsSnapshot.iosRelevantTypes
      : EssentialPermissionType.values;
  Future<EssentialPermissionsSnapshot> checkAll();
  Future<void> requestPermission(EssentialPermissionType type);
}

/// Implementación real para Android e iOS reutilizando `permission_handler`,
/// `geolocator`, `flutter_blue_plus` y el canal nativo `es.estela/bridge_controls`.
class DeviceEssentialPermissionsBackend implements EssentialPermissionsBackend {
  static const MethodChannel _controlChannel = MethodChannel(
    'es.estela/bridge_controls',
  );

  final BridgeNativeChannel _bridgeChannel;

  DeviceEssentialPermissionsBackend({BridgeNativeChannel? bridgeChannel})
    : _bridgeChannel = bridgeChannel ?? BridgeNativeChannel();

  @override
  bool get isIosPlatform =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  @override
  bool get isSupportedPlatform =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  @override
  List<EssentialPermissionType> get relevantPermissions => isIosPlatform
      ? EssentialPermissionsSnapshot.iosRelevantTypes
      : EssentialPermissionType.values;

  @override
  Future<EssentialPermissionsSnapshot> checkAll() async {
    if (!isSupportedPlatform) {
      return const EssentialPermissionsSnapshot.allReady();
    }

    if (isIosPlatform) {
      return _checkAllIos();
    }

    // --- ANDROID (4 permisos críticos intactos) ---
    // 1. Optimización de batería / segundo plano
    var batteryOk = false;
    try {
      batteryOk =
          await _controlChannel.invokeMethod<bool>(
            'isIgnoringBatteryOptimizations',
          ) ==
          true;
    } catch (_) {
      try {
        batteryOk = await Permission.ignoreBatteryOptimizations.isGranted;
      } catch (_) {
        batteryOk = false;
      }
    }

    // 2. Bluetooth (permisos Android 12+ y estado del adaptador)
    var btPermsOk = false;
    var btAdapterOn = true;
    try {
      final scanStatus = await Permission.bluetoothScan.status;
      final connectStatus = await Permission.bluetoothConnect.status;
      btPermsOk = scanStatus.isGranted && connectStatus.isGranted;
    } catch (_) {
      btPermsOk = false;
    }
    try {
      final adapterState = await FlutterBluePlus.adapterState.first.timeout(
        const Duration(milliseconds: 450),
        onTimeout: () => BluetoothAdapterState.unknown,
      );
      if (adapterState == BluetoothAdapterState.off ||
          adapterState == BluetoothAdapterState.turningOff) {
        btAdapterOn = false;
      }
    } catch (_) {
      btAdapterOn = true;
    }
    final bluetoothOk = btPermsOk && btAdapterOn;

    // 3. Acceso a notificaciones (NotificationListenerService)
    var notifOk = false;
    try {
      final status = await _bridgeChannel.checkNotificationPermission();
      notifOk = status == BridgePermissionStatus.granted;
    } catch (_) {
      notifOk = false;
    }

    // 4. GPS / Ubicación (servicio activo + permiso en uso y segundo plano)
    var gpsEnabled = false;
    var whenInUseOk = false;
    var bgLocOk = false;
    try {
      gpsEnabled = await Geolocator.isLocationServiceEnabled();
      final locPerm = await Geolocator.checkPermission();
      whenInUseOk =
          locPerm == LocationPermission.whileInUse ||
          locPerm == LocationPermission.always;
      bgLocOk = locPerm == LocationPermission.always;
      if (!bgLocOk) {
        try {
          bgLocOk = await Permission.locationAlways.isGranted;
        } catch (_) {}
      }
    } catch (_) {
      gpsEnabled = false;
    }
    final locationOk = gpsEnabled && whenInUseOk && bgLocOk;

    return EssentialPermissionsSnapshot(
      backgroundBatteryGranted: batteryOk,
      bluetoothGranted: bluetoothOk,
      notificationAccessGranted: notifOk,
      locationGpsGranted: locationOk,
      isLocationServiceEnabled: gpsEnabled,
      isBluetoothAdapterOn: btAdapterOn,
      isBackgroundLocationGranted: bgLocOk,
      relevantTypes: EssentialPermissionType.values,
    );
  }

  /// En iOS solo se evalúan Bluetooth y GPS/Ubicación (no existe optimización de
  /// batería agresiva de Android ni NotificationListenerService).
  Future<EssentialPermissionsSnapshot> _checkAllIos() async {
    var btPermsOk = false;
    var btAdapterOn = true;
    try {
      final btStatus = await Permission.bluetooth.status;
      btPermsOk = btStatus.isGranted;
    } catch (_) {
      btPermsOk = false;
    }
    try {
      final adapterState = await FlutterBluePlus.adapterState.first.timeout(
        const Duration(milliseconds: 450),
        onTimeout: () => BluetoothAdapterState.unknown,
      );
      if (adapterState == BluetoothAdapterState.off ||
          adapterState == BluetoothAdapterState.turningOff) {
        btAdapterOn = false;
      }
    } catch (_) {
      btAdapterOn = true;
    }
    final bluetoothOk = btPermsOk && btAdapterOn;

    var gpsEnabled = false;
    var whenInUseOk = false;
    var bgLocOk = false;
    try {
      gpsEnabled = await Geolocator.isLocationServiceEnabled();
      final locPerm = await Geolocator.checkPermission();
      whenInUseOk =
          locPerm == LocationPermission.whileInUse ||
          locPerm == LocationPermission.always;
      bgLocOk = locPerm == LocationPermission.always;
      if (!bgLocOk) {
        try {
          bgLocOk = await Permission.locationAlways.isGranted;
        } catch (_) {}
      }
    } catch (_) {
      gpsEnabled = false;
    }
    final locationOk = gpsEnabled && whenInUseOk && bgLocOk;

    return EssentialPermissionsSnapshot(
      backgroundBatteryGranted: true,
      bluetoothGranted: bluetoothOk,
      notificationAccessGranted: true,
      locationGpsGranted: locationOk,
      isLocationServiceEnabled: gpsEnabled,
      isBluetoothAdapterOn: btAdapterOn,
      isBackgroundLocationGranted: bgLocOk,
      relevantTypes: EssentialPermissionsSnapshot.iosRelevantTypes,
    );
  }

  @override
  Future<void> requestPermission(EssentialPermissionType type) async {
    if (!isSupportedPlatform) return;

    if (isIosPlatform) {
      await _requestPermissionIos(type);
      return;
    }

    switch (type) {
      case EssentialPermissionType.backgroundBattery:
        try {
          await _controlChannel.invokeMethod<bool>(
            'requestIgnoreBatteryOptimizations',
          );
        } catch (_) {
          try {
            await Permission.ignoreBatteryOptimizations.request();
          } catch (_) {}
        }
        break;

      case EssentialPermissionType.bluetooth:
        try {
          final results = await [
            Permission.bluetoothScan,
            Permission.bluetoothConnect,
          ].request();
          final permanentlyDenied = results.values.any(
            (s) => s.isPermanentlyDenied,
          );
          if (permanentlyDenied) {
            await _openAppSettings();
            return;
          }
          final granted = results.values.every((s) => s.isGranted);
          if (granted) {
            final adapterState = await FlutterBluePlus.adapterState.first
                .timeout(
                  const Duration(milliseconds: 450),
                  onTimeout: () => BluetoothAdapterState.unknown,
                );
            if (adapterState == BluetoothAdapterState.off ||
                adapterState == BluetoothAdapterState.turningOff) {
              await _controlChannel.invokeMethod<bool>('openBluetoothSettings');
            }
          }
        } catch (_) {
          await _openAppSettings();
        }
        break;

      case EssentialPermissionType.notificationAccess:
        await _bridgeChannel.openNotificationAccessSettings();
        break;

      case EssentialPermissionType.locationGps:
        try {
          final enabled = await Geolocator.isLocationServiceEnabled();
          if (!enabled) {
            await Geolocator.openLocationSettings();
            return;
          }
          final inUse = await Permission.locationWhenInUse.request();
          if (inUse.isPermanentlyDenied) {
            await _openAppSettings();
            return;
          }
          if (inUse.isGranted) {
            final always = await Permission.locationAlways.status;
            if (!always.isGranted) {
              final reqAlways = await Permission.locationAlways.request();
              if (reqAlways.isPermanentlyDenied || reqAlways.isDenied) {
                await _openAppSettings();
              }
            }
          }
        } catch (_) {
          await _openAppSettings();
        }
        break;
    }
  }

  Future<void> _requestPermissionIos(EssentialPermissionType type) async {
    switch (type) {
      case EssentialPermissionType.bluetooth:
        try {
          final status = await Permission.bluetooth.request();
          if (status.isPermanentlyDenied || status.isDenied) {
            await _openAppSettings();
          }
        } catch (_) {
          await _openAppSettings();
        }
        break;
      case EssentialPermissionType.locationGps:
        try {
          final enabled = await Geolocator.isLocationServiceEnabled();
          if (!enabled) {
            await Geolocator.openLocationSettings();
            return;
          }
          final inUse = await Permission.locationWhenInUse.request();
          if (inUse.isPermanentlyDenied) {
            await _openAppSettings();
            return;
          }
          if (inUse.isGranted) {
            final always = await Permission.locationAlways.status;
            if (!always.isGranted) {
              final reqAlways = await Permission.locationAlways.request();
              if (reqAlways.isPermanentlyDenied || reqAlways.isDenied) {
                await _openAppSettings();
              }
            }
          }
        } catch (_) {
          await _openAppSettings();
        }
        break;
      case EssentialPermissionType.backgroundBattery:
      case EssentialPermissionType.notificationAccess:
        // No aplican en iOS
        break;
    }
  }

  Future<void> _openAppSettings() async {
    try {
      await _controlChannel.invokeMethod<bool>('openAppSettings');
    } catch (_) {
      try {
        await openAppSettings();
      } catch (_) {}
    }
  }
}

/// Servicio reactivo que centraliza la comprobación, solicitud guiada y
/// re-evaluación automática de los 4 permisos esenciales de REstelar.
class EssentialPermissionsService extends ChangeNotifier {
  static const String _dismissedKey = 'rc_essential_perms_dismissed_v1';

  static EssentialPermissionsService? _instance;
  static EssentialPermissionsService get instance =>
      _instance ??= EssentialPermissionsService();

  @visibleForTesting
  static void setMockInstance(EssentialPermissionsService? mock) {
    _instance = mock;
  }

  @visibleForTesting
  static void resetForTesting() {
    _instance?.dispose();
    _instance = null;
  }

  final EssentialPermissionsBackend _backend;
  SharedPreferences? _prefs;

  EssentialPermissionsSnapshot _snapshot =
      const EssentialPermissionsSnapshot.allReady();
  bool _hasChecked = false;
  bool _isChecking = false;
  bool _dismissedInSession = false;
  bool _isDisposed = false;

  EssentialPermissionsService({
    EssentialPermissionsBackend? backend,
    SharedPreferences? prefs,
  }) : _backend = backend ?? DeviceEssentialPermissionsBackend(),
       _prefs = prefs;

  bool get isSupportedPlatform => _backend.isSupportedPlatform;
  bool get isIosPlatform => _backend.isIosPlatform;
  List<EssentialPermissionType> get relevantPermissions =>
      _backend.relevantPermissions;
  EssentialPermissionsSnapshot get snapshot => _snapshot;
  bool get hasChecked => _hasChecked;
  bool get isChecking => _isChecking;

  Future<SharedPreferences?> _ensurePrefs() async {
    if (_prefs != null) return _prefs;
    try {
      _prefs = await SharedPreferences.getInstance();
      return _prefs;
    } catch (_) {
      return null;
    }
  }

  /// Re-evalúa en tiempo real el estado de los 4 permisos esenciales.
  Future<EssentialPermissionsSnapshot> refresh() async {
    if (_isDisposed) return _snapshot;
    if (_isChecking) return _snapshot;
    _isChecking = true;
    try {
      _snapshot = await _backend.checkAll();
      _hasChecked = true;
      if (_snapshot.allGranted) {
        final prefs = await _ensurePrefs();
        await prefs?.remove(_dismissedKey);
      }
      return _snapshot;
    } finally {
      _isChecking = false;
      if (!_isDisposed) notifyListeners();
    }
  }

  /// Dispara la solicitud nativa o pantalla exacta de ajustes para [type] y
  /// re-evalúa el estado inmediatamente después.
  Future<EssentialPermissionsSnapshot> request(
    EssentialPermissionType type,
  ) async {
    if (_isDisposed) return _snapshot;
    await _backend.requestPermission(type);
    return refresh();
  }

  /// Determina si debe mostrarse automáticamente el checklist al iniciar la app:
  /// solo en plataforma compatible (Android) cuando falta algún permiso crítico
  /// y el usuario no eligió "Configurar después" todavía.
  Future<bool> shouldShowStartupPrompt() async {
    if (!_backend.isSupportedPlatform || _dismissedInSession) return false;
    final current = await refresh();
    if (current.allGranted) return false;
    final prefs = await _ensurePrefs();
    final dismissed = prefs?.getBool(_dismissedKey) ?? false;
    return !dismissed;
  }

  /// Registra que el usuario eligió "Configurar después" para no bloquear su acceso.
  Future<void> dismissForNow() async {
    _dismissedInSession = true;
    final prefs = await _ensurePrefs();
    await prefs?.setBool(_dismissedKey, true);
  }

  @override
  void dispose() {
    _isDisposed = true;
    super.dispose();
  }
}
