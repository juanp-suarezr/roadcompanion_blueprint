import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../../core/network/estela_api_client.dart';
import 'divipola_service.dart';

/// Definición visual de una categoría del Directorio Motero / Aliados.
class DirectoryCategoryOption {
  final String? key;
  final String label;

  const DirectoryCategoryOption({required this.key, required this.label});
}

/// Servicio local-first para consultar, filtrar y cachear en `SharedPreferences`
/// el Directorio Motero / Aliados (`GET /api/places`), con soporte para filtros
/// en cascada DIVIPOLA (Departamento → Municipio → Categoría) y retrocompatibilidad
/// por `city`/`department`.
class PlacesDirectoryService extends ChangeNotifier {
  static const String cacheStorageKey = 'estela_places_directory_cache_v1';

  /// Categorías visibles en el filtro (incluye `grua` aunque aún no tenga registros).
  static const List<DirectoryCategoryOption> categoryOptions = [
    DirectoryCategoryOption(key: null, label: 'Todos'),
    DirectoryCategoryOption(key: 'taller', label: 'Taller'),
    DirectoryCategoryOption(key: 'repuestos', label: 'Repuestos'),
    DirectoryCategoryOption(key: 'lubricantes', label: 'Lubricantes'),
    DirectoryCategoryOption(key: 'lavadero', label: 'Lavadero'),
    DirectoryCategoryOption(key: 'hotel', label: 'Hotel'),
    DirectoryCategoryOption(key: 'restaurante', label: 'Restaurante'),
    DirectoryCategoryOption(key: 'grua', label: 'Grúa'),
    DirectoryCategoryOption(key: 'app_servicios', label: 'App/Servicios'),
  ];

  static String labelForCategory(String category) {
    final norm = category.trim().toLowerCase();
    for (final opt in categoryOptions) {
      if (opt.key == norm) return opt.label;
    }
    switch (norm) {
      case 'workshop':
        return 'Taller';
      case 'lodging':
        return 'Hotel';
      case 'cafe':
        return 'Café';
      case 'club':
        return 'Club';
      case 're_dealer':
        return 'Concesionario RE';
      case 'tire_shop':
        return 'Montallantas';
      default:
        return 'Aliado';
    }
  }

  static PlacesDirectoryService? _instance;

  static PlacesDirectoryService get instance =>
      _instance ??= PlacesDirectoryService();

  @visibleForTesting
  static void setMockInstance(PlacesDirectoryService? mock) {
    _instance = mock;
  }

  @visibleForTesting
  static void resetForTesting() {
    _instance?.dispose();
    _instance = null;
  }

  final EstelaApiClient _apiClient;
  final bool _ownsApiClient;
  SharedPreferences? _prefs;
  bool _prefsUnavailable = false;
  bool _isDisposed = false;

  List<DirectoryPlace> _allPlaces = const [];
  String? _selectedDepartmentCode;
  String? _selectedDepartmentName;
  String? _selectedMunicipalityCode;
  String? _selectedMunicipalityName;
  String? _selectedCity;
  String? _selectedCategory;
  String _searchQuery = '';
  bool _isLoading = false;
  bool _isOfflineCache = false;
  bool _initialized = false;
  String? _statusMessage;

  PlacesDirectoryService({
    EstelaApiClient? apiClient,
    SharedPreferences? prefs,
  }) : _apiClient = apiClient ?? EstelaApiClient(),
       _ownsApiClient = apiClient == null,
       _prefs = prefs;

  bool get isInitialized => _initialized;
  bool get isLoading => _isLoading;
  bool get isOfflineCache => _isOfflineCache;
  String? get statusMessage => _statusMessage;
  String? get selectedDepartmentCode => _selectedDepartmentCode;
  String? get selectedMunicipalityCode => _selectedMunicipalityCode;
  String? get selectedCity => _selectedCity;
  String? get selectedCategory => _selectedCategory;
  String get searchQuery => _searchQuery;

  bool get hasActiveFilters =>
      _selectedDepartmentCode != null ||
      _selectedMunicipalityCode != null ||
      _selectedCity != null ||
      _selectedCategory != null ||
      _searchQuery.trim().isNotEmpty;

  List<DirectoryPlace> get allPlaces =>
      List<DirectoryPlace>.unmodifiable(_allPlaces);

