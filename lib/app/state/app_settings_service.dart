import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../features/maintenance/domain/entities/moto_profile.dart';
import '../../features/navigation/domain/services/navigation_source.dart';

/// Servicio de persistencia local para las preferencias de Road Companion.
///
/// Encapsula la interacción con [SharedPreferences] para guardar y restaurar
/// el modo de tema, el garaje multi-moto (`rc_moto_garage_v1`), la moto activa
/// (`rc_active_moto_id_v1`), las claves legadas de moto única y la fuente de
/// navegación seleccionada.
class AppSettingsService {
  static const String _keyThemeMode = 'rc_theme_mode';
  static const String _keyMotorcycleBrand = 'rc_moto_brand';
  static const String _keyMotorcycleModel = 'rc_moto_model';
  static const String _keyMotorcycleCustomName = 'rc_moto_custom_name';
  static const String _keyMotorcycleColor = 'rc_moto_color';
  static const String _keyMotorcycleYear = 'rc_moto_year';
  static const String _keySelectedNavigationSource = 'rc_selected_nav_source';
  static const String _keyMotorcycleGarage = 'rc_moto_garage_v1';
  static const String _keyActiveMotorcycleId = 'rc_active_moto_id_v1';
  static const String _keyDeveloperMode = 'rc_developer_mode_v1';
  static const String _keyEnableTripperAlerts = 'rc_enable_tripper_alerts_v1';

  SharedPreferences? _prefs;

  AppSettingsService([this._prefs]);

