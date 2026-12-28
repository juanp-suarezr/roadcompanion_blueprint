import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'tripper_alert_event.dart';
import 'tripper_display_arbiter.dart';

/// Canal nativo dedicado y aislado para recibir eventos de llamadas entrantes
/// y mensajes prioritarios desde `TripperAlertNotificationObserver.kt`,
/// sin interferir con `es.estela/navigation_notifications`.
class TripperAlertChannels {
  static const MethodChannel _controlChannel = MethodChannel(
    'es.estela/bridge_controls',
  );
  static const EventChannel _alertsEventChannel = EventChannel(
    'es.estela/tripper_alerts',
  );

  static TripperAlertChannels? _instance;
  static TripperAlertChannels get instance =>
      _instance ??= TripperAlertChannels();

  final TripperDisplayArbiter _arbiter;
  StreamSubscription<dynamic>? _subscription;
  bool _isListening = false;

  TripperAlertChannels({TripperDisplayArbiter? arbiter})
    : _arbiter = arbiter ?? TripperDisplayArbiter.instance;

  bool get isListening => _isListening;

  bool get _isIos => !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  /// Consulta el respaldo nativo persistido en Android (`getTripperAlertsEnabled`)
  /// en solo lectura. Retorna `null` si nunca se guardó, en iOS o sin canal nativo.
  Future<bool?> readNativeEnabledFallback() async {
    if (_isIos) return null;
    try {
      return await _controlChannel.invokeMethod<bool>(
        'getTripperAlertsEnabled',
      );
    } catch (_) {
      return null;
    }
  }

  /// Sincroniza el Feature Flag en el lado nativo Android y activa/desactiva
  /// la suscripción al `EventChannel` de alertas.
  Future<void> setEnabled(bool enabled) async {
    await _arbiter.setEnabled(enabled);
    if (_isIos) {
      // En iOS no existe NotificationListenerService; evitar suscribir canal Android.
      _stopListening();
      return;
    }

    try {
      await _controlChannel.invokeMethod<bool>('setTripperAlertsEnabled', {
        'enabled': enabled,
      });
    } catch (_) {
      // Tolerar ausencia de canal nativo (tests / otras plataformas)
    }

    if (enabled) {
      _startListening();
    } else {
      _stopListening();
    }
  }

  void _startListening() {
    if (_isListening) return;
    _isListening = true;
    try {
      _subscription?.cancel();
      _subscription = _alertsEventChannel.receiveBroadcastStream().listen(
        _handleRawNativePayload,
        onError: (_) {
          // Fallo gracioso si el permiso de notificaciones no está concedido
        },
        cancelOnError: false,
      );
    } catch (_) {
      _isListening = false;
    }
  }

  void _stopListening() {
    _isListening = false;
    _subscription?.cancel();
    _subscription = null;
  }

  void _handleRawNativePayload(dynamic raw) {
    try {
      if (raw is! Map) return;
      final map = Map<String, dynamic>.from(raw);
      final type = TripperAlertType.fromWireName(map['alertType']?.toString());
      if (type == null) return;

      final id =
          (map['id']?.toString().trim().isNotEmpty ?? false)
              ? map['id'].toString().trim()
              : '${type.name}_${DateTime.now().millisecondsSinceEpoch}';
      final isCleared = map['isCleared'] == true;
      final source = map['packageName']?.toString();

      final event = TripperAlertEvent(
        type: type,
        id: id,
        isCleared: isCleared,
        source: source,
      );
      unawaited(_arbiter.handleAlert(event));
    } catch (_) {
      // Nunca propagar errores desde notificaciones externas
    }
  }

  void dispose() {
    _stopListening();
  }
}
