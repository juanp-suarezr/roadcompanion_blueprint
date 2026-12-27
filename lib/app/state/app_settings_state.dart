import 'dart:async';
import 'package:flutter/material.dart';

import '../../core/network/sync_service.dart';
import '../../features/bridge/infrastructure/services/bridge_native_channel.dart';
import '../../features/maintenance/domain/entities/moto_profile.dart';
import '../../features/navigation/alerts/tripper_alert_channels.dart';
import '../../features/navigation/alerts/tripper_weather_alert_monitor.dart';
import '../../features/navigation/domain/services/navigation_source.dart';
import 'app_settings_service.dart';

/// Notificador de estado global para los ajustes reactivos de Road Companion.
///
/// Gestiona tema, fuente de navegación y el garaje multi-moto (`garage` +
/// `activeMotorcycleId`) con migración automática y 100 % retrocompatible desde
/// las preferencias de moto única.
class AppSettingsState extends ChangeNotifier {
  final AppSettingsService _service;

  late ThemeMode _themeMode;
  late List<MotoProfile> _garage;
  late String _activeMotorcycleId;
  late SelectedNavigationSourceType _selectedNavigationSource;
  late bool _developerModeEnabled;
  late bool _enableTripperAlerts;
  int _idCounter = 0;

  AppSettingsState(this._service) {
    _themeMode = _service.loadThemeMode();
    _selectedNavigationSource = _service.loadSelectedNavigationSource();
    _developerModeEnabled = _service.loadDeveloperModeEnabled();
    _enableTripperAlerts = _service.loadEnableTripperAlerts();

    final loadedGarage = _service.loadGarage();
    if (loadedGarage.isNotEmpty) {
      _garage = List<MotoProfile>.from(loadedGarage);
      final savedActiveId = _service.loadActiveMotorcycleId();
      if (savedActiveId != null &&
          _garage.any((moto) => moto.id == savedActiveId)) {
        _activeMotorcycleId = savedActiveId;
      } else {
        _activeMotorcycleId = _garage.first.id;
      }
    } else {
      // Migración automática 100 % retrocompatible desde moto única legada
      final legacyBrand = _service.loadMotorcycleBrand();
      final legacyModel = _service.loadMotorcycleModel();
      final legacyCustomName = _service.loadMotorcycleCustomName();
      final legacyColor = _service.loadMotorcycleColor();
      final legacyYear = _service.loadMotorcycleYear();
      final isRoyalEnfield = legacyBrand.toLowerCase().contains(
        'royal enfield',
      );

      final migrated = isRoyalEnfield
          ? MotoProfile.royalEnfieldDefault(
              id: MotoProfile.defaultPrimaryId,
              nickname: legacyCustomName,
              modelName: legacyModel,
              color: legacyColor,
              modelYear: legacyYear,
            ).copyWith(brand: legacyBrand)
          : MotoProfile.generalDefault(
              id: MotoProfile.defaultPrimaryId,
              nickname: legacyCustomName,
              brand: legacyBrand,
              modelName: legacyModel,
              color: legacyColor,
              modelYear: legacyYear,
            );

      _garage = [migrated];
      _activeMotorcycleId = migrated.id;
      unawaited(_persistGarageAndActive());
    }
  }

  /// Modo de tema actual de la aplicación.
  ThemeMode get themeMode => _themeMode;

  /// Lista inmutable de todas las motocicletas registradas en el garaje.
  List<MotoProfile> get garage => List<MotoProfile>.unmodifiable(_garage);

  /// ID de la motocicleta seleccionada actualmente.
  String get activeMotorcycleId => _activeMotorcycleId;

  /// Motocicleta activa actual (siempre válida).
  MotoProfile get activeMotorcycle {
    for (final moto in _garage) {
      if (moto.id == _activeMotorcycleId) return moto;
    }
    return _garage.first;
  }

