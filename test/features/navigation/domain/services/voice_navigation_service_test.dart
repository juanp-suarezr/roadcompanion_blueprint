import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:road_companion/domain/entities/coordinates.dart';
import 'package:road_companion/domain/entities/maneuver.dart';
import 'package:road_companion/domain/entities/maneuver_type.dart';
import 'package:road_companion/features/navigation/infrastructure/services/flutter_tts_voice_navigation_service.dart';

class MockTtsService extends FlutterTtsVoiceNavigationService {
  final List<String> spokenPrompts = [];
  String? _mockLastSpoken;

  MockTtsService() : super();

  @override
  bool get isAvailable => true;

  @override
  String? get lastSpokenText => _mockLastSpoken;

  @override
  Future<void> speak(String text, {bool interrupt = false}) async {
    if (isMuted) return;
    _mockLastSpoken = text;
    spokenPrompts.add(text);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('VoiceNavigationService - Anuncios y Deduplicación', () {
    late MockTtsService voiceService;
    late Maneuver testManeuver;

    setUp(() {
      voiceService = MockTtsService();
      testManeuver = Maneuver(
        instructionText: 'Gira a la derecha en Avenida 30 de Agosto',
        type: ManeuverType.right,
        location: Coordinates(4.8150, -75.6950),
        roadName: 'Avenida 30 de Agosto',
      );
    });

    test(
      'Emite aviso de anticipación a ~450m y no lo duplica si se mantiene en el rango',
      () async {
        await voiceService.processManeuverGuidance(
          maneuverIndex: 1,
          maneuver: testManeuver,
          distanceToManeuverMeters: 450.0,
          currentSpeedKmh: 40.0,
        );

        expect(voiceService.spokenPrompts.length, equals(1));
        expect(
          voiceService.spokenPrompts.first,
          contains('En 450 metros, gira a la derecha en Avenida 30 de Agosto'),
        );

        // Repetir llamada a 440m (mismo rango de anticipación)
        await voiceService.processManeuverGuidance(
          maneuverIndex: 1,
          maneuver: testManeuver,
          distanceToManeuverMeters: 440.0,
          currentSpeedKmh: 40.0,
        );

        // No debe repetirse
        expect(voiceService.spokenPrompts.length, equals(1));
      },
    );

    test(
      'Secuencia progresiva: Anticipación -> Preparación -> Inminente',
      () async {
        // 1. Anticipación
        await voiceService.processManeuverGuidance(
          maneuverIndex: 2,
          maneuver: testManeuver,
          distanceToManeuverMeters: 450.0,
          currentSpeedKmh: 40.0,
        );
        expect(voiceService.spokenPrompts.length, equals(1));

        // 2. Preparación a 180m
        await voiceService.processManeuverGuidance(
          maneuverIndex: 2,
          maneuver: testManeuver,
          distanceToManeuverMeters: 180.0,
          currentSpeedKmh: 40.0,
        );
        expect(voiceService.spokenPrompts.length, equals(2));
        expect(voiceService.spokenPrompts.last, contains('En 180 metros'));

        // 3. Inminente a 25m
        await voiceService.processManeuverGuidance(
          maneuverIndex: 2,
          maneuver: testManeuver,
          distanceToManeuverMeters: 25.0,
          currentSpeedKmh: 40.0,
        );
        expect(voiceService.spokenPrompts.length, equals(3));
        expect(
          voiceService.spokenPrompts.last,
          equals('Gira a la derecha en Avenida 30 de Agosto.'),
        );
      },
    );

    test('Modo silenciado (isMuted) bloquea todo anuncio de voz', () async {
      voiceService.isMuted = true;

      await voiceService.processManeuverGuidance(
        maneuverIndex: 3,
        maneuver: testManeuver,
        distanceToManeuverMeters: 20.0,
        currentSpeedKmh: 35.0,
      );

      expect(voiceService.spokenPrompts, isEmpty);
    });

    test('Anuncio de salida de ruta y llegada a destino', () async {
      await voiceService.announceOffRoute();
      expect(voiceService.spokenPrompts.length, equals(1));
      expect(
        voiceService.spokenPrompts.first,
        contains('Has salido de la ruta'),
      );

      await voiceService.announceDestinationReached();
      expect(voiceService.spokenPrompts.length, equals(2));
      expect(
        voiceService.spokenPrompts.last,
        contains('Has llegado a tu destino'),
      );
    });

    test('lastSpokenText refleja la última locución emitida', () async {
      await voiceService.speak('Atención, curva peligrosa.');
      expect(voiceService.lastSpokenText, equals('Atención, curva peligrosa.'));
    });
  });

  group('FlutterTtsVoiceNavigationService - Atributos de navegación y Audio Ducking', () {
    test(
      'init() configura setAudioAttributesForNavigation() y speak() invoca focus: true',
      () async {
        final fakeTts = _FakeFlutterTts();
        final service = FlutterTtsVoiceNavigationService(tts: fakeTts);

        await service.init();

        expect(service.isAvailable, isTrue);
        expect(fakeTts.speechRate, equals(0.50));
        expect(fakeTts.volume, equals(1.0));
        expect(fakeTts.pitch, equals(1.0));
        expect(fakeTts.audioAttributesForNavigationCalls, equals(1));

        await service.speak('En 200 metros, gira a la derecha.');

        expect(fakeTts.spokenCalls.length, equals(1));
        expect(
          fakeTts.spokenCalls.first.text,
          equals('En 200 metros, gira a la derecha.'),
        );
        expect(fakeTts.spokenCalls.first.focus, isTrue);
      },
    );

    test(
      'init() continúa funcionando si setAudioAttributesForNavigation() falla en otra plataforma',
      () async {
        final fakeTts = _FakeFlutterTts(throwOnAudioAttributes: true);
        final service = FlutterTtsVoiceNavigationService(tts: fakeTts);

        await service.init();

        expect(fakeTts.audioAttributesForNavigationCalls, equals(1));
        expect(service.isAvailable, isTrue);
      },
    );
  });
}

class _SpokenCall {
  final String text;
  final bool focus;

