import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:road_companion/app/state/app_settings_service.dart';
import 'package:road_companion/app/state/app_settings_state.dart';
import 'package:road_companion/core/network/api_config.dart';
import 'package:road_companion/core/network/device_identity_service.dart';
import 'package:road_companion/core/network/estela_api_client.dart';
import 'package:road_companion/core/network/sync_service.dart';
import 'package:road_companion/features/navigation/domain/services/voice_navigation_service.dart';
import 'package:road_companion/features/settings/presentation/settings_screen.dart';

class _FakeHttpClient extends http.BaseClient {
  Future<http.Response> Function(http.BaseRequest request) handler;
  final List<http.BaseRequest> recordedRequests = [];

  _FakeHttpClient(this.handler);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    recordedRequests.add(request);
    final res = await handler(request);
    return http.StreamedResponse(
      Stream<List<int>>.fromIterable([utf8.encode(res.body)]),
      res.statusCode,
      headers: res.headers,
      request: request,
    );
  }
}

class _StubVoiceService implements VoiceNavigationService {
  @override
  VoiceServiceStatus get status => VoiceServiceStatus.ready;

  @override
  String? get statusMessage => 'Voz de prueba lista';

  @override
  bool get isMuted => false;

  @override
  Future<void> init() async {}

  @override
  Future<bool> testVoice({String? sampleText}) async => true;

  @override
  void toggleMute() {}