  /// Crea una instancia cargando las [SharedPreferences] reales del sistema.
  static Future<AppSettingsService> create() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return AppSettingsService(prefs);
    } catch (_) {
      // Fallback a modo en memoria tolerante ante fallos
      return AppSettingsService(null);
    }
  }

  Future<SharedPreferences?> _ensurePrefs() async {
    if (_prefs != null) return _prefs;
    try {
      _prefs = await SharedPreferences.getInstance();
      return _prefs;
    } catch (_) {
      return null;
    }
  }

  /// Carga el [ThemeMode] guardado; retorna [ThemeMode.system] por defecto.
  ThemeMode loadThemeMode() {
    final value = _prefs?.getString(_keyThemeMode);
    switch (value) {
      case 'light':
        return ThemeMode.light;
      case 'dark':
        return ThemeMode.dark;
      case 'system':
      default:
        return ThemeMode.system;
    }
  }

  /// Persiste el [ThemeMode] seleccionado.
  Future<void> saveThemeMode(ThemeMode mode) async {
    String modeString;
    switch (mode) {
      case ThemeMode.light:
        modeString = 'light';
        break;
      case ThemeMode.dark:
        modeString = 'dark';
        break;
      case ThemeMode.system:
        modeString = 'system';
        break;
    }
    await _prefs?.setString(_keyThemeMode, modeString);
  }

  /// Carga la marca de la motocicleta configurada (claves legadas).
  String loadMotorcycleBrand({String fallback = 'Royal Enfield'}) {
    return _prefs?.getString(_keyMotorcycleBrand) ?? fallback;
  }

  /// Carga el modelo de la motocicleta configurada (claves legadas).
  String loadMotorcycleModel({String fallback = 'Meteor 350'}) {
    return _prefs?.getString(_keyMotorcycleModel) ?? fallback;
  }

  /// Carga el nombre personalizado de la motocicleta (claves legadas).
  String loadMotorcycleCustomName({String fallback = 'StormBlue'}) {
    return _prefs?.getString(_keyMotorcycleCustomName) ?? fallback;
  }

  /// Carga el color de la motocicleta (opcional, compatible con datos antiguos).
  String? loadMotorcycleColor() {
    final raw = _prefs?.getString(_keyMotorcycleColor)?.trim();
    return (raw != null && raw.isNotEmpty) ? raw : null;
  }

  /// Carga el año del modelo de la motocicleta (opcional).
  int? loadMotorcycleYear() {
    final val = _prefs?.getInt(_keyMotorcycleYear);
    if (val != null && val >= 1950 && val <= 2100) return val;
    return null;
  }

  /// Persiste los datos del perfil de la motocicleta en las claves legadas.
  Future<void> saveMotorcycleProfile({
    required String brand,
    required String model,
    required String customName,
    String? color,
    int? modelYear,
  }) async {
    await _prefs?.setString(_keyMotorcycleBrand, brand);
    await _prefs?.setString(_keyMotorcycleModel, model);
    await _prefs?.setString(_keyMotorcycleCustomName, customName);
    if (color != null && color.trim().isNotEmpty) {
      await _prefs?.setString(_keyMotorcycleColor, color.trim());
    } else if (color != null) {
      await _prefs?.remove(_keyMotorcycleColor);
    }
    if (modelYear != null && modelYear >= 1950 && modelYear <= 2100) {
      await _prefs?.setInt(_keyMotorcycleYear, modelYear);
    } else if (modelYear == null) {
      await _prefs?.remove(_keyMotorcycleYear);
    }
  }

  /// Carga la lista completa de motocicletas del garaje (`rc_moto_garage_v1`).
  /// Retorna lista vacía si aún no se ha migrado desde el formato de moto única.
  List<MotoProfile> loadGarage() {
    final raw = _prefs?.getString(_keyMotorcycleGarage);
    if (raw == null || raw.trim().isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final motos = <MotoProfile>[];
      final seenIds = <String>{};
      for (final item in decoded) {
        if (item is Map) {
          final parsed = MotoProfile.fromJson(Map<String, dynamic>.from(item));
          if (seenIds.add(parsed.id)) {
            motos.add(parsed);
          }
        }
      }
      return List<MotoProfile>.unmodifiable(motos);
    } catch (_) {
      return const [];
    }
  }

  /// Persiste la lista completa del garaje multi-moto.
  Future<void> saveGarage(List<MotoProfile> garage) async {
    final prefs = await _ensurePrefs();
    if (prefs == null) return;
    final serialized = jsonEncode(garage.map((m) => m.toJson()).toList());
    await prefs.setString(_keyMotorcycleGarage, serialized);
  }

  /// Carga el ID de la motocicleta activa actual.
  String? loadActiveMotorcycleId() {
    final raw = _prefs?.getString(_keyActiveMotorcycleId)?.trim();
    return (raw != null && raw.isNotEmpty) ? raw : null;
  }

  /// Persiste el ID de la motocicleta activa actual.
  Future<void> saveActiveMotorcycleId(String id) async {
    await _prefs?.setString(_keyActiveMotorcycleId, id);
  }

  /// Carga la fuente de navegación seleccionada para el viaje (por defecto: AUTO).
  SelectedNavigationSourceType loadSelectedNavigationSource() {
    final raw = _prefs?.getString(_keySelectedNavigationSource);
    if (raw == null) return SelectedNavigationSourceType.auto;
    return SelectedNavigationSourceType.fromStorageKey(raw);
  }

  /// Persiste la fuente de navegación seleccionada (`internal`, `waze`, `googleMaps`).
  Future<void> saveSelectedNavigationSource(
    SelectedNavigationSourceType source,
  ) async {
    await _prefs?.setString(_keySelectedNavigationSource, source.name);
  }

  /// Carga el estado del Modo desarrollador (por defecto desactivado para el público).
  bool loadDeveloperModeEnabled() {
    return _prefs?.getBool(_keyDeveloperMode) ?? false;
  }

  /// Persiste el estado del Modo desarrollador.
  Future<void> saveDeveloperModeEnabled(bool enabled) async {
    await _prefs?.setBool(_keyDeveloperMode, enabled);
  }

  /// Carga el Feature Flag de alertas temporales en el Tripper Pod (por defecto `false`).
  bool loadEnableTripperAlerts() {
    return _prefs?.getBool(_keyEnableTripperAlerts) ?? false;
  }

  /// Indica si ya existe un valor explícitamente guardado en [SharedPreferences]
  /// para el switch de alertas temporales (`null` si nunca se ha guardado).
  bool? loadSavedEnableTripperAlertsOrNull() {
    if (_prefs == null || !_prefs!.containsKey(_keyEnableTripperAlerts)) {
      return null;
    }
    return _prefs!.getBool(_keyEnableTripperAlerts);
  }

  /// Recarga desde [SharedPreferences] el estado persistido del switch de alertas.
  /// Retorna `null` si aún no existe una clave persistida o si no hay almacenamiento.
  Future<bool?> reloadEnableTripperAlerts() async {
    final prefs = await _ensurePrefs();
    if (prefs == null) return null;
    if (!prefs.containsKey(_keyEnableTripperAlerts)) return null;
    return prefs.getBool(_keyEnableTripperAlerts);
  }

  /// Persiste inmediatamente el Feature Flag de alertas temporales en el Tripper Pod.
  Future<void> saveEnableTripperAlerts(bool enabled) async {
    final prefs = await _ensurePrefs();
    await prefs?.setBool(_keyEnableTripperAlerts, enabled);
  }
}
