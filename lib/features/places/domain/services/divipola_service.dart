import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../../core/network/estela_api_client.dart';

/// Servicio local-first del catálogo oficial DANE DIVIPOLA (departamentos y
/// municipios de Colombia) con caché en `SharedPreferences` y respaldo integrado
/// para operar offline desde el primer inicio.
class DivipolaService extends ChangeNotifier {
  static const String departmentsCacheKey = 'estela_divipola_departments_v1';
  static const String municipalitiesCacheKey =
      'estela_divipola_municipalities_v1';

  /// 33 departamentos / distritos de Colombia (DANE DIVIPOLA).
  static const List<DivipolaDepartment> fallbackDepartments = [
    DivipolaDepartment(code: '91', name: 'Amazonas', slug: 'amazonas'),
    DivipolaDepartment(code: '05', name: 'Antioquia', slug: 'antioquia'),
    DivipolaDepartment(code: '81', name: 'Arauca', slug: 'arauca'),
    DivipolaDepartment(code: '08', name: 'Atlántico', slug: 'atlantico'),
    DivipolaDepartment(code: '11', name: 'Bogotá, D.C.', slug: 'bogota-dc'),
    DivipolaDepartment(code: '13', name: 'Bolívar', slug: 'bolivar'),
    DivipolaDepartment(code: '15', name: 'Boyacá', slug: 'boyaca'),
    DivipolaDepartment(code: '17', name: 'Caldas', slug: 'caldas'),
    DivipolaDepartment(code: '18', name: 'Caquetá', slug: 'caqueta'),
    DivipolaDepartment(code: '85', name: 'Casanare', slug: 'casanare'),
    DivipolaDepartment(code: '19', name: 'Cauca', slug: 'cauca'),
    DivipolaDepartment(code: '20', name: 'Cesar', slug: 'cesar'),
    DivipolaDepartment(code: '27', name: 'Chocó', slug: 'choco'),
    DivipolaDepartment(code: '23', name: 'Córdoba', slug: 'cordoba'),
    DivipolaDepartment(code: '25', name: 'Cundinamarca', slug: 'cundinamarca'),
    DivipolaDepartment(code: '94', name: 'Guainía', slug: 'guainia'),
    DivipolaDepartment(code: '95', name: 'Guaviare', slug: 'guaviare'),
    DivipolaDepartment(code: '41', name: 'Huila', slug: 'huila'),
    DivipolaDepartment(code: '44', name: 'La Guajira', slug: 'la-guajira'),
    DivipolaDepartment(code: '47', name: 'Magdalena', slug: 'magdalena'),
    DivipolaDepartment(code: '50', name: 'Meta', slug: 'meta'),
    DivipolaDepartment(code: '52', name: 'Nariño', slug: 'narino'),
    DivipolaDepartment(
      code: '54',
      name: 'Norte de Santander',
      slug: 'norte-de-santander',
    ),
    DivipolaDepartment(code: '86', name: 'Putumayo', slug: 'putumayo'),
    DivipolaDepartment(code: '63', name: 'Quindío', slug: 'quindio'),
    DivipolaDepartment(code: '66', name: 'Risaralda', slug: 'risaralda'),
    DivipolaDepartment(
      code: '88',
      name: 'San Andrés y Providencia',
      slug: 'san-andres-y-providencia',
    ),
    DivipolaDepartment(code: '68', name: 'Santander', slug: 'santander'),
    DivipolaDepartment(code: '70', name: 'Sucre', slug: 'sucre'),
    DivipolaDepartment(code: '73', name: 'Tolima', slug: 'tolima'),
    DivipolaDepartment(
      code: '76',
      name: 'Valle del Cauca',
      slug: 'valle-del-cauca',
    ),
    DivipolaDepartment(code: '97', name: 'Vaupés', slug: 'vaupes'),
    DivipolaDepartment(code: '99', name: 'Vichada', slug: 'vichada'),
  ];

