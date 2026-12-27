import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:road_companion/features/beta_gate/beta_expired_screen.dart';
import 'package:road_companion/features/beta_gate/beta_gate_service.dart';
import 'package:road_companion/features/beta_gate/beta_gate_wrapper.dart';

class _FakeHttpClient extends http.BaseClient {
  final Future<http.Response> Function(http.BaseRequest req) handler;
  _FakeHttpClient(this.handler);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final res = await handler(request);
    return http.StreamedResponse(
      Stream<List<int>>.fromIterable([utf8.encode(res.body)]),
      res.statusCode,
      headers: {
        'content-type': 'application/json; charset=utf-8',
        ...res.headers,
      },
      request: request,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final baseNow = DateTime(2026, 12, 26, 15, 0, 0);
  final futureHardLimit = DateTime(2027, 2, 28, 23, 59, 59);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('BetaGateService — control de expiración y Kill Switch', () {
    test('isBetaBuild == false realiza bypass total incluso con fecha vencida', () async {
      final prefs = await SharedPreferences.getInstance();
      int networkCalls = 0;

      final service = BetaGateService(
        isBetaBuild: false,
        betaStatusUrl: 'https://restelar.glbmultienvios.com/api/beta-status.php',
        hardExpirationDate: baseNow.subtract(const Duration(days: 10)),
        currentVersionCode: 1,
        prefs: prefs,
        clock: () => baseNow,
        httpClient: _FakeHttpClient((_) async {
          networkCalls++;
          return http.Response('{"beta_active":false}', 200);
        }),
      );

      final decision = await service.checkAccess();
      expect(decision.isAllowed, isTrue);
      expect(decision.reason, equals(BetaGateReason.notBetaBuild));
      expect(networkCalls, equals(0));
    });

    test('permite el acceso cuando el endpoint responde beta activa y vigente', () async {
      final prefs = await SharedPreferences.getInstance();

      final service = BetaGateService(
        isBetaBuild: true,
        betaStatusUrl: 'https://restelar.glbmultienvios.com/api/beta-status.php',
        hardExpirationDate: futureHardLimit,
        currentVersionCode: 2,
        prefs: prefs,
        clock: () => baseNow,
        httpClient: _FakeHttpClient(
          (_) async => http.Response(
            jsonEncode({
              'beta_active': true,
              'min_version_code': 1,
              'expiration_date': '2027-02-28T23:59:59-05:00',
              'message': 'Beta activa.',
              'action_url': 'https://restelar.glbmultienvios.com',
            }),
            200,
          ),
        ),
      );

      final decision = await service.checkAccess();
      expect(decision.isAllowed, isTrue);
      expect(decision.reason, equals(BetaGateReason.activeRemote));
      expect(prefs.getString(BetaGateService.cacheStorageKey), isNotNull);
    });

    test('bloquea cuando el Kill Switch remoto devuelve beta_active: false', () async {
      final prefs = await SharedPreferences.getInstance();

      final service = BetaGateService(
        isBetaBuild: true,
        betaStatusUrl: 'https://restelar.glbmultienvios.com/api/beta-status.php',
        hardExpirationDate: futureHardLimit,
        currentVersionCode: 2,
        prefs: prefs,
        clock: () => baseNow,
        httpClient: _FakeHttpClient(
          (_) async => http.Response(
            jsonEncode({
              'beta_active': false,
              'min_version_code': 1,
              'expiration_date': '2027-02-28T23:59:59-05:00',
              'message': 'La beta cerró temporalmente. Gracias por participar.',
              'action_url': 'https://restelar.glbmultienvios.com/descargar',
            }),
            200,
          ),
        ),
      );

      final decision = await service.checkAccess();
      expect(decision.isAllowed, isFalse);
      expect(decision.reason, equals(BetaGateReason.remoteKillSwitch));
      expect(
        decision.message,
        equals('La beta cerró temporalmente. Gracias por participar.'),
      );
      expect(
        decision.actionUrl,
        equals('https://restelar.glbmultienvios.com/descargar'),
      );
    });

    test('bloquea cuando la versión actual es menor que min_version_code', () async {
      final prefs = await SharedPreferences.getInstance();

      final service = BetaGateService(
        isBetaBuild: true,
        betaStatusUrl: 'https://restelar.glbmultienvios.com/api/beta-status.php',
        hardExpirationDate: futureHardLimit,
        currentVersionCode: 1,
        prefs: prefs,
        clock: () => baseNow,
        httpClient: _FakeHttpClient(
          (_) async => http.Response(
            jsonEncode({
              'beta_active': true,
              'min_version_code': 3,
              'expiration_date': '2027-02-28T23:59:59-05:00',
              'message': 'Actualiza a la nueva compilación de REstelar.',
              'action_url': 'https://restelar.glbmultienvios.com/update',
            }),
            200,
          ),
        ),
      );

      final decision = await service.checkAccess();
      expect(decision.isAllowed, isFalse);
      expect(decision.reason, equals(BetaGateReason.versionObsolete));
      expect(
        decision.message,
        equals('Actualiza a la nueva compilación de REstelar.'),
      );
    });

    test('bloquea cuando expiration_date remota ya venció', () async {
      final prefs = await SharedPreferences.getInstance();

      final service = BetaGateService(
        isBetaBuild: true,
        betaStatusUrl: 'https://restelar.glbmultienvios.com/api/beta-status.php',
        hardExpirationDate: futureHardLimit,
        currentVersionCode: 1,
        prefs: prefs,
        clock: () => baseNow,
        httpClient: _FakeHttpClient(
          (_) async => http.Response(
            jsonEncode({
              'beta_active': true,
              'min_version_code': 1,
              'expiration_date': '2026-12-20T23:59:59-05:00',
              'message': 'Periodo beta concluido según servidor.',
              'action_url': 'https://restelar.glbmultienvios.com',
            }),
            200,
          ),
        ),
      );

      final decision = await service.checkAccess();
      expect(decision.isAllowed, isFalse);
      expect(decision.reason, equals(BetaGateReason.remoteExpirationReached));
      expect(decision.message, equals('Periodo beta concluido según servidor.'));
    });

    test('sin conexión con caché válida hace fail-open antes de hardExpirationDate', () async {
      final prefs = await SharedPreferences.getInstance();

      // 1. Primera consulta exitosa que guarda caché local
      final onlineService = BetaGateService(
        isBetaBuild: true,
        betaStatusUrl: 'https://restelar.glbmultienvios.com/api/beta-status.php',
        hardExpirationDate: futureHardLimit,
        currentVersionCode: 1,
        prefs: prefs,
        clock: () => baseNow,
        httpClient: _FakeHttpClient(
          (_) async => http.Response(
            jsonEncode({
              'beta_active': true,
              'min_version_code': 1,
              'expiration_date': '2027-02-28T23:59:59-05:00',
              'message': 'Beta activa',
              'action_url': 'https://restelar.glbmultienvios.com',
            }),
            200,
          ),
        ),
      );
      expect((await onlineService.checkAccess()).isAllowed, isTrue);

      // 2. Sin señal en montaña (SocketException) -> fail-open usando caché válida
      final offlineService = BetaGateService(
        isBetaBuild: true,
        betaStatusUrl: 'https://restelar.glbmultienvios.com/api/beta-status.php',
        hardExpirationDate: futureHardLimit,
        currentVersionCode: 1,
        prefs: prefs,
        clock: () => baseNow.add(const Duration(days: 5)),
        httpClient: _FakeHttpClient((_) async {
          throw const SocketException('Sin señal móvil');
        }),
      );

      final decision = await offlineService.checkAccess();
      expect(decision.isAllowed, isTrue);
      expect(decision.reason, equals(BetaGateReason.failOpenOffline));
      expect(decision.fromCache, isTrue);
    });

    test('sin conexión pero con fecha local (hardExpirationDate) vencida bloquea la app', () async {
      final prefs = await SharedPreferences.getInstance();

      final expiredOfflineService = BetaGateService(
        isBetaBuild: true,
        betaStatusUrl: 'https://restelar.glbmultienvios.com/api/beta-status.php',
        hardExpirationDate: futureHardLimit,
        currentVersionCode: 1,
        prefs: prefs,
        clock: () => futureHardLimit.add(const Duration(minutes: 1)),
        httpClient: _FakeHttpClient((_) async {
          throw const SocketException('Sin internet');
        }),
      );

      final decision = await expiredOfflineService.checkAccess();
      expect(decision.isAllowed, isFalse);
      expect(decision.reason, equals(BetaGateReason.hardExpirationReached));
      expect(decision.message, isNotEmpty);
    });

    test('timeout de 3 segundos cae en fail-open sin colgar el arranque', () async {
      final prefs = await SharedPreferences.getInstance();

      final slowService = BetaGateService(
        isBetaBuild: true,
        betaStatusUrl: 'https://restelar.glbmultienvios.com/api/beta-status.php',
        hardExpirationDate: futureHardLimit,
        currentVersionCode: 1,
        requestTimeout: const Duration(milliseconds: 80),
        prefs: prefs,
        clock: () => baseNow,
        httpClient: _FakeHttpClient((_) async {
          await Future<void>.delayed(const Duration(milliseconds: 300));
          return http.Response('{"beta_active":false}', 200);
        }),
      );

      final decision = await slowService.checkAccess();
      expect(decision.isAllowed, isTrue);
      expect(decision.reason, equals(BetaGateReason.failOpenOffline));
    });
  });

  group('BetaGateWrapper y BetaExpiredScreen — seguridad en ruta y UI', () {
    testWidgets('muestra BetaExpiredScreen cuando Kill Switch remoto bloquea', (
      tester,
    ) async {
      final prefs = await SharedPreferences.getInstance();
      final service = BetaGateService(
        isBetaBuild: true,
        betaStatusUrl: 'https://restelar.glbmultienvios.com/api/beta-status.php',
        hardExpirationDate: futureHardLimit,
        currentVersionCode: 1,
        prefs: prefs,
        clock: () => baseNow,
        httpClient: _FakeHttpClient(
          (_) async => http.Response(
            jsonEncode({
              'beta_active': false,
              'min_version_code': 1,
              'expiration_date': '2027-02-28T23:59:59-05:00',
              'message': 'Beta cerrada para actualización final.',
              'action_url': 'https://restelar.glbmultienvios.com/oficial',
            }),
            200,
          ),
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: BetaGateWrapper(
            service: service,
            isActiveRideProvider: () => false,
            child: const Scaffold(body: Text('HOME_APP')),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(BetaExpiredScreen), findsOneWidget);
      expect(find.text('Beta cerrada para actualización final.'), findsOneWidget);
      expect(find.byKey(const Key('beta_expired_action_button')), findsOneWidget);
      expect(find.text('HOME_APP'), findsNothing);
    });

    testWidgets('NO interrumpe una navegación activa en curso aunque llegue bloqueo al reanudar', (
      tester,
    ) async {
      final prefs = await SharedPreferences.getInstance();
      final service = BetaGateService(
        isBetaBuild: true,
        betaStatusUrl: 'https://restelar.glbmultienvios.com/api/beta-status.php',
        hardExpirationDate: futureHardLimit,
        currentVersionCode: 1,
        prefs: prefs,
        clock: () => baseNow,
        httpClient: _FakeHttpClient(
          (_) async => http.Response(
            jsonEncode({
              'beta_active': false,
              'min_version_code': 1,
              'expiration_date': '2027-02-28T23:59:59-05:00',
              'message': 'Beta cerrada.',
              'action_url': null,
            }),
            200,
          ),
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: BetaGateWrapper(
            service: service,
            isActiveRideProvider: () => true,
            child: const Scaffold(body: Text('NAVEGANDO_EN_RUTA')),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('NAVEGANDO_EN_RUTA'), findsOneWidget);
      expect(find.byType(BetaExpiredScreen), findsNothing);
    });
  });
}
