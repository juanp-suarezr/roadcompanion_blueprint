import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';

import '../../domain/services/trip_distance_tracker.dart';

/// Implementación real de [TripLocationProvider] sobre `geolocator` optimizada
/// para bajo consumo de batería durante el rastreo automático de tramos.
///
/// Usa `LocationAccuracy.medium` (`PRIORITY_BALANCED_POWER_ACCURACY` en Android)
/// y `distanceFilter: 35` metros, reutilizando el `TripperForegroundService` ya
/// activo durante la sesión BLE sin crear notificaciones extra.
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
    int distanceFilterMeters = 35,
  }) {
    final LocationSettings settings;
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      settings = AndroidSettings(
        accuracy: LocationAccuracy.medium,
        distanceFilter: distanceFilterMeters,
      );
    } else {
      settings = LocationSettings(
        accuracy: LocationAccuracy.medium,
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
          // Tolerar errores transitorios del proveedor sin tumbar el tracker
        },
      ),
    );
  }
}