  /// Ciudades únicas presentes en el directorio ordenadas alfabéticamente.
  List<String> get availableCities {
    final set = <String>{};
    for (final place in _allPlaces) {
      final city = place.city?.trim();
      if (city != null && city.isNotEmpty) {
        set.add(city);
      }
    }
    final list = set.toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return List<String>.unmodifiable(list);
  }

  /// Cantidad de negocios por código DIVIPOLA de departamento (para badges en UI).
  Map<String, int> get placeCountByDepartmentCode {
    final counts = <String, int>{};
    for (final place in _allPlaces) {
      final code = _resolvePlaceDepartmentCode(place);
      if (code != null && code.isNotEmpty) {
        counts[code] = (counts[code] ?? 0) + 1;
      }
    }
    return Map<String, int>.unmodifiable(counts);
  }

  /// Cantidad de negocios por código DIVIPOLA de municipio (para badges en UI).
  Map<String, int> get placeCountByMunicipalityCode {
    final counts = <String, int>{};
    for (final place in _allPlaces) {
      final code = _resolvePlaceMunicipalityCode(place);
      if (code != null && code.isNotEmpty) {
        counts[code] = (counts[code] ?? 0) + 1;
      }
    }
    return Map<String, int>.unmodifiable(counts);
  }

  /// Lista filtrada localmente (instantánea incluso sin conexión).
  List<DirectoryPlace> get filteredPlaces {
    final normQuery = _normalize(_searchQuery);
    final normCity = _selectedCity != null ? _normalize(_selectedCity!) : null;
    final normCat = _selectedCategory?.trim().toLowerCase();
    final selectedDeptNameNorm = _selectedDepartmentName != null
        ? _normalize(_selectedDepartmentName!)
        : _fallbackDepartmentNameNorm(_selectedDepartmentCode);
    final selectedMuniNameNorm = _selectedMunicipalityName != null
        ? _normalize(_selectedMunicipalityName!)
        : _fallbackMunicipalityNameNorm(_selectedMunicipalityCode);

    return _allPlaces.where((place) {
      if (_selectedDepartmentCode != null) {
        final placeDeptCode = place.departmentCode?.trim();
        if (placeDeptCode != null && placeDeptCode.isNotEmpty) {
          if (placeDeptCode != _selectedDepartmentCode) return false;
        } else {
          final resolved = _resolvePlaceDepartmentCode(place);
          if (resolved != null) {
            if (resolved != _selectedDepartmentCode) return false;
          } else if (selectedDeptNameNorm != null) {
            final placeDeptNorm = _normalize(place.department ?? '');
            final placeCityNorm = _normalize(place.city ?? '');
            final matchesBogota =
                _selectedDepartmentCode == '11' &&
                placeCityNorm.contains('bogota');
            if (!matchesBogota &&
                (placeDeptNorm.isEmpty ||
                    (!placeDeptNorm.contains(selectedDeptNameNorm) &&
                        !selectedDeptNameNorm.contains(placeDeptNorm)))) {
              return false;
            }
          } else {
            return false;
          }
        }
      }

      if (_selectedMunicipalityCode != null) {
        final placeMuniCode = place.municipalityCode?.trim();
        if (placeMuniCode != null && placeMuniCode.isNotEmpty) {
          if (placeMuniCode != _selectedMunicipalityCode) return false;
        } else {
          final resolved = _resolvePlaceMunicipalityCode(place);
          if (resolved != null) {
            if (resolved != _selectedMunicipalityCode) return false;
          } else if (selectedMuniNameNorm != null) {
            final placeCityNorm = _normalize(place.city ?? '');
            if (placeCityNorm.isEmpty ||
                (!placeCityNorm.contains(selectedMuniNameNorm) &&
                    !selectedMuniNameNorm.contains(placeCityNorm))) {
              return false;
            }
          } else {
            return false;
          }
        }
      }

      if (normCity != null && normCity.isNotEmpty) {
        final placeCity = _normalize(place.city ?? '');
        if (!placeCity.contains(normCity)) return false;
      }

      if (normCat != null && normCat.isNotEmpty) {
        if (place.category.toLowerCase() != normCat) return false;
      }

      if (normQuery.isNotEmpty) {
        final haystack = _normalize(
          '${place.name} ${place.description ?? ''} ${place.city ?? ''} '
          '${place.department ?? ''} ${place.address ?? ''} '
          '${place.benefitSummary ?? ''} ${place.category}',
        );
        if (!haystack.contains(normQuery)) return false;
      }

      return true;
    }).toList(growable: false);
  }

