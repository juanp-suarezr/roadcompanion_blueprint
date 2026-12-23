import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../../core/network/estela_api_client.dart';

/// Servicio local-first para gestionar el catálogo de marcas de motocicleta.
///
/// Carga siempre primero una lista semilla (22 marcas tradicionales) mezclada con
/// el caché persistido en `SharedPreferences`, refresca desde `GET /api/brands`
/// en segundo plano cuando hay internet y permite registrar marcas nuevas ("Otra marca...")
/// localmente + en la nube (`POST /api/brands`).
class MotorcycleBrandsService extends ChangeNotifier {
  static const String cacheStorageKey = 'estela_motorcycle_brands_cache_v1';

  static const List<String> defaultSeedBrands = [
    'Royal Enfield',
    'Yamaha',
    'Honda',
    'Suzuki',
    'Kawasaki',
    'KTM',
    'Auteco',
    'Bajaj',
    'TVS',
    'AKT',
    'Victory',
    'Hero',
    'Harley-Davidson',
    'BMW Motorrad',
    'Ducati',
    'Triumph',
    'Benelli',
    'CFMOTO',
    'Husqvarna',
    'Aprilia',
    'Vespa',
    'Kymco',
  ];

  static MotorcycleBrandsService? _instance;

  static MotorcycleBrandsService get instance =>
      _instance ??= MotorcycleBrandsService();

  @visibleForTesting
  static void setMockInstance(MotorcycleBrandsService? mock) {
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
  bool _initialized = false;
  bool _isLoading = false;

  List<MotorcycleBrand> _brands = _buildSeedList();

  MotorcycleBrandsService({
    EstelaApiClient? apiClient,
    SharedPreferences? prefs,
  }) : _apiClient = apiClient ?? EstelaApiClient(),
       _ownsApiClient = apiClient == null,
       _prefs = prefs;

  bool get isInitialized => _initialized;
  bool get isLoading => _isLoading;

  /// Lista completa ordenada de marcas disponibles (semilla + caché + servidor).
  List<MotorcycleBrand> get brands => List<MotorcycleBrand>.unmodifiable(_brands);

  /// Nombres ordenados listos para poblar un `DropdownButtonFormField`.
  List<String> get brandNames =>
      _brands.map((b) => b.name).toList(growable: false);

  /// Busca una coincidencia insensible a mayúsculas/tildes en el catálogo actual.
  String? matchExistingBrandName(String? rawName) {
    final targetSlug = slugify(rawName ?? '');
    if (targetSlug.isEmpty) return null;
    for (final brand in _brands) {
      if (brand.slug == targetSlug || slugify(brand.name) == targetSlug) {
        return brand.name;
      }
    }
    return null;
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

  /// Carga marcas desde caché local (fusionadas con la semilla) y opcionalmente
  /// refresca desde `GET /api/brands`.
  Future<void> initialize({bool refreshFromNetwork = true}) async {
    if (_isDisposed) return;

    await _loadCache();
    _initialized = true;
    _safeNotifyListeners();

    if (refreshFromNetwork && !_isDisposed) {
      await refresh();
    }
  }

  /// Refresca el catálogo desde `GET /api/brands` conservando marcas locales existentes.
  Future<bool> refresh() async {
    if (_isDisposed) return false;
    _isLoading = true;
    _safeNotifyListeners();

    final remote = await _apiClient.fetchBrands();
    if (_isDisposed) return false;

    _isLoading = false;
    if (remote != null && remote.isNotEmpty) {
      _brands = _mergeBrands([..._brands, ...remote]);
      await _saveCache(_brands);
      _safeNotifyListeners();
      return true;
    }

    _safeNotifyListeners();
    return false;
  }

  /// Registra una marca nueva: la guarda inmediatamente en caché local (local-first)
  /// y la envía de forma idempotente a `POST /api/brands`.
  Future<String> registerCustomBrand(String rawName) async {
    final normalized = normalizeBrandName(rawName);
    final slug = slugify(normalized);
    if (normalized.length < 2 || slug.isEmpty) {
      return rawName.trim();
    }

    // 1. Persistencia local inmediata para funcionar sin internet
    final existing = matchExistingBrandName(normalized);
    var resolvedName = existing ?? normalized;
    if (existing == null) {
      _brands = _mergeBrands([
        ..._brands,
        MotorcycleBrand(name: normalized, slug: slug, isVerified: false),
      ]);
      await _saveCache(_brands);
      _safeNotifyListeners();
    }

    // 2. Sincronización remota tolerante a fallos (POST /api/brands)
    final created = await _apiClient.createBrand(resolvedName);
    if (!_isDisposed && created != null && created.name.isNotEmpty) {
      resolvedName = created.name;
      _brands = _mergeBrands([..._brands, created]);
      await _saveCache(_brands);
      _safeNotifyListeners();
    }

    return resolvedName;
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
            .map((e) => MotorcycleBrand.fromJson(Map<String, dynamic>.from(e)))
            .where((b) => b.name.isNotEmpty)
            .toList(growable: false);
        if (loaded.isNotEmpty) {
          _brands = _mergeBrands([..._buildSeedList(), ...loaded]);
        }
      }
    } catch (_) {}
  }