  @override
  void dispose() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('DeviceIdentityService - Persistencia de device_uuid', () {
    test('Genera UUID v4 válido y lo persiste estable entre instancias', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();

      final serviceA = DeviceIdentityService(prefs: prefs);
      final uuid1 = await serviceA.getOrCreateDeviceUuid();
      final uuid2 = await serviceA.getOrCreateDeviceUuid();

      expect(uuid1, equals(uuid2));
      expect(
        RegExp(
          r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
        ).hasMatch(uuid1),
        isTrue,
      );
      expect(prefs.getString(DeviceIdentityService.storageKey), equals(uuid1));
      expect(serviceA.shortDeviceId.length, equals(8));

      // Segunda instancia leyendo el mismo almacenamiento recupera el mismo UUID
      final serviceB = DeviceIdentityService(prefs: prefs);
      final reloaded = await serviceB.getOrCreateDeviceUuid();
      expect(reloaded, equals(uuid1));
    });
  });

  group('EstelaApiClient - Respuestas 200 OK y tolerancia a fallos/timeout', () {
    test('checkHealth parsea 200 OK y retorna null ante fallo de red o timeout', () async {
      final clientOk = _FakeHttpClient((req) async {
        expect(req.method, equals('GET'));
        expect(
          req.url.toString(),
          equals('${ApiConfig.defaultBaseUrl}/api/health'),
        );
        return http.Response(
          jsonEncode({
            'ok': true,
            'service': 'estela-api',
            'version': '1.0.0',
            'env': 'production',
            'database': 'connected',
            'server_time_utc': '2026-12-23T14:00:00Z',
          }),
          200,
        );
      });

      final apiOk = EstelaApiClient(httpClient: clientOk);
      final health = await apiOk.checkHealth();
      expect(health, isNotNull);
      expect(health!.isHealthy, isTrue);
      expect(health.database, equals('connected'));
      expect(health.service, equals('estela-api'));

      // Fallo de red (SocketException) -> nunca lanza, devuelve null
      final clientOffline = _FakeHttpClient(
        (_) async => throw const SocketException('No internet'),
      );
      final apiOffline = EstelaApiClient(httpClient: clientOffline);
      expect(await apiOffline.checkHealth(), isNull);

      // Timeout -> nunca lanza, devuelve null
      final clientTimeout = _FakeHttpClient((_) async {
        await Future<void>.delayed(const Duration(milliseconds: 120));
        return http.Response('{"ok":true}', 200);
      });
      final apiTimeout = EstelaApiClient(
        httpClient: clientTimeout,
        timeout: const Duration(milliseconds: 25),
      );
      expect(await apiTimeout.checkHealth(), isNull);
    });

    test('fetchDeviceStatus, authWithGoogle, syncPush y syncPull cumplen el contrato JSON', () async {
      final fakeClient = _FakeHttpClient((req) async {
        if (req.url.path == '/api/device/status') {
          return http.Response(
            jsonEncode({
              'ok': true,
              'server_time_utc': '2026-12-23T14:10:00Z',
              'device': {'device_uuid': 'dev-1234', 'linked_user_id': null},
              'subscription': {
                'plan': 'pro',
                'status': 'active',
                'provider': 'google_play',
                'product_id': 'estela_pro_lifetime',
                'expires_at': null,
                'feature_overrides': {'autoReconnectBle': true},
              },
              'ads': {'enabled': false},
              'app_config': {
                'ads_enabled_free': true,
                'ads_enabled_pro': false,
                'min_app_version': '1.0.0',
                'beta_message': 'Beta abierta Colombia',
              },
              'update_required': false,
            }),
            200,
          );
        }

        if (req.url.path == '/api/auth/google') {
          return http.Response(
            jsonEncode({
              'ok': true,
              'token': 'jwt.token.value',
              'token_type': 'Bearer',
              'expires_in': 2592000,
              'user': {'id': 7, 'email': 'rider@estela.co'},
              'subscription': {'plan': 'pro', 'status': 'active'},
              'ads': {'enabled': false},
            }),
            200,
          );
        }

        if (req.url.path == '/api/sync/push') {
          expect(req.headers['Authorization'], equals('Bearer jwt.token.value'));
          return http.Response(
            jsonEncode({
              'ok': true,
              'server_time_utc': '2026-12-23T14:12:00Z',
              'counts': {'fuel_logs': 2},
              'warnings': [],
            }),
            200,
          );
        }

        if (req.url.path == '/api/sync/pull') {
          expect(req.headers['Authorization'], equals('Bearer jwt.token.value'));
          expect(req.url.queryParameters['since'], equals('2026-12-20T00:00:00Z'));
          return http.Response(
            jsonEncode({
              'ok': true,
              'server_time_utc': '2026-12-23T14:13:00Z',
              'since': '2026-12-20T00:00:00Z',
              'data': {
                'motorcycles': [
                  {'local_uuid': 'moto-1', 'custom_name': 'StormBlue'},
                ],
                'fuel_logs': [],
              },
            }),
            200,
          );
        }

        return http.Response('{"ok":false}', 404);
      });

      final api = EstelaApiClient(httpClient: fakeClient);

      final status = await api.fetchDeviceStatus(
        deviceUuid: 'dev-1234',
        appVersion: '0.1.0',
      );
      expect(status, isNotNull);
      expect(status!.appConfig.adsEnabledFree, isTrue);
      expect(status.appConfig.minAppVersion, equals('1.0.0'));
      expect(status.appConfig.betaMessage, equals('Beta abierta Colombia'));
      expect(status.subscription.plan, equals('pro'));
      expect(status.subscription.isPro, isTrue);

      final auth = await api.authWithGoogle(
        idToken: 'google-id-token',
        deviceUuid: 'dev-1234',
      );
      expect(auth, isNotNull);
      expect(auth!.token, equals('jwt.token.value'));
      expect(auth.user['email'], equals('rider@estela.co'));

      final pushed = await api.syncPush(
        bearerToken: 'jwt.token.value',
        payload: {'fuel_logs': []},
      );
      expect(pushed, isNotNull);
      expect(pushed!.counts['fuel_logs'], equals(2));

      final pulled = await api.syncPull(
        bearerToken: 'jwt.token.value',
        sinceIso: '2026-12-20T00:00:00Z',
      );
      expect(pulled, isNotNull);
      expect(pulled!.data['motorcycles']?.first['custom_name'], equals('StormBlue'));
    });
  });

  group('SyncService - Caché local-first y prueba de conexión en SettingsScreen', () {
    test('Persiste app_config y conserva caché local si luego se queda sin conexión', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final identity = DeviceIdentityService(prefs: prefs);
      var online = true;

      final fakeClient = _FakeHttpClient((req) async {
        if (!online) {
          throw const SocketException('Offline');
        }
        return http.Response(
          jsonEncode({
            'ok': true,
            'server_time_utc': '2026-12-23T15:00:00Z',
            'device': {'device_uuid': identity.cachedDeviceUuid ?? 'x', 'linked_user_id': null},
            'subscription': {'plan': 'free', 'status': 'active'},
            'ads': {'enabled': true},
            'app_config': {
              'ads_enabled_free': true,
              'min_app_version': '1.0.0',
              'beta_message': 'Bienvenidos a Estela',
            },
            'update_required': false,
          }),
          200,
        );
      });

      final now = DateTime.utc(2026, 12, 23, 15, 0);
      final sync = SyncService(
        apiClient: EstelaApiClient(httpClient: fakeClient),
        deviceIdentityService: identity,
        prefs: prefs,
        clock: () => now,
      );
      addTearDown(sync.dispose);

      await sync.initialize(fetchRemoteStatus: false);
      final res = await sync.refreshDeviceStatus();
      expect(res, isNotNull);
      expect(sync.isServerReachable, isTrue);
      expect(sync.cachedAppConfig?.betaMessage, equals('Bienvenidos a Estela'));
      expect(sync.lastSyncAt, equals(now));

      // Simular corte de internet -> conserva el caché local previo sin romper
      online = false;
      final offlineRes = await sync.refreshDeviceStatus();
      expect(offlineRes, isNull);
      expect(sync.isServerReachable, isFalse);
      expect(sync.cachedAppConfig?.betaMessage, equals('Bienvenidos a Estela'));
      expect(
        sync.connectionStatusLabel,
        equals('Sin conexión (modo local activo)'),
      );

      // Nueva instancia recarga el caché offline desde SharedPreferences
      final reloadedSync = SyncService(
        apiClient: EstelaApiClient(httpClient: fakeClient),
        deviceIdentityService: identity,
        prefs: prefs,
        clock: () => now,
      );
      addTearDown(reloadedSync.dispose);
      await reloadedSync.initialize(fetchRemoteStatus: false);
      expect(
        reloadedSync.cachedAppConfig?.betaMessage,
        equals('Bienvenidos a Estela'),
      );
      expect(reloadedSync.lastSyncAt, equals(now));
    });

    testWidgets(
      'SettingsScreen muestra bloque Nube y respaldo, oculta controles técnicos al usuario normal y los activa tras 7 toques en versión',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final settings = AppSettingsState(AppSettingsService(prefs));
        final identity = DeviceIdentityService(prefs: prefs);

        final fakeClient = _FakeHttpClient((req) async {
          if (req.url.path == '/api/health') {
            return http.Response(
              jsonEncode({
                'ok': true,
                'service': 'estela-api',
                'version': '1.0.0',
                'env': 'production',
                'database': 'connected',
                'server_time_utc': '2026-12-23T15:10:00Z',
              }),
              200,
            );
          }
          return http.Response('{"ok":false}', 503);
        });

        final syncService = SyncService(
          apiClient: EstelaApiClient(httpClient: fakeClient),
          deviceIdentityService: identity,
          prefs: prefs,
        );
        await syncService.initialize(fetchRemoteStatus: false);
        addTearDown(syncService.dispose);

        await tester.pumpWidget(
          AppSettingsScope(
            settings: settings,
            child: MaterialApp(
              home: SettingsScreen(
                voiceService: _StubVoiceService(),
                syncService: syncService,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Para usuario normal: muestra Nube y respaldo sin "(Estela API)" ni controles de desarrollador
        final listScrollable = find
            .descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            )
            .first;

        final cloudTitle = find.text('Respaldo en la nube');
        await tester.scrollUntilVisible(
          cloudTitle,
          300,
          scrollable: listScrollable,
        );
        await tester.pumpAndSettle();

        expect(cloudTitle, findsOneWidget);
        expect(find.textContaining('Estela API'), findsNothing);
        expect(
          find.byKey(const Key('settings_test_server_connection_button')),
          findsNothing,
        );
        expect(
          find.text('ID dispositivo: ${syncService.shortDeviceId}'),
          findsNothing,
        );
        expect(find.text('MODO DESARROLLADOR'), findsNothing);

        // Activar Modo desarrollador con 7 toques sobre el bloque de versión en Información
        final versionTarget = find.byKey(
          const Key('settings_version_tap_target'),
        );
        await tester.scrollUntilVisible(
          versionTarget,
          300,
          scrollable: listScrollable,
        );
        await tester.ensureVisible(versionTarget);
        await tester.pumpAndSettle();

        for (int i = 0; i < 7; i++) {
          await tester.tap(versionTarget);
          await tester.pump(const Duration(milliseconds: 50));
        }
        await tester.pumpAndSettle();

        expect(settings.developerModeEnabled, isTrue);
        expect(find.text('MODO DESARROLLADOR'), findsOneWidget);

        // Al volver arriba, ahora sí son visibles ID dispositivo y Probar conexión
        final testBtn = find.byKey(
          const Key('settings_test_server_connection_button'),
        );
        await tester.scrollUntilVisible(
          testBtn,
          -300,
          scrollable: listScrollable,
        );
        await tester.ensureVisible(testBtn);
        await tester.pumpAndSettle();

        expect(
          find.text('ID dispositivo: ${syncService.shortDeviceId}'),
          findsOneWidget,
        );
        expect(
          find.text('Modo local activo (sin conexión)'),
          findsOneWidget,
        );

        await tester.tap(testBtn);
        await tester.pumpAndSettle();

        expect(
          find.text('Conectado a la nube de REstellar'),
          findsOneWidget,
        );
        expect(find.text('CONECTADO'), findsOneWidget);
      },
    );
  });
}