  /// Alias de compatibilidad hacia la motocicleta activa.
  MotoProfile get motoProfile => activeMotorcycle;

  /// Etiqueta corta de la moto activa (ej. `StormBlue · Meteor 350`).
  String get activeMotorcycleLabel => activeMotorcycle.shortLabel;

  /// Marca registrada de la motocicleta activa.
  String get motorcycleBrand => activeMotorcycle.brand;

  /// Modelo de la motocicleta activa.
  String get motorcycleModel => activeMotorcycle.modelName;

  /// Nombre personalizado o apodo de la motocicleta activa (ej. "StormBlue").
  String get motorcycleCustomName => activeMotorcycle.displayName;

  /// Color opcional de la motocicleta activa (ej. "Stellar Blue").
  String? get motorcycleColor => activeMotorcycle.color;

  /// Año opcional del modelo de la motocicleta activa (ej. 2027).
  int? get motorcycleYear => activeMotorcycle.modelYear;

  /// Placa opcional de la motocicleta activa (ej. `ABC12D` o `ABC123`).
  String? get motorcyclePlate => activeMotorcycle.plate;

  /// Dirección MAC opcional del Tripper Pod vinculado a la moto activa.
  String? get motorcycleTripperMac => activeMotorcycle.tripperMacAddress;

  /// Fuente de navegación principal seleccionada (Waze, Google Maps o Interna).
  SelectedNavigationSourceType get selectedNavigationSource =>
      _selectedNavigationSource;

  /// Indica si el Modo desarrollador (herramientas avanzadas de diagnóstico) está activo.
  bool get developerModeEnabled => _developerModeEnabled;

  /// Feature Flag de alertas temporales en el Tripper Pod (llamadas, mensajes, clima).
  bool get enableTripperAlerts => _enableTripperAlerts;

  /// Activa o desactiva las alertas temporales en el Tripper Pod, persiste el
  /// estado inmediatamente en almacenamiento local y sincroniza el árbitro,
  /// el canal nativo Android y el monitor de clima al instante.
  Future<void> setEnableTripperAlerts(bool enabled) async {
    final changed = _enableTripperAlerts != enabled;
    _enableTripperAlerts = enabled;
    if (changed) {
      notifyListeners();
    }
    await _service.saveEnableTripperAlerts(enabled);
    try {
      await TripperAlertChannels.instance.setEnabled(enabled);
      TripperWeatherAlertMonitor.instance.setEnabled(enabled);
    } catch (_) {}
  }

  /// Recarga y sincroniza el switch de alertas temporales desde almacenamiento
  /// local (y respaldo nativo Android si faltara la clave en Flutter) sin pisar
  /// nunca un estado `true` ya guardado con `false` mientras se consultan permisos.
  Future<void> syncTripperAlertsFromStorage() async {
    bool? persisted = await _service.reloadEnableTripperAlerts();
    if (persisted == null) {
      final nativeFallback =
          await TripperAlertChannels.instance.readNativeEnabledFallback();
      if (nativeFallback != null) {
        persisted = nativeFallback;
        await _service.saveEnableTripperAlerts(nativeFallback);
      }
    }

    if (persisted != null && persisted != _enableTripperAlerts) {
      _enableTripperAlerts = persisted;
      notifyListeners();
    }

    try {
      await TripperAlertChannels.instance.setEnabled(_enableTripperAlerts);
      TripperWeatherAlertMonitor.instance.setEnabled(_enableTripperAlerts);
    } catch (_) {}
  }

  /// Activa o desactiva el Modo desarrollador y persiste el cambio.
  void setDeveloperModeEnabled(bool enabled) {
    if (_developerModeEnabled == enabled) return;
    _developerModeEnabled = enabled;
    notifyListeners();
    unawaited(_service.saveDeveloperModeEnabled(enabled));
  }