  Future<SharedPreferences?> _resolvePrefs() async {
    if (_prefs != null) return _prefs;
    if (_prefsUnavailable) return null;
    try {
      _prefs = await SharedPreferences.getInstance();
      return _prefs;
    } catch (_) {
      _prefsUnavailable = true;
      return null;
    }
  }

  /// Carga primero el caché local de `SharedPreferences` y luego intenta actualizar
  /// desde `GET /api/places`.
  Future<void> initialize({bool refreshFromNetwork = true}) async {
    if (_isDisposed) return;

    await _loadCache();
    _initialized = true;
    _safeNotifyListeners();

    if (refreshFromNetwork && !_isDisposed) {
      await refresh();
    }
  }

  /// Descarga el directorio actualizado desde `GET /api/places` y actualiza el caché offline.
  Future<bool> refresh() async {
    if (_isDisposed) return false;

    _isLoading = true;
    _statusMessage = null;
    _safeNotifyListeners();

    final response = await _apiClient.fetchPlaces(limit: 200);
    if (_isDisposed) return false;

    _isLoading = false;
    if (response != null && response.ok) {
      _allPlaces = response.places;
      _isOfflineCache = false;
      _statusMessage = null;
      await _saveCache(response.places);
      _safeNotifyListeners();
      return true;
    }

    if (_allPlaces.isNotEmpty) {
      _isOfflineCache = true;
      _statusMessage = 'Sin conexión · Mostrando directorio guardado localmente.';
    } else {
      _isOfflineCache = false;
      _statusMessage =
          'No fue posible cargar el directorio. Verifica tu conexión e intenta nuevamente.';
    }
    _safeNotifyListeners();
    return false;
  }

  /// Filtra por código DIVIPOLA de departamento y reinicia el municipio seleccionado
  /// para mantener consistencia en la cascada Departamento → Municipio.
  void setDepartmentFilter(String? departmentCode, {String? departmentName}) {
    final clean = departmentCode?.trim();
    final next = (clean == null || clean.isEmpty) ? null : clean;
    final cleanName = departmentName?.trim();
    final nextName = (next == null || cleanName == null || cleanName.isEmpty)
        ? null
        : cleanName;

    if (_selectedDepartmentCode == next &&
        _selectedDepartmentName == nextName &&
        _selectedMunicipalityCode == null &&
        _selectedCity == null) {
      return;
    }

    _selectedDepartmentCode = next;
    _selectedDepartmentName = nextName;
    _selectedMunicipalityCode = null;
    _selectedMunicipalityName = null;
    _selectedCity = null;
    _safeNotifyListeners();
  }

  /// Filtra por código DIVIPOLA de municipio (opcionalmente sincronizando también
  /// su departamento padre).
  void setMunicipalityFilter(
    String? municipalityCode, {
    String? municipalityName,
    String? departmentCode,
    String? departmentName,
  }) {
    final clean = municipalityCode?.trim();
    final next = (clean == null || clean.isEmpty) ? null : clean;
    final cleanMuniName = municipalityName?.trim();
    final nextMuniName =
        (next == null || cleanMuniName == null || cleanMuniName.isEmpty)
        ? null
        : cleanMuniName;

    var nextDeptCode = _selectedDepartmentCode;
    var nextDeptName = _selectedDepartmentName;
    if (next != null &&
        departmentCode != null &&
        departmentCode.trim().isNotEmpty) {
      nextDeptCode = departmentCode.trim();
      if (departmentName != null && departmentName.trim().isNotEmpty) {
        nextDeptName = departmentName.trim();
      }
    }

    if (_selectedMunicipalityCode == next &&
        _selectedMunicipalityName == nextMuniName &&
        _selectedDepartmentCode == nextDeptCode &&
        _selectedCity == null) {
      return;
    }

    _selectedMunicipalityCode = next;
    _selectedMunicipalityName = nextMuniName;
    _selectedDepartmentCode = nextDeptCode;
    _selectedDepartmentName = nextDeptName;
    _selectedCity = null;
    _safeNotifyListeners();
  }