  Future<void> _saveCache(List<MotorcycleBrand> items) async {
    final prefs = await _resolvePrefs();
    if (prefs == null) return;
    try {
      await prefs.setString(
        cacheStorageKey,
        jsonEncode(items.map((b) => b.toJson()).toList()),
      );
    } catch (_) {}
  }

  static List<MotorcycleBrand> _buildSeedList() {
    return _mergeBrands(
      defaultSeedBrands
          .map(
            (name) => MotorcycleBrand(
              name: name,
              slug: slugify(name),
              isVerified: true,
            ),
          )
          .toList(growable: false),
    );
  }

  static List<MotorcycleBrand> _mergeBrands(List<MotorcycleBrand> input) {
    final bySlug = <String, MotorcycleBrand>{};
    for (final item in input) {
      final cleanName = item.name.trim();
      if (cleanName.isEmpty) continue;
      final slug = item.slug.trim().isNotEmpty
          ? item.slug.trim().toLowerCase()
          : slugify(cleanName);
      if (slug.isEmpty) continue;

      final current = bySlug[slug];
      if (current == null ||
          (item.isVerified && !current.isVerified) ||
          (item.id > 0 && current.id == 0)) {
        bySlug[slug] = MotorcycleBrand(
          id: item.id > 0 ? item.id : (current?.id ?? 0),
          name: cleanName,
          slug: slug,
          isVerified: item.isVerified || (current?.isVerified ?? false),
        );
      }
    }

    final merged = bySlug.values.toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return List<MotorcycleBrand>.unmodifiable(merged);
  }

  static String normalizeBrandName(String raw) {
    final collapsed = raw.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (collapsed.isEmpty) return '';
    final acronymRegex = RegExp(r'^[A-Z0-9]{2,6}$');
    final words = collapsed.split(' ');
    final formatted = words.map((word) {
      if (acronymRegex.hasMatch(word)) return word;
      return word
          .split('-')
          .map((part) {
            if (part.isEmpty) return '';
            if (acronymRegex.hasMatch(part)) return part;
            final lower = part.toLowerCase();
            return '${lower[0].toUpperCase()}${lower.substring(1)}';
          })
          .join('-');
    });
    return formatted.join(' ');
  }

  static String slugify(String raw) {
    final lower = raw
        .trim()
        .toLowerCase()
        .replaceAll('á', 'a')
        .replaceAll('é', 'e')
        .replaceAll('í', 'i')
        .replaceAll('ó', 'o')
        .replaceAll('ú', 'u')
        .replaceAll('ü', 'u')
        .replaceAll('ñ', 'n');
    final slug = lower.replaceAll(RegExp(r'[^a-z0-9]+'), '-');
    return slug.replaceAll(RegExp(r'^-+|-+$'), '');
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