  /// Actualiza y persiste la fuente de navegación seleccionada.
  void setSelectedNavigationSource(SelectedNavigationSourceType source) {
    if (_selectedNavigationSource == source) return;
    _selectedNavigationSource = source;
    notifyListeners();
    _service.saveSelectedNavigationSource(source);
    try {
      BridgeNativeChannel().setSelectedSourcePackage(source.androidPackageName);
    } catch (_) {}
  }

  /// Actualiza el modo de tema y lo persiste de inmediato.
  void setThemeMode(ThemeMode mode) {
    if (_themeMode == mode) return;
    _themeMode = mode;
    notifyListeners();
    _service.saveThemeMode(mode);
  }

  /// Agrega una nueva motocicleta al garaje (genera un ID único si falta o colisiona).
  Future<MotoProfile> addMotorcycle(
    MotoProfile moto, {
    bool setActive = false,
  }) async {
    var candidateId = moto.id.trim();
    if (candidateId.isEmpty || _garage.any((m) => m.id == candidateId)) {
      _idCounter += 1;
      candidateId =
          'moto_${DateTime.now().microsecondsSinceEpoch}_$_idCounter';
    }

    final normalizedMac = MotoProfile.normalizeMac(moto.tripperMacAddress);
    if (normalizedMac != null) {
      _clearDuplicateMac(normalizedMac, exceptMotoId: candidateId);
    }

    final created = moto.copyWith(
      id: candidateId,
      tripperMacAddress: normalizedMac,
      updatedAt: moto.updatedAt ?? DateTime.now().toUtc(),
    );
    _garage.add(created);
    if (setActive) {
      _activeMotorcycleId = created.id;
    }

    notifyListeners();
    await _persistGarageAndActive();
    SyncService.instance.scheduleAutoSync();
    return created;
  }

  /// Actualiza una motocicleta existente por su `id`.
  ///
  /// Por seguridad, si [updated.tripperMacAddress] llega vacío/nulo y la moto
  /// ya tenía una MAC guardada, conserva la MAC existente salvo que
  /// [allowClearTripperMac] sea `true` explícitamente.
  Future<void> updateMotorcycle(
    MotoProfile updated, {
    bool allowClearTripperMac = false,
  }) async {
    final idx = _garage.indexWhere((m) => m.id == updated.id);
    if (idx < 0) return;

    final existing = _garage[idx];
    final incomingMac = MotoProfile.normalizeMac(updated.tripperMacAddress);
    final normalizedMac = allowClearTripperMac
        ? incomingMac
        : (incomingMac ?? MotoProfile.normalizeMac(existing.tripperMacAddress));
    if (normalizedMac != null) {
      _clearDuplicateMac(normalizedMac, exceptMotoId: updated.id);
    }

    _garage[idx] = updated.copyWith(
      tripperMacAddress: normalizedMac,
      updatedAt: updated.updatedAt ?? DateTime.now().toUtc(),
    );
    notifyListeners();
    await _persistGarageAndActive();
    SyncService.instance.scheduleAutoSync();
  }

  /// Elimina una motocicleta por `id`. Impide borrar la última moto del garaje.
  Future<bool> removeMotorcycle(String id) async {
    if (_garage.length <= 1) return false;
    final idx = _garage.indexWhere((m) => m.id == id);
    if (idx < 0) return false;

    _garage.removeAt(idx);
    if (_activeMotorcycleId == id) {
      _activeMotorcycleId = _garage.first.id;
    }

    notifyListeners();
    await _persistGarageAndActive();
    SyncService.instance.scheduleAutoSync();
    return true;
  }

  /// Selecciona la motocicleta activa del garaje por su `id`.
  Future<bool> setActiveMotorcycle(String id) async {
    if (!_garage.any((m) => m.id == id)) return false;
    if (_activeMotorcycleId == id) return true;

    _activeMotorcycleId = id;
    notifyListeners();
    await _persistGarageAndActive();
    SyncService.instance.scheduleAutoSync();
    return true;
  }

