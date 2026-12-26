import 'dart:async';
import 'dart:convert';

import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;

import '../domain/entities/tripper_connection_state.dart';
import '../domain/services/tripper_ble_service.dart';
import '../infrastructure/services/flutter_blue_plus_tripper_service.dart';
import 'tripper_alert_event.dart';
import 'tripper_alert_mappings.dart';
import 'tripper_display_arbiter.dart';

/// Coordenada ligera para consulta periódica de clima en ruta.
class WeatherLocationFix {
  final double latitude;
  final double longitude;

  const WeatherLocationFix({required this.latitude, required this.longitude});
}

/// Monitor pasivo de clima adverso (lluvia fuerte / tormenta) para el Tripper Pod.
///
/// Características de bajo consumo y resiliencia:
/// - Solo corre cuando el toggle de alertas está activo **y** el Tripper BLE está conectado.
/// - Consulta cada 12 minutos (configurable 10–15 min) usando primero la última
///   ubicación conocida (`getLastKnownPosition`) para no drenar batería.
/// - Si falta permiso de ubicación o no hay red, falla en silencio sin molestar al usuario.
class TripperWeatherAlertMonitor {
  static TripperWeatherAlertMonitor? _instance;
  static TripperWeatherAlertMonitor get instance =>
      _instance ??= TripperWeatherAlertMonitor();

  final TripperDisplayArbiter _arbiter;
  final TripperBleService Function() _bleServiceResolver;
  final Future<WeatherLocationFix?> Function() _locationResolver;
  final http.Client _httpClient;
  final bool _ownsHttpClient;
  final Duration pollInterval;
  final DateTime Function() _clock;

  Timer? _pollTimer;
  StreamSubscription<TripperConnectionState>? _bleStateSub;
  bool _enabled = false;
  bool _isChecking = false;

  TripperWeatherAlertMonitor({
    TripperDisplayArbiter? arbiter,
    TripperBleService? bleService,
    Future<WeatherLocationFix?> Function()? locationResolver,
    http.Client? httpClient,
    this.pollInterval = TripperAlertMappings.defaultWeatherPollInterval,
    DateTime Function()? clock,
  }) : _arbiter = arbiter ?? TripperDisplayArbiter.instance,
       _bleServiceResolver =
           bleService != null
               ? (() => bleService)
               : (() => FlutterBluePlusTripperService()),
       _locationResolver = locationResolver ?? _defaultLocationResolver,
       _httpClient = httpClient ?? http.Client(),
       _ownsHttpClient = httpClient == null,
       _clock = clock ?? DateTime.now;

  bool get isEnabled => _enabled;
  bool get isPolling => _pollTimer != null;

  /// Activa o desactiva el monitor de clima según el Feature Flag de alertas.
  void setEnabled(bool enabled) {
    if (_enabled == enabled) return;
    _enabled = enabled;
    if (!enabled) {
      _stopPolling();
      _bleStateSub?.cancel();
      _bleStateSub = null;
      return;
    }

    try {
      final ble = _bleServiceResolver();
      _bleStateSub?.cancel();
      _bleStateSub = ble.stateStream.listen((state) {
        if (!_enabled) return;
        if (state.isReadyForNavigation) {
          _startPollingIfNeeded();
        } else {
          _stopPolling();
        }
      }, onError: (_) {});

      if (ble.currentState.isReadyForNavigation) {
        _startPollingIfNeeded();
      }
    } catch (_) {
      // Tolerar ausencia de BLE en entornos de prueba
    }
  }

  void _startPollingIfNeeded() {
    if (_pollTimer != null) return;
    // Primera comprobación diferida brevemente para no competir con el handshake BLE
    _pollTimer = Timer.periodic(pollInterval, (_) {
      unawaited(checkWeatherNow());
    });
    Future<void>.delayed(const Duration(seconds: 8), () {
      if (_enabled && _pollTimer != null) {
        unawaited(checkWeatherNow());
      }
    });
  }