  /// Municipios semilla (capitales, corredores moteros y los 11 municipios del
  /// directorio Entremoteros) para respaldo offline inmediato.
  static const List<DivipolaMunicipality> fallbackMunicipalities = [
    DivipolaMunicipality(
      code: '05001',
      departmentCode: '05',
      name: 'Medellín',
      slug: 'medellin',
    ),
    DivipolaMunicipality(
      code: '05088',
      departmentCode: '05',
      name: 'Bello',
      slug: 'bello',
    ),
    DivipolaMunicipality(
      code: '05266',
      departmentCode: '05',
      name: 'Envigado',
      slug: 'envigado',
    ),
    DivipolaMunicipality(
      code: '05360',
      departmentCode: '05',
      name: 'Itagüí',
      slug: 'itagui',
    ),
    DivipolaMunicipality(
      code: '05615',
      departmentCode: '05',
      name: 'Rionegro',
      slug: 'rionegro',
    ),
    DivipolaMunicipality(
      code: '05631',
      departmentCode: '05',
      name: 'Sabaneta',
      slug: 'sabaneta',
    ),
    DivipolaMunicipality(
      code: '08001',
      departmentCode: '08',
      name: 'Barranquilla',
      slug: 'barranquilla',
    ),
    DivipolaMunicipality(
      code: '11001',
      departmentCode: '11',
      name: 'Bogotá, D.C.',
      slug: 'bogota-dc',
    ),
    DivipolaMunicipality(
      code: '13001',
      departmentCode: '13',
      name: 'Cartagena de Indias',
      slug: 'cartagena-de-indias',
    ),
    DivipolaMunicipality(
      code: '15001',
      departmentCode: '15',
      name: 'Tunja',
      slug: 'tunja',
    ),
    DivipolaMunicipality(
      code: '15238',
      departmentCode: '15',
      name: 'Duitama',
      slug: 'duitama',
    ),
    DivipolaMunicipality(
      code: '15407',
      departmentCode: '15',
      name: 'Villa de Leyva',
      slug: 'villa-de-leyva',
    ),
    DivipolaMunicipality(
      code: '15516',
      departmentCode: '15',
      name: 'Paipa',
      slug: 'paipa',
    ),
    DivipolaMunicipality(
      code: '15759',
      departmentCode: '15',
      name: 'Sogamoso',
      slug: 'sogamoso',
    ),
    DivipolaMunicipality(
      code: '17001',
      departmentCode: '17',
      name: 'Manizales',
      slug: 'manizales',
    ),
    DivipolaMunicipality(
      code: '17174',
      departmentCode: '17',
      name: 'Chinchiná',
      slug: 'chinchina',
    ),
    DivipolaMunicipality(
      code: '17380',
      departmentCode: '17',
      name: 'La Dorada',
      slug: 'la-dorada',
    ),
    DivipolaMunicipality(
      code: '18001',
      departmentCode: '18',
      name: 'Florencia',
      slug: 'florencia',
    ),
    DivipolaMunicipality(
      code: '19001',
      departmentCode: '19',
      name: 'Popayán',
      slug: 'popayan',
    ),
    DivipolaMunicipality(
      code: '20001',
      departmentCode: '20',
      name: 'Valledupar',
      slug: 'valledupar',
    ),
    DivipolaMunicipality(
      code: '20011',
      departmentCode: '20',
      name: 'Aguachica',
      slug: 'aguachica',
    ),
    DivipolaMunicipality(
      code: '20710',
      departmentCode: '20',
      name: 'San Alberto',
      slug: 'san-alberto',
    ),
    DivipolaMunicipality(
      code: '23001',
      departmentCode: '23',
      name: 'Montería',
      slug: 'monteria',
    ),
    DivipolaMunicipality(
      code: '25175',
      departmentCode: '25',
      name: 'Chía',
      slug: 'chia',
    ),
    DivipolaMunicipality(
      code: '25290',
      departmentCode: '25',
      name: 'Fusagasugá',
      slug: 'fusagasuga',
    ),
    DivipolaMunicipality(
      code: '25307',
      departmentCode: '25',
      name: 'Girardot',
      slug: 'girardot',
    ),
    DivipolaMunicipality(
      code: '25754',
      departmentCode: '25',
      name: 'Soacha',
      slug: 'soacha',
    ),
    DivipolaMunicipality(
      code: '25899',
      departmentCode: '25',
      name: 'Zipaquirá',
      slug: 'zipaquira',
    ),
    DivipolaMunicipality(
      code: '27001',
      departmentCode: '27',
      name: 'Quibdó',
      slug: 'quibdo',
    ),
    DivipolaMunicipality(
      code: '41001',
      departmentCode: '41',
      name: 'Neiva',
      slug: 'neiva',
    ),
    DivipolaMunicipality(
      code: '41551',
      departmentCode: '41',
      name: 'Pitalito',
      slug: 'pitalito',
    ),
    DivipolaMunicipality(
      code: '44001',
      departmentCode: '44',
      name: 'Riohacha',
      slug: 'riohacha',
    ),
    DivipolaMunicipality(
      code: '47001',
      departmentCode: '47',
      name: 'Santa Marta',
      slug: 'santa-marta',
    ),
    DivipolaMunicipality(
      code: '50001',
      departmentCode: '50',
      name: 'Villavicencio',
      slug: 'villavicencio',
    ),
    DivipolaMunicipality(
      code: '52001',
      departmentCode: '52',
      name: 'Pasto',
      slug: 'pasto',
    ),
    DivipolaMunicipality(
      code: '52356',
      departmentCode: '52',
      name: 'Ipiales',
      slug: 'ipiales',
    ),
    DivipolaMunicipality(
      code: '54001',
      departmentCode: '54',
      name: 'Cúcuta',
      slug: 'cucuta',
    ),
    DivipolaMunicipality(
      code: '63001',
      departmentCode: '63',
      name: 'Armenia',
      slug: 'armenia',
    ),
    DivipolaMunicipality(
      code: '63690',
      departmentCode: '63',
      name: 'Salento',
      slug: 'salento',
    ),
    DivipolaMunicipality(
      code: '66001',
      departmentCode: '66',
      name: 'Pereira',
      slug: 'pereira',
    ),
    DivipolaMunicipality(
      code: '66170',
      departmentCode: '66',
      name: 'Dosquebradas',
      slug: 'dosquebradas',
    ),
    DivipolaMunicipality(
      code: '66682',
      departmentCode: '66',
      name: 'Santa Rosa de Cabal',
      slug: 'santa-rosa-de-cabal',
    ),
    DivipolaMunicipality(
      code: '68001',
      departmentCode: '68',
      name: 'Bucaramanga',
      slug: 'bucaramanga',
    ),
    DivipolaMunicipality(
      code: '68679',
      departmentCode: '68',
      name: 'San Gil',
      slug: 'san-gil',
    ),
    DivipolaMunicipality(
      code: '70001',
      departmentCode: '70',
      name: 'Sincelejo',
      slug: 'sincelejo',
    ),
    DivipolaMunicipality(
      code: '73001',
      departmentCode: '73',
      name: 'Ibagué',
      slug: 'ibague',
    ),
    DivipolaMunicipality(
      code: '73449',
      departmentCode: '73',
      name: 'Melgar',
      slug: 'melgar',
    ),
    DivipolaMunicipality(
      code: '76001',
      departmentCode: '76',
      name: 'Cali',
      slug: 'cali',
    ),
    DivipolaMunicipality(
      code: '76111',
      departmentCode: '76',
      name: 'Guadalajara de Buga',
      slug: 'guadalajara-de-buga',
    ),
    DivipolaMunicipality(
      code: '76520',
      departmentCode: '76',
      name: 'Palmira',
      slug: 'palmira',
    ),
    DivipolaMunicipality(
      code: '76834',
      departmentCode: '76',
      name: 'Tuluá',
      slug: 'tulua',
    ),
    DivipolaMunicipality(
      code: '81001',
      departmentCode: '81',
      name: 'Arauca',
      slug: 'arauca',
    ),
    DivipolaMunicipality(
      code: '85001',
      departmentCode: '85',
      name: 'Yopal',
      slug: 'yopal',
    ),
    DivipolaMunicipality(
      code: '86001',
      departmentCode: '86',
      name: 'Mocoa',
      slug: 'mocoa',
    ),
    DivipolaMunicipality(
      code: '88001',
      departmentCode: '88',
      name: 'San Andrés',
      slug: 'san-andres',
    ),
    DivipolaMunicipality(
      code: '91001',
      departmentCode: '91',
      name: 'Leticia',
      slug: 'leticia',
    ),
    DivipolaMunicipality(
      code: '94001',
      departmentCode: '94',
      name: 'Inírida',
      slug: 'inirida',
    ),
    DivipolaMunicipality(
      code: '95001',
      departmentCode: '95',
      name: 'San José del Guaviare',
      slug: 'san-jose-del-guaviare',
    ),
    DivipolaMunicipality(
      code: '97001',
      departmentCode: '97',
      name: 'Mitú',
      slug: 'mitu',
    ),
    DivipolaMunicipality(
      code: '99001',
      departmentCode: '99',
      name: 'Puerto Carreño',
      slug: 'puerto-carreno',
    ),
  ];