  /// Busca una motocicleta vinculada a [mac] (`tripperMacAddress`) y, si existe,
  /// la activa automáticamente para rodar con ella.
  Future<MotoProfile?> selectMotorcycleByTripperMac(String mac) async {
    final normalized = MotoProfile.normalizeMac(mac);
    if (normalized == null) return null;

    for (final moto in _garage) {
      if (MotoProfile.normalizeMac(moto.tripperMacAddress) == normalized) {
        await setActiveMotorcycle(moto.id);
        return moto;
      }
    }
    return null;
  }

  /// Persiste inmediatamente la dirección MAC del Tripper Pod al primer intento
  /// de conexión (antes de esperar confirmación GATT completa):
  /// - Si otra motocicleta del garaje ya tiene esa MAC, la selecciona como activa.
  /// - Si ninguna moto la tiene, la guarda en la motocicleta activa, persiste en
  ///   almacenamiento local y dispara `SyncService.instance.scheduleAutoSync()`.
  Future<MotoProfile?> bindTripperMacOnConnectionAttempt(String mac) async {
    final normalized = MotoProfile.normalizeMac(mac);
    if (normalized == null) return null;

    for (final moto in _garage) {
      if (MotoProfile.normalizeMac(moto.tripperMacAddress) == normalized) {
        if (_activeMotorcycleId != moto.id) {
          await setActiveMotorcycle(moto.id);
        }
        return activeMotorcycle;
      }
    }

    final current = activeMotorcycle;
    final idx = _garage.indexWhere((m) => m.id == current.id);
    if (idx < 0) return null;

    _clearDuplicateMac(normalized, exceptMotoId: current.id);
    final updated = current.copyWith(
      tripperMacAddress: normalized,
      updatedAt: DateTime.now().toUtc(),
    );
    _garage[idx] = updated;
    notifyListeners();
    await _persistGarageAndActive();
    SyncService.instance.scheduleAutoSync();
    return updated;
  }

  /// Actualiza y persiste la ficha de la motocicleta **activa** (retrocompatible).
  /// Devuelve un [Future] que completa al terminar la escritura en disco.
  Future<void> updateMotorcycleProfile({
    String? brand,
    String? model,
    String? customName,
    String? color,
    int? modelYear,
    bool clearModelYear = false,
    String? plate,
    bool clearPlate = false,
    String? tripperMacAddress,
    bool clearTripperMac = false,
    double? odometerKm,
    MotoBrandPreset? brandPreset,
    bool? hasFirstService,
    double? firstServiceKm,
    double? recurringServiceIntervalKm,
    double? chainIntervalKm,
  }) async {
    final current = activeMotorcycle;
    final newBrand = brand?.trim() ?? current.brand;
    final newModel = model?.trim() ?? current.modelName;
    final newCustomName = customName?.trim() ?? current.displayName;

    final resolvedBrand = newBrand.isNotEmpty ? newBrand : 'Motocicleta';
    final resolvedModel = newModel.isNotEmpty ? newModel : 'Personalizada';
    final resolvedNick = newCustomName.isNotEmpty
        ? newCustomName
        : 'Road Companion';

    final resolvedColor = color != null
        ? (color.trim().isEmpty ? null : color.trim())
        : current.color;

    int? resolvedYear = current.modelYear;
    if (clearModelYear) {
      resolvedYear = null;
    } else if (modelYear != null && modelYear >= 1950 && modelYear <= 2100) {
      resolvedYear = modelYear;
    }

    String? resolvedPlate = current.plate;
    if (clearPlate) {
      resolvedPlate = null;
    } else if (plate != null) {
      resolvedPlate = MotoProfile.normalizePlate(plate);
    }

    String? resolvedMac = current.tripperMacAddress;
    if (clearTripperMac) {
      resolvedMac = null;
    } else if (tripperMacAddress != null) {
      resolvedMac = MotoProfile.normalizeMac(tripperMacAddress);
    }

    final resolvedOdo =
        (odometerKm != null && odometerKm.isFinite && odometerKm >= 0)
        ? odometerKm
        : current.odometerKm;

    if (resolvedMac != null) {
      _clearDuplicateMac(resolvedMac, exceptMotoId: current.id);
    }

    final idx = _garage.indexWhere((m) => m.id == current.id);
    if (idx >= 0) {
      _garage[idx] = current.copyWith(
        nickname: resolvedNick,
        brand: resolvedBrand,
        modelName: resolvedModel,
        color: resolvedColor,
        modelYear: resolvedYear,
        plate: resolvedPlate,
        tripperMacAddress: resolvedMac,
        odometerKm: resolvedOdo,
        updatedAt: DateTime.now().toUtc(),
        brandPreset: brandPreset,
        hasFirstService: hasFirstService,
        firstServiceKm: firstServiceKm,
        recurringServiceIntervalKm: recurringServiceIntervalKm,
        chainIntervalKm: chainIntervalKm,
      );
    }

    notifyListeners();
    await _persistGarageAndActive();
    SyncService.instance.scheduleAutoSync();
  }