  void _stopPolling() {
    _pollTimer?.cancel();
    _pollTimer = null;
  }

  /// Ejecuta una consulta puntual de clima y, si detecta lluvia fuerte o tormenta,
  /// entrega un [TripperAlertEvent] al [TripperDisplayArbiter].
  Future<bool> checkWeatherNow() async {
    if (!_enabled || _isChecking) return false;
    final ble = _bleServiceResolver();
    if (!ble.currentState.isReadyForNavigation) return false;

    _isChecking = true;
    try {
      final fix = await _locationResolver();
      if (fix == null) return false;

      final uri = Uri.https('api.open-meteo.com', '/v1/forecast', {
        'latitude': fix.latitude.toStringAsFixed(4),
        'longitude': fix.longitude.toStringAsFixed(4),
        'current': 'weather_code,precipitation_probability',
        'timezone': 'auto',
      });

      final response = await _httpClient
          .get(uri)
          .timeout(const Duration(seconds: 4));
      if (response.statusCode != 200) return false;

      final decoded = jsonDecode(response.body);
      if (decoded is! Map<String, dynamic>) return false;
      final current = decoded['current'];
      if (current is! Map) return false;

      final weatherCode = (current['weather_code'] as num?)?.toInt() ?? 0;
      final precipProb =
          (current['precipitation_probability'] as num?)?.toInt() ?? 0;

      if (!isSevereWeatherCondition(
        wmoWeatherCode: weatherCode,
        precipitationProbability: precipProb,
      )) {
        return false;
      }

      // Celda aproximada de ~5 km + bloque horario de 2 horas para mostrar una sola vez por evento/zona
      final latCell = (fix.latitude * 20).round();
      final lonCell = (fix.longitude * 20).round();
      final now = _clock().toUtc();
      final timeBucket = now.millisecondsSinceEpoch ~/ (2 * 3600 * 1000);
      final zoneKey = 'w_${latCell}_${lonCell}_$timeBucket';

      return await _arbiter.handleAlert(
        TripperAlertEvent(
          type: TripperAlertType.severeWeather,
          id: 'weather_$zoneKey',
          zoneKey: zoneKey,
          source: 'open-meteo',
          createdAt: _clock(),
        ),
      );
    } catch (_) {
      return false;
    } finally {
      _isChecking = false;
    }
  }

  /// Evalúa códigos WMO oficiales de Open-Meteo:
  /// - 61..67: lluvia moderada/fuerte/helada
  /// - 80..82: chubascos / aguaceros
  /// - 95..99: tormenta eléctrica / granizo
  /// - o probabilidad de precipitación >= 80 %
  static bool isSevereWeatherCondition({
    required int wmoWeatherCode,
    int precipitationProbability = 0,
  }) {
    final severeCode =
        (wmoWeatherCode >= 61 && wmoWeatherCode <= 67) ||
        (wmoWeatherCode >= 80 && wmoWeatherCode <= 82) ||
        (wmoWeatherCode >= 95 && wmoWeatherCode <= 99);
    return severeCode || precipitationProbability >= 80;
  }

  static Future<WeatherLocationFix?> _defaultLocationResolver() async {
    try {
      final permission = await Geolocator.checkPermission();
      final granted =
          permission == LocationPermission.always ||
          permission == LocationPermission.whileInUse;
      if (!granted) return null;

      final last = await Geolocator.getLastKnownPosition();
      if (last != null) {
        return WeatherLocationFix(
          latitude: last.latitude,
          longitude: last.longitude,
        );
      }

      final current = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.low,
          timeLimit: Duration(seconds: 5),
        ),
      );
      return WeatherLocationFix(
        latitude: current.latitude,
        longitude: current.longitude,
      );
    } catch (_) {
      return null;
    }
  }

  void dispose() {
    _stopPolling();
    _bleStateSub?.cancel();
    _bleStateSub = null;
    if (_ownsHttpClient) {
      _httpClient.close();
    }
  }
}
