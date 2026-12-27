import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Servicio ligero para recibir texto o enlaces de ubicación compartidos desde
/// Google Maps, Waze o WhatsApp tanto en arranque en frío (*cold start*) como
/// cuando REstelar está abierta en segundo plano.
class SharedLocationIntentService {
  static const MethodChannel _methodChannel = MethodChannel(
    'es.estela/shared_location_intent',
  );
  static const EventChannel _eventChannel = EventChannel(
    'es.estela/shared_location_events',
  );

  static SharedLocationIntentService? _instance;
  static SharedLocationIntentService get instance =>
      _instance ??= SharedLocationIntentService();

  @visibleForTesting
  static void setMockInstance(SharedLocationIntentService? mock) {
    _instance = mock;
  }

  final StreamController<String> _controller =
      StreamController<String>.broadcast();
  StreamSubscription<dynamic>? _nativeSub;
  bool _started = false;

  /// Flujo reactivo de textos/enlaces recibidos por acción "Compartir".
  Stream<String> get sharedTextStream => _controller.stream;

  /// Inicia la escucha del canal nativo y recupera cualquier texto compartido
  /// que haya lanzado la aplicación en frío (*cold start*).
  Future<void> start() async {
    if (_started) return;
    _started = true;

    try {
      _nativeSub?.cancel();
      _nativeSub = _eventChannel.receiveBroadcastStream().listen(
        (raw) {
          final text = raw?.toString().trim();
          if (text != null && text.isNotEmpty && !_controller.isClosed) {
            _controller.add(text);
          }
        },
        onError: (_) {
          // Tolerar entornos sin canal nativo
        },
        cancelOnError: false,
      );
    } catch (_) {}

    try {
      final initial = await _methodChannel.invokeMethod<String>(
        'consumeInitialSharedText',
      );
      final clean = initial?.trim();
      if (clean != null && clean.isNotEmpty && !_controller.isClosed) {
        _controller.add(clean);
      }
    } catch (_) {
      // Tolerar ausencia de implementación nativa en tests o desktop
    }
  }

  /// Permite inyectar un texto compartido manualmente en pruebas.
  @visibleForTesting
  void emitForTesting(String sharedText) {
    final clean = sharedText.trim();
    if (clean.isNotEmpty && !_controller.isClosed) {
      _controller.add(clean);
    }
  }

  void dispose() {
    _started = false;
    _nativeSub?.cancel();
    _nativeSub = null;
    _controller.close();
  }
}
