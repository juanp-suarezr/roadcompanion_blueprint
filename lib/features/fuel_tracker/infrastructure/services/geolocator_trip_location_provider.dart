import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';

import '../../domain/services/trip_distance_tracker.dart';

/// Implementación real de [TripLocationProvider] sobre `geolocator` para
/// rastreo automático de tramos en primer y segundo plano.
///
/// Usa `AndroidSettings` con `LocationAccuracy.high` (GNSS/GPS real),
/// `distanceFilter: 15` metros, `intervalDuration: 4 s` y
/// `ForegroundNotificationConfig` con `enableWakeLock: true` y `setOngoing: true`
/// en Android para mantener activo `GeolocatorLocationService`
/// (`foregroundServiceType="location"` en `AndroidManifest.xml`) y evitar que
/// Samsung/Android congele el GPS al apagar la pantalla.
class GeolocatorTripLocationProvider
    implements TripLocationProvider, TripCurrentPositionProvider {
  static const Duration defaultAndroidIntervalDuration = Duration(seconds: 4);

  const GeolocatorTripLocationProvider();

  @override
  Future<TripLocationSample?> getCurrentPositionSnapshot({
    Duration timeLimit = const Duration(seconds: 6),
  }) async {
    try {
      final hasAccess = await hasLocationAccess();
      if (!hasAccess) return null;

      Position? pos;
      final isAndroid = !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
      try {
        pos = await Geolocator.getCurrentPosition(
          locationSettings: isAndroid
              ? AndroidSettings(
                  accuracy: LocationAccuracy.high,
                  timeLimit: timeLimit,
                )
              : LocationSettings(
                  accuracy: LocationAccuracy.high,
                  timeLimit: timeLimit,
                ),
        );
      } catch (_) {
        // Si FusedLocationProvider está dormido/estrangulado en segundo plano (ej. Samsung Doze),
        // intentar lectura directa por Android LocationManager (chip GNSS) antes de recurrir a caché.
        if (isAndroid) {
          try {
            pos = await Geolocator.getCurrentPosition(
              locationSettings: AndroidSettings(
                accuracy: LocationAccuracy.high,
                forceLocationManager: true,
                timeLimit: const Duration(seconds: 4),
              ),
            );
          } catch (_) {
            pos = null;
          }
        }
        pos ??= await Geolocator.getLastKnownPosition();
      }
      if (pos == null) return null;
      if (!pos.latitude.isFinite ||
          !pos.longitude.isFinite ||
          pos.latitude < -90.0 ||
          pos.latitude > 90.0 ||
          pos.longitude < -180.0 ||
          pos.longitude > 180.0) {
        return null;
      }
      return TripLocationSample(
        latitude: pos.latitude,
        longitude: pos.longitude,
        accuracyMeters: pos.accuracy.isFinite && pos.accuracy >= 0.0
            ? pos.accuracy
            : 999.0,
        timestamp: pos.timestamp,
      );
    } catch (_) {
      return null;
    }
  }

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
    int distanceFilterMeters = 15,
  }) {
    final LocationSettings settings;
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      settings = AndroidSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: distanceFilterMeters,
        intervalDuration: defaultAndroidIntervalDuration,
        foregroundNotificationConfig: const ForegroundNotificationConfig(
          notificationTitle: 'REstelar · Registrando tramo',
          notificationText: 'Midiendo kilómetros de tu recorrido',
          notificationIcon: AndroidResource(
            name: 'ic_launcher',
            defType: 'mipmap',
          ),
          enableWakeLock: true,
          setOngoing: true,
        ),
      );
    } else if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS) {
      settings = AppleSettings(
        accuracy: LocationAccuracy.high,
        activityType: ActivityType.automotiveNavigation,
        distanceFilter: distanceFilterMeters,
        pauseLocationUpdatesAutomatically: false,
        showBackgroundLocationIndicator: true,
        allowBackgroundLocationUpdates: true,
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
