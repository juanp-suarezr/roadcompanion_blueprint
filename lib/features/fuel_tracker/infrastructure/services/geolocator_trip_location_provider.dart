import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';

import '../../domain/services/trip_distance_tracker.dart';

/// Implementación real de [TripLocationProvider] sobre `geolocator` para
/// rastreo automático de tramos en primer y segundo plano.
///
/// Usa `LocationAccuracy.high` (GNSS/GPS real), `distanceFilter: 25` metros y
/// `ForegroundNotificationConfig` en Android para iniciar `GeolocatorLocationService`
/// (`foregroundServiceType="location"`) y evitar que Android corte el GPS al usar
/// Maps/Waze en primer plano o al apagar la pantalla.
class GeolocatorTripLocationProvider implements TripLocationProvider {
  const GeolocatorTripLocationProvider();

  @override
  Future<bool> hasLocationAccess() async {
    try {
      final enabled = await Geolocator.isLocationServiceEnabled();
      if (!enabled) return false;
      final permission = await Geolocator.checkPermission();
      return permission == LocationPermission.whileInUse ||
          permission == LocationPermission.always;
    } catch (_) {
      return false;
    }
  }

  @override
  Stream<TripLocationSample> getPositionStream({
    int distanceFilterMeters = 25,
  }) {
    final LocationSettings settings;
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      settings = AndroidSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: distanceFilterMeters,
        intervalDuration: const Duration(seconds: 3),
        foregroundNotificationConfig: const ForegroundNotificationConfig(
          notificationTitle: 'Estela · Registrando tramo',
          notificationText: 'Midiendo kilómetros de tu recorrido',
          notificationIcon: AndroidResource(
            name: 'ic_launcher',
            defType: 'mipmap',
          ),
          enableWakeLock: false,
        ),
      );
    } else {
      settings = LocationSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: distanceFilterMeters,
      );
    }

    return Geolocator.getPositionStream(locationSettings: settings).transform(
      StreamTransformer<Position, TripLocationSample>.fromHandlers(
        handleData: (Position pos, EventSink<TripLocationSample> sink) {
          if (!pos.latitude.isFinite ||
              !pos.longitude.isFinite ||
              pos.latitude < -90.0 ||
              pos.latitude > 90.0 ||
              pos.longitude < -180.0 ||
              pos.longitude > 180.0) {
            return;
          }
          sink.add(
            TripLocationSample(
              latitude: pos.latitude,
              longitude: pos.longitude,
              accuracyMeters: pos.accuracy.isFinite && pos.accuracy >= 0.0
                  ? pos.accuracy
                  : 999.0,
              timestamp: pos.timestamp,
            ),
          );
        },
        handleError: (error, stackTrace, sink) {
          // Propagar el error hacia TripDistanceTracker para registrarlo en diagnóstico
          sink.addError(error, stackTrace);
        },
      ),
    );
  }
}
