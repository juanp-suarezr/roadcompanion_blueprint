import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../../core/network/estela_api_client.dart';

/// Definición visual de una categoría del Directorio Motero / Aliados.
class DirectoryCategoryOption {
  final String? key;
  final String label;

  const DirectoryCategoryOption({required this.key, required this.label});
}

/// Servicio local-first para consultar, filtrar y cachear en `SharedPreferences`
/// el Directorio Motero / Aliados (`GET /api/places`).
class PlacesDirectoryService extends ChangeNotifier {
  static const String cacheStorageKey = 'estela_places_directory_cache_v1';

  /// Categorías visibles en el filtro (incluye `grua` aunque aún no tenga registros).
  static const List<DirectoryCategoryOption> categoryOptions = [
    DirectoryCategoryOption(key: null, label: 'Todos'),
    DirectoryCategoryOption(key: 'taller', label: 'Talleres'),
    DirectoryCategoryOption(key: 'repuestos', label: 'Repuestos'),
    DirectoryCategoryOption(key: 'lubricantes', label: 'Lubricantes'),
    DirectoryCategoryOption(key: 'lavadero', label: 'Lavadero'),
    DirectoryCategoryOption(key: 'grua', label: 'Grúa'),
    DirectoryCategoryOption(key: 'hotel', label: 'Hoteles'),
    DirectoryCategoryOption(key: 'restaurante', label: 'Restaurantes'),
    DirectoryCategoryOption(key: 'app_servicios', label: 'Servicios'),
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
  String? get selectedCity => _selectedCity;
  String? get selectedCategory => _selectedCategory;
  String get searchQuery => _searchQuery;

  List<DirectoryPlace> get allPlaces => List<DirectoryPlace>.unmodifiable(_allPlaces);

  /// Ciudades únicas presentes en el directorio ordenadas alfabéticamente.
  List<String> get availableCities {
    final set = <String>{};
    for (final place in _allPlaces) {
      final city = place.city?.trim();
      if (city != null && city.isNotEmpty) {
        set.add(city);
      }
    }
    final list = set.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return List<String>.unmodifiable(list);
  }

  /// Lista filtrada localmente (instantánea incluso sin conexión).
  List<DirectoryPlace> get filteredPlaces {
    final normQuery = _normalize(_searchQuery);
    final normCity = _selectedCity != null ? _normalize(_selectedCity!) : null;
    final normCat = _selectedCategory?.trim().toLowerCase();

    return _allPlaces.where((place) {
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

  void setCityFilter(String? city) {
    final clean = city?.trim();
    final next = (clean == null || clean.isEmpty) ? null : clean;
    if (_selectedCity == next) return;
    _selectedCity = next;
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
    _selectedCity = null;
    _selectedCategory = null;
    _searchQuery = '';
    _safeNotifyListeners();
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
    return input
        .toLowerCase()
        .trim()
        .replaceAll('á', 'a')
        .replaceAll('é', 'e')
        .replaceAll('í', 'i')
        .replaceAll('ó', 'o')
        .replaceAll('ú', 'u')
        .replaceAll('ü', 'u')
        .replaceAll('ñ', 'n');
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