  const _SpokenCall(this.text, this.focus);
}

class _FakeFlutterTts extends FlutterTts {
  final bool throwOnAudioAttributes;

  double? speechRate;
  double? volume;
  double? pitch;
  String? language;
  int audioAttributesForNavigationCalls = 0;
  final List<_SpokenCall> spokenCalls = [];

  _FakeFlutterTts({this.throwOnAudioAttributes = false});

  @override
  void setStartHandler(VoidCallback callback) {}

  @override
  void setCompletionHandler(VoidCallback callback) {}

  @override
  void setCancelHandler(VoidCallback callback) {}

  @override
  void setErrorHandler(ErrorHandler handler) {}

  @override
  Future<dynamic> setSpeechRate(double rate) async {
    speechRate = rate;
    return 1;
  }

  @override
  Future<dynamic> setVolume(double volume) async {
    this.volume = volume;
    return 1;
  }

  @override
  Future<dynamic> setPitch(double pitch) async {
    this.pitch = pitch;
    return 1;
  }

  @override
  Future<void> setAudioAttributesForNavigation() async {
    audioAttributesForNavigationCalls++;
    if (throwOnAudioAttributes) {
      throw UnimplementedError('Not supported on this platform');
    }
  }

  @override
  Future<dynamic> get getLanguages async => ['es-ES', 'en-US'];

  @override
  Future<dynamic> setLanguage(String language) async {
    this.language = language;
    return 1;
  }

  @override
  Future<dynamic> speak(String text, {bool focus = false}) async {
    spokenCalls.add(_SpokenCall(text, focus));
    return 1;
  }

  @override
  Future<dynamic> stop() async => 1;
}