  static DivipolaService? _instance;

  static DivipolaService get instance => _instance ??= DivipolaService();

  @visibleForTesting
  static void setMockInstance(DivipolaService? mock) {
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

  List<DivipolaDepartment> _departments = List<DivipolaDepartment>.unmodifiable(
    fallbackDepartments,
  );
  List<DivipolaMunicipality> _municipalities =
      List<DivipolaMunicipality>.unmodifiable(fallbackMunicipalities);
  bool _initialized = false;
  bool _isLoading = false;
  bool _isOfflineCache = true;

  DivipolaService({
    EstelaApiClient? apiClient,
    SharedPreferences? prefs,
  }) : _apiClient = apiClient ?? EstelaApiClient(),
       _ownsApiClient = apiClient == null,
       _prefs = prefs;

  bool get isInitialized => _initialized;
  bool get isLoading => _isLoading;
  bool get isOfflineCache => _isOfflineCache;

  List<DivipolaDepartment> get departments =>
      List<DivipolaDepartment>.unmodifiable(_departments);

  List<DivipolaMunicipality> get municipalities =>
      List<DivipolaMunicipality>.unmodifiable(_municipalities);

  /// Devuelve los municipios pertenecientes a [departmentCode] ordenados
  /// alfabéticamente. Si [departmentCode] es nulo o vacío, devuelve todos.
  List<DivipolaMunicipality> municipalitiesFor(String? departmentCode) {
    final cleanDept = departmentCode?.trim();
    final filtered = (cleanDept == null || cleanDept.isEmpty)
        ? List<DivipolaMunicipality>.from(_municipalities)
        : _municipalities
              .where((m) => m.departmentCode == cleanDept)
              .toList();
    filtered.sort(
      (a, b) => normalizeText(a.name).compareTo(normalizeText(b.name)),
    );
    return List<DivipolaMunicipality>.unmodifiable(filtered);
  }

  /// Nombre oficial de un departamento por código DIVIPOLA (`05`, `11`, etc.).
  String? departmentNameFor(String? code) {
    final clean = code?.trim();
    if (clean == null || clean.isEmpty) return null;
    for (final d in _departments) {
      if (d.code == clean) return d.name;
    }
    return null;
  }

  /// Nombre oficial de un municipio por código DIVIPOLA (`05001`, `15407`, etc.).
  String? municipalityNameFor(String? code) {
    final clean = code?.trim();
    if (clean == null || clean.isEmpty) return null;
    for (final m in _municipalities) {
      if (m.code == clean) return m.name;
    }
    return null;
  }

  /// Busca el código DIVIPOLA de un departamento por su nombre (retrocompatibilidad).
  String? findDepartmentCodeByName(String? name) {
    final norm = normalizeText(name ?? '');
    if (norm.isEmpty) return null;
    for (final d in _departments) {
      final dn = normalizeText(d.name);
      if (dn == norm || dn.contains(norm) || norm.contains(dn)) {
        return d.code;
      }
    }
    return null;
  }

  /// Busca el código DIVIPOLA de un municipio por su nombre (retrocompatibilidad).
  String? findMunicipalityCodeByName(String? name, {String? departmentCode}) {
    final norm = normalizeText(name ?? '');
    if (norm.isEmpty) return null;
    final pool = (departmentCode != null && departmentCode.trim().isNotEmpty)
        ? _municipalities.where((m) => m.departmentCode == departmentCode.trim())
        : _municipalities;
    for (final m in pool) {
      final mn = normalizeText(m.name);
      if (mn == norm || mn.contains(norm) || norm.contains(mn)) {
        return m.code;
      }
    }
    return null;
  }

  /// Formatea la ubicación legible como `Municipio, Departamento`, evitando
  /// repetición en distritos como `Bogotá, D.C.`.
  String formatLocation({
    String? municipalityCode,
    String? departmentCode,
    String? city,
    String? department,
  }) {
    final muniName =
        municipalityNameFor(municipalityCode) ??
        ((city != null && city.trim().isNotEmpty) ? city.trim() : null);
    final deptName =
        departmentNameFor(departmentCode) ??
        ((department != null && department.trim().isNotEmpty)
            ? department.trim()
            : null);

    if (muniName != null && deptName != null) {
      if (normalizeText(muniName) == normalizeText(deptName) ||
          (normalizeText(muniName).startsWith('bogota') &&
              normalizeText(deptName).startsWith('bogota'))) {
        return muniName;
      }
      return '$muniName, $deptName';
    }
    return muniName ?? deptName ?? '';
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

  /// Carga primero el caché en `SharedPreferences` (respaldado por semilla local)
  /// y luego intenta actualizar desde los endpoints DIVIPOLA.
  Future<void> initialize({
    bool refreshFromNetwork = true,
    bool onlyWithPlaces = false,
  }) async {
    if (_isDisposed) return;

    await _loadCache();
    _initialized = true;
    _safeNotifyListeners();

    if (refreshFromNetwork && !_isDisposed) {
      await refresh(onlyWithPlaces: onlyWithPlaces);
    }
  }

  /// Actualiza departamentos y municipios desde la API y persiste caché offline.
  Future<bool> refresh({bool onlyWithPlaces = false}) async {
    if (_isDisposed) return false;

    _isLoading = true;
    _safeNotifyListeners();

    final results = await Future.wait<dynamic>([
      _apiClient.fetchDepartments(onlyWithPlaces: onlyWithPlaces),
      _apiClient.fetchMunicipalities(onlyWithPlaces: onlyWithPlaces),
    ]);
    if (_isDisposed) return false;

    final remoteDepartments = results[0] as List<DivipolaDepartment>?;
    final remoteMunicipalities = results[1] as List<DivipolaMunicipality>?;
    _isLoading = false;

    var updated = false;
    if (remoteDepartments != null && remoteDepartments.isNotEmpty) {
      final sorted = List<DivipolaDepartment>.from(remoteDepartments)
        ..sort((a, b) => normalizeText(a.name).compareTo(normalizeText(b.name)));
      _departments = List<DivipolaDepartment>.unmodifiable(sorted);
      updated = true;
    }
    if (remoteMunicipalities != null && remoteMunicipalities.isNotEmpty) {
      final sorted = List<DivipolaMunicipality>.from(remoteMunicipalities)
        ..sort((a, b) => normalizeText(a.name).compareTo(normalizeText(b.name)));
      _municipalities = List<DivipolaMunicipality>.unmodifiable(sorted);
      updated = true;
    }

    if (updated) {
      _isOfflineCache = false;
      await _saveCache();
    } else {
      _isOfflineCache = true;
    }

    _safeNotifyListeners();
    return updated;
  }

  Future<void> _loadCache() async {
    final prefs = await _resolvePrefs();
    if (prefs == null) return;

    try {
      final rawDepts = prefs.getString(departmentsCacheKey);
      if (rawDepts != null && rawDepts.trim().isNotEmpty) {
        final decoded = jsonDecode(rawDepts);
        if (decoded is List) {
          final loaded = decoded
              .whereType<Map>()
              .map(
                (e) =>
                    DivipolaDepartment.fromJson(Map<String, dynamic>.from(e)),
              )
              .where((d) => d.code.isNotEmpty && d.name.isNotEmpty)
              .toList();
          if (loaded.isNotEmpty) {
            loaded.sort(
              (a, b) => normalizeText(a.name).compareTo(normalizeText(b.name)),
            );
            _departments = List<DivipolaDepartment>.unmodifiable(loaded);
          }
        }
      }
    } catch (_) {}

    try {
      final rawMunis = prefs.getString(municipalitiesCacheKey);
      if (rawMunis != null && rawMunis.trim().isNotEmpty) {
        final decoded = jsonDecode(rawMunis);
        if (decoded is List) {
          final loaded = decoded
              .whereType<Map>()
              .map(
                (e) => DivipolaMunicipality.fromJson(
                  Map<String, dynamic>.from(e),
                ),
              )
              .where(
                (m) =>
                    m.code.isNotEmpty &&
                    m.departmentCode.isNotEmpty &&
                    m.name.isNotEmpty,
              )
              .toList();
          if (loaded.isNotEmpty) {
            loaded.sort(
              (a, b) => normalizeText(a.name).compareTo(normalizeText(b.name)),
            );
            _municipalities = List<DivipolaMunicipality>.unmodifiable(loaded);
          }
        }
      }
    } catch (_) {}
  }

  Future<void> _saveCache() async {
    final prefs = await _resolvePrefs();
    if (prefs == null) return;
    try {
      await prefs.setString(
        departmentsCacheKey,
        jsonEncode(_departments.map((d) => d.toJson()).toList()),
      );
      await prefs.setString(
        municipalitiesCacheKey,
        jsonEncode(_municipalities.map((m) => m.toJson()).toList()),
      );
    } catch (_) {}
  }

  static String normalizeText(String input) {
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