  /// Filtro retrocompatible por nombre de ciudad.
  void setCityFilter(String? city) {
    final clean = city?.trim();
    final next = (clean == null || clean.isEmpty) ? null : clean;
    if (_selectedCity == next && _selectedMunicipalityCode == null) return;
    _selectedCity = next;
    _selectedMunicipalityCode = null;
    _selectedMunicipalityName = null;
    _safeNotifyListeners();
  }

  void setCategoryFilter(String? category) {
    final clean = category?.trim().toLowerCase();
    final next = (clean == null || clean.isEmpty) ? null : clean;
    if (_selectedCategory == next) return;
    _selectedCategory = next;
    _safeNotifyListeners();
  }

  void setSearchQuery(String query) {
    if (_searchQuery == query) return;
    _searchQuery = query;
    _safeNotifyListeners();
  }

  void clearFilters() {
    _selectedDepartmentCode = null;
    _selectedDepartmentName = null;
    _selectedMunicipalityCode = null;
    _selectedMunicipalityName = null;
    _selectedCity = null;
    _selectedCategory = null;
    _searchQuery = '';
    _safeNotifyListeners();
  }

  String? _resolvePlaceDepartmentCode(DirectoryPlace place) {
    final explicit = place.departmentCode?.trim();
    if (explicit != null && explicit.isNotEmpty) return explicit;
    final deptNorm = _normalize(place.department ?? '');
    if (deptNorm.isNotEmpty) {
      for (final d in DivipolaService.fallbackDepartments) {
        final dn = _normalize(d.name);
        if (dn == deptNorm || dn.contains(deptNorm) || deptNorm.contains(dn)) {
          return d.code;
        }
      }
    }
    final cityNorm = _normalize(place.city ?? '');
    if (cityNorm.contains('bogota')) return '11';
    return null;
  }

  String? _resolvePlaceMunicipalityCode(DirectoryPlace place) {
    final explicit = place.municipalityCode?.trim();
    if (explicit != null && explicit.isNotEmpty) return explicit;
    final cityNorm = _normalize(place.city ?? '');
    if (cityNorm.isEmpty) return null;
    final deptCode = _resolvePlaceDepartmentCode(place);
    for (final m in DivipolaService.fallbackMunicipalities) {
      if (deptCode != null && m.departmentCode != deptCode) continue;
      final mn = _normalize(m.name);
      if (mn == cityNorm || mn.contains(cityNorm) || cityNorm.contains(mn)) {
        return m.code;
      }
    }
    return null;
  }

  String? _fallbackDepartmentNameNorm(String? code) {
    if (code == null) return null;
    for (final d in DivipolaService.fallbackDepartments) {
      if (d.code == code) return _normalize(d.name);
    }
    return null;
  }

  String? _fallbackMunicipalityNameNorm(String? code) {
    if (code == null) return null;
    for (final m in DivipolaService.fallbackMunicipalities) {
      if (m.code == code) return _normalize(m.name);
    }
    return null;
  }

  Future<void> _loadCache() async {
    final prefs = await _resolvePrefs();
    if (prefs == null) return;

    final raw = prefs.getString(cacheStorageKey);
    if (raw == null || raw.trim().isEmpty) return;

    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        final loaded = decoded
            .whereType<Map>()
            .map((e) => DirectoryPlace.fromJson(Map<String, dynamic>.from(e)))
            .toList(growable: false);
        if (loaded.isNotEmpty) {
          _allPlaces = loaded;
          _isOfflineCache = true;
        }
      }
    } catch (_) {}
  }

  Future<void> _saveCache(List<DirectoryPlace> places) async {
    final prefs = await _resolvePrefs();
    if (prefs == null) return;
    try {
      final serialized = jsonEncode(places.map((p) => p.toJson()).toList());
      await prefs.setString(cacheStorageKey, serialized);
    } catch (_) {}
  }

  static String _normalize(String input) {
    return DivipolaService.normalizeText(input);
  }

  void _safeNotifyListeners() {
    if (!_isDisposed) notifyListeners();
  }

  @override
  void dispose() {
    if (_isDisposed) return;
    _isDisposed = true;
    if (_ownsApiClient) {
      _apiClient.dispose();
    }
    super.dispose();
  }
}