  void _clearDuplicateMac(String normalizedMac, {required String exceptMotoId}) {
    for (int i = 0; i < _garage.length; i++) {
      final moto = _garage[i];
      if (moto.id != exceptMotoId &&
          MotoProfile.normalizeMac(moto.tripperMacAddress) == normalizedMac) {
        _garage[i] = moto.copyWith(tripperMacAddress: null);
      }
    }
  }

  Future<void> _persistGarageAndActive() async {
    final active = activeMotorcycle;
    await _service.saveGarage(_garage);
    await _service.saveActiveMotorcycleId(active.id);
    await _service.saveMotorcycleProfile(
      brand: active.brand,
      model: active.modelName,
      customName: active.displayName,
      color: active.color ?? '',
      modelYear: active.modelYear,
    );
  }
}

/// Provider elemental basado en InheritedWidget para proveer [AppSettingsState]
/// a través del árbol de widgets de manera limpia y sin dependencias pesadas.
class AppSettingsScope extends InheritedNotifier<AppSettingsState> {
  const AppSettingsScope({
    super.key,
    required AppSettingsState settings,
    required super.child,
  }) : super(notifier: settings);

  /// Obtiene la instancia de [AppSettingsState] más cercana en el árbol.
  static AppSettingsState of(BuildContext context) {
    final scope = context
        .dependOnInheritedWidgetOfExactType<AppSettingsScope>();
    assert(
      scope != null,
      'No se encontró ningún AppSettingsScope en el contexto actual.',
    );
    return scope!.notifier!;
  }

  /// Obtiene la instancia de [AppSettingsState] más cercana o `null` si no existe en el árbol,
  /// suscribiendo el widget a cambios reactivos.
  static AppSettingsState? maybeOf(BuildContext context) {
    return context
        .dependOnInheritedWidgetOfExactType<AppSettingsScope>()
        ?.notifier;
  }

  /// Obtiene la instancia de [AppSettingsState] sin suscribirse a reconstrucciones,
  /// retornando `null` si no existe en el árbol.
  static AppSettingsState? maybeRead(BuildContext context) {
    final element = context
        .getElementForInheritedWidgetOfExactType<AppSettingsScope>();
    final scope = element?.widget as AppSettingsScope?;
    return scope?.notifier;
  }

  /// Obtiene la instancia de [AppSettingsState] sin suscribirse a reconstrucciones.
  static AppSettingsState read(BuildContext context) {
    final element = context
        .getElementForInheritedWidgetOfExactType<AppSettingsScope>();
    final scope = element?.widget as AppSettingsScope?;
    assert(
      scope != null,
      'No se encontró ningún AppSettingsScope en el contexto actual.',
    );
    return scope!.notifier!;
  }
}
