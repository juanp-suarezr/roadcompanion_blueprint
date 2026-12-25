import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:road_companion/app/state/app_settings_service.dart';
import 'package:road_companion/app/state/app_settings_state.dart';
import 'package:road_companion/core/network/api_config.dart';
import 'package:road_companion/core/network/auth_service.dart';
import 'package:road_companion/core/network/device_identity_service.dart';
import 'package:road_companion/core/network/estela_api_client.dart';
import 'package:road_companion/core/network/sync_service.dart';
import 'package:road_companion/core/services/app_build_info_service.dart';
import 'package:road_companion/core/services/app_diagnostic_report_service.dart';
import 'package:road_companion/features/entitlements/domain/entities/entitlement_snapshot.dart';
import 'package:road_companion/features/entitlements/domain/entities/user_tier.dart';
import 'package:road_companion/features/entitlements/domain/repositories/entitlement_repository.dart';
import 'package:road_companion/features/entitlements/domain/services/entitlement_service.dart';
import 'package:road_companion/features/fuel_tracker/domain/entities/trip_session.dart';
import 'package:road_companion/features/fuel_tracker/domain/services/trip_distance_tracker.dart';
import 'package:road_companion/features/fuel_tracker/infrastructure/repositories/shared_preferences_trip_session_repository.dart';
import 'package:road_companion/domain/entities/maneuver.dart';
import 'package:road_companion/features/navigation/domain/services/voice_navigation_service.dart';
import 'package:road_companion/features/settings/presentation/settings_screen.dart';

class _FakeHttpClient extends http.BaseClient {
  Future<http.Response> Function(http.BaseRequest request) handler;
  _FakeHttpClient(this.handler);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final res = await handler(request);
    return http.StreamedResponse(
      Stream<List<int>>.fromIterable([utf8.encode(res.body)]),
      res.statusCode,
      headers: res.headers,
      request: request,
    );
  }
}

class _FakeGoogleAccountProvider implements GoogleSignInAccountProvider {
  GoogleSignInAccountResult? nextAccount;
  int signOutCalls = 0;

  _FakeGoogleAccountProvider({this.nextAccount});

  @override
  Future<GoogleSignInAccountResult?> requestAccount({
    required String serverClientId,
  }) async => nextAccount;

  @override
  Future<GoogleSignInAccountResult?> restoreSilently({
    required String serverClientId,
  }) async => null;

  @override
  Future<String?> requestIdToken({required String serverClientId}) async =>
      nextAccount?.idToken;

  @override
  Future<void> signOut() async {
    signOutCalls++;
  }
}

class _FakeGoogleTokenProvider implements GoogleSignInTokenProvider {
  String? nextIdToken;
  String? lastServerClientId;
  int signOutCalls = 0;

  _FakeGoogleTokenProvider({this.nextIdToken});

  @override
  Future<String?> requestIdToken({required String serverClientId}) async {
    lastServerClientId = serverClientId;
    return nextIdToken;
  }

  @override
  Future<void> signOut() async {
    signOutCalls++;
  }
}

class _InMemoryEntitlementRepo implements EntitlementRepository {
  EntitlementSnapshot _snapshot;
  _InMemoryEntitlementRepo(this._snapshot);

  @override
  Future<void> clear() async =>
      _snapshot = EntitlementSnapshot(tier: UserTier.free);

  @override
  Future<EntitlementSnapshot?> load() async => _snapshot;

  @override
  Future<void> save(EntitlementSnapshot snapshot) async => _snapshot = snapshot;
}

class _NoopLocationProvider implements TripLocationProvider {
  @override
  Future<bool> hasLocationAccess() async => true;

  @override
  Stream<TripLocationSample> getPositionStream({
    int distanceFilterMeters = 15,
  }) => const Stream<TripLocationSample>.empty();
}

class _NoopVoiceService implements VoiceNavigationService {
  @override
  bool isMuted = false;

  @override
  bool get isAvailable => true;

  @override
  VoiceServiceStatus get status => VoiceServiceStatus.ready;

  @override
  String? get statusMessage => 'Listo';

  @override
  String? get lastSpokenText => null;

  @override
  Stream<VoiceServiceStatus> get statusStream =>
      const Stream<VoiceServiceStatus>.empty();

  @override
  Future<void> init() async {}

  @override
  Future<void> speak(String text, {bool interrupt = false}) async {}

  @override
  Future<void> stop() async {}

  @override
  void toggleMute() {
    isMuted = !isMuted;
  }

  @override
  Future<bool> testVoice({String? sampleText}) async => true;

  @override
  Future<void> processManeuverGuidance({
    required int maneuverIndex,
    required Maneuver maneuver,
    required double distanceToManeuverMeters,
    required double currentSpeedKmh,
  }) async {}

  @override
  Future<void> announceOffRoute() async {}

  @override
  Future<void> announceDestinationReached() async {}

  @override
  void resetGuidance() {}

  @override
  void dispose() {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AuthService - Google Sign-In, sesión local y signOut seguro', () {
    test(
      'Valida idToken en POST /api/auth/google, persiste Bearer token y restaura sesión entre reinicios',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final deviceIdentity = DeviceIdentityService(prefs: prefs);
        final tokenProvider = _FakeGoogleTokenProvider(
          nextIdToken: 'fake-google-id-token-123',
        );
        Map<String, dynamic>? capturedAuthBody;

        final fakeHttp = _FakeHttpClient((req) async {
          if (req.url.path == '/api/auth/google') {
            capturedAuthBody =
                jsonDecode((req as http.Request).body) as Map<String, dynamic>;
            return http.Response(
              jsonEncode({
                'ok': true,
                'token': 'jwt-estela-bearer-xyz',
                'token_type': 'Bearer',
                'expires_in': 2592000,
                'user': {
                  'id': 42,
                  'email': 'rider@estela.app',
                  'display_name': 'JuanC Motero',
                  'avatar_url': 'https://example.com/avatar.png',
                },
                'subscription': {'plan': 'pro', 'status': 'active', 'is_pro': true},
                'ads': {'enabled': false},
              }),
              200,
            );
          }
          return http.Response('{"ok":false}', 404);
        });

        final auth = AuthService(
          apiClient: EstelaApiClient(httpClient: fakeHttp),
          deviceIdentityService: deviceIdentity,
          tokenProvider: tokenProvider,
          prefs: prefs,
        );
        await auth.initialize();
        addTearDown(auth.dispose);

        expect(auth.isSignedIn, isFalse);
        expect(auth.serverClientId, equals(ApiConfig.defaultGoogleWebClientId));

        final ok = await auth.signInWithGoogle();
        expect(ok, isTrue);
        expect(auth.isSignedIn, isTrue);
        expect(
          tokenProvider.lastServerClientId,
          equals(
            '700629416164-3i6pdgl03mmt84q4n7os3saeauk2unon.apps.googleusercontent.com',
          ),
        );
        expect(capturedAuthBody?['id_token'], equals('fake-google-id-token-123'));
        expect((capturedAuthBody?['device_uuid'] as String?)?.isNotEmpty, isTrue);
        expect(auth.bearerToken, equals('jwt-estela-bearer-xyz'));
        expect(auth.session?.userId, equals(42));
        expect(auth.session?.email, equals('rider@estela.app'));
        expect(auth.session?.displayName, equals('JuanC Motero'));

        // Restaurar sesión desde SharedPreferences en una nueva instancia
        final reloaded = AuthService(
          apiClient: EstelaApiClient(httpClient: fakeHttp),
          deviceIdentityService: deviceIdentity,
          tokenProvider: tokenProvider,
          prefs: prefs,
        );
        await reloaded.initialize();
        addTearDown(reloaded.dispose);

        expect(reloaded.isSignedIn, isTrue);
        expect(reloaded.bearerToken, equals('jwt-estela-bearer-xyz'));
        expect(reloaded.session?.email, equals('rider@estela.app'));

        // Cerrar sesión limpia credenciales locales sin fallar
        await reloaded.signOut();
        expect(reloaded.isSignedIn, isFalse);
        expect(reloaded.bearerToken, isNull);
        expect(tokenProvider.signOutCalls, equals(1));
        expect(prefs.getString(AuthService.sessionStorageKey), isNull);
      },
    );

    test('Cancelación de Google Sign-In mantiene modo local-first sin error fatal', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final auth = AuthService(
        apiClient: EstelaApiClient(
          httpClient: _FakeHttpClient((_) async => http.Response('{}', 200)),
        ),
        deviceIdentityService: DeviceIdentityService(prefs: prefs),
        tokenProvider: _FakeGoogleTokenProvider(nextIdToken: null),
        prefs: prefs,
      );
      await auth.initialize();
      addTearDown(auth.dispose);

      final ok = await auth.signInWithGoogle();
      expect(ok, isFalse);
      expect(auth.isSignedIn, isFalse);
      expect(auth.lastErrorMessage, contains('cancelado'));
    });
  });

  group('SyncService & SettingsScreen - Push/Pull y UI de Nube y respaldo', () {
    testWidgets(
      'Flujo completo en SettingsScreen: Continuar con Google -> Sincronizar ahora (push/pull) -> Cerrar sesión conservando datos locales',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        SharedPreferences.setMockInitialValues({
          'rc_moto_brand': 'Royal Enfield',
          'rc_moto_model': 'Meteor 350',
          'rc_moto_custom_name': 'StormBlue',
          'rc_moto_color': 'Stellar Blue',
          'rc_moto_year': 2027,
        });
        final prefs = await SharedPreferences.getInstance();
        final settings = AppSettingsState(AppSettingsService(prefs));
        final tripRepo = SharedPreferencesTripSessionRepository(prefs: prefs);
        await tripRepo.save(
          TripSession(
            id: 'trip_local_1',
            startedAt: DateTime(2026, 12, 24, 7, 0),
            endedAt: DateTime(2026, 12, 24, 7, 20),
            distanceKm: 6.0,
            durationSeconds: 1200,
            mode: TripRecordingMode.freeRide,
            pointCount: 51,
            estimatedAvgSpeedKmh: 18.0,
            title: 'Vuelta al trabajo',
            motorcycleId: 'moto_primary',
            motorcycleName: 'StormBlue · Meteor 350',
          ),
        );

        final entitlement = EntitlementService(
          repository: _InMemoryEntitlementRepo(
            EntitlementSnapshot(tier: UserTier.pro),
          ),
        );
        await entitlement.initialize();
        final tracker = TripDistanceTracker(
          repository: tripRepo,
          entitlementService: entitlement,
          locationProvider: _NoopLocationProvider(),
        );
        await tracker.initialize();

        String? pushAuthHeader;
        Map<String, dynamic>? pushPayload;
        final fakeHttp = _FakeHttpClient((req) async {
          if (req.url.path == '/api/auth/google') {
            return http.Response(
              jsonEncode({
                'ok': true,
                'token': 'jwt-sync-token-999',
                'token_type': 'Bearer',
                'expires_in': 2592000,
                'user': {
                  'id': 7,
                  'email': 'piloto@estela.co',
                  'display_name': 'Piloto Estela',
                },
                'subscription': {'plan': 'pro', 'status': 'active', 'is_pro': true},
                'ads': {'enabled': false},
              }),
              200,
            );
          }
          if (req.url.path == '/api/device/status') {
            return http.Response(
              jsonEncode({
                'ok': true,
                'device': {'device_uuid': 'dev-1', 'linked_user_id': 7},
                'subscription': {'plan': 'pro', 'status': 'active', 'is_pro': true},
                'ads': {'enabled': false},
                'app_config': {'ads_enabled_free': true},
              }),
              200,
            );
          }
          if (req.url.path == '/api/sync/push') {
            pushAuthHeader = req.headers['Authorization'];
            pushPayload =
                jsonDecode((req as http.Request).body) as Map<String, dynamic>;
            return http.Response(
              jsonEncode({
                'ok': true,
                'counts': {'motorcycles': 1, 'trip_sessions': 1},
                'warnings': [],
              }),
              200,
            );
          }
          if (req.url.path == '/api/sync/pull') {
            return http.Response(
              jsonEncode({
                'ok': true,
                'data': {
                  'motorcycles': [
                    {
                      'local_uuid': 'moto_cloud_himalayan',
                      'custom_name': 'Cumbre',
                      'brand': 'Royal Enfield',
                      'brand_preset': 'royal_enfield',
                      'model_name': 'Himalayan 450',
                      'color': 'Hanle Black',
                      'model_year': 2026,
                      'has_first_service': true,
                      'first_service_km': 500,
                      'recurring_service_interval_km': 5000,
                      'chain_interval_km': 500,
                    },
                  ],
                  'trip_sessions': [
                    {
                      'local_uuid': 'trip_cloud_2',
                      'motorcycle_local_uuid': 'moto_cloud_himalayan',
                      'motorcycle_name': 'Cumbre · Himalayan 450',
                      'started_at': '2026-12-20T12:00:00Z',
                      'ended_at': '2026-12-20T13:30:00Z',
                      'distance_km': 82.5,
                      'duration_seconds': 5400,
                      'mode': 'guided_bridge',
                      'had_external_navigation': true,
                      'point_count': 120,
                      'estimated_avg_speed_kmh': 55.0,
                      'title': 'Rodada desde la nube',
                      'notes': 'Restaurado de otro teléfono',
                    },
                  ],
                },
              }),
              200,
            );
          }
          return http.Response('{"ok":false}', 404);
        });

        final apiClient = EstelaApiClient(httpClient: fakeHttp);
        final deviceIdentity = DeviceIdentityService(prefs: prefs);
        final authService = AuthService(
          apiClient: apiClient,
          deviceIdentityService: deviceIdentity,
          tokenProvider: _FakeGoogleTokenProvider(nextIdToken: 'id-tok-abc'),
          prefs: prefs,
        );
        final syncService = SyncService(
          apiClient: apiClient,
          deviceIdentityService: deviceIdentity,
          prefs: prefs,
          clock: () => DateTime.utc(2026, 12, 24, 17, 30),
        );
        await authService.initialize();
        await syncService.initialize(fetchRemoteStatus: false);

        addTearDown(() {
          authService.dispose();
          syncService.dispose();
          tracker.dispose();
          entitlement.dispose();
        });

        await tester.pumpWidget(
          AppSettingsScope(
            settings: settings,
            child: MaterialApp(
              home: SettingsScreen(
                voiceService: _NoopVoiceService(),
                syncService: syncService,
                authService: authService,
                tripTracker: tracker,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1) Sin sesión: muestra botón "Continuar con Google"
        final mainScrollable = find.byType(Scrollable).first;
        final googleBtn = find.byKey(const Key('settings_google_signin_button'));
        await tester.scrollUntilVisible(
          googleBtn,
          300,
          scrollable: mainScrollable,
        );
        expect(find.text('Continuar con Google'), findsOneWidget);

        await tester.tap(googleBtn);
        await tester.pumpAndSettle();

        // 2) Autenticado: muestra nombre, correo, "Sincronizar ahora" y "Cerrar sesión"
        expect(find.text('Piloto Estela'), findsOneWidget);
        expect(find.text('piloto@estela.co'), findsOneWidget);
        final syncBtn = find.byKey(const Key('settings_sync_now_button'));
        await tester.scrollUntilVisible(
          syncBtn,
          200,
          scrollable: mainScrollable,
        );
        expect(find.text('Sincronizar ahora'), findsOneWidget);
        expect(find.text('Cerrar sesión'), findsOneWidget);

        // 3) Sincronizar ahora: push local + pull de elementos de la nube
        await tester.tap(syncBtn);
        await tester.pumpAndSettle();

        expect(pushAuthHeader, equals('Bearer jwt-sync-token-999'));
        expect((pushPayload?['motorcycles'] as List).length, equals(1));
        expect((pushPayload?['trip_sessions'] as List).length, equals(1));
        // Moto y viaje remotos fusionados sin borrar los locales
        expect(settings.garage.length, equals(2));
        expect(
          settings.garage.any((m) => m.id == 'moto_cloud_himalayan'),
          isTrue,
        );
        expect(tracker.sessions.length, equals(2));
        expect(
          tracker.sessions.any((t) => t.id == 'trip_cloud_2'),
          isTrue,
        );
        expect(find.textContaining('Última sincronización:'), findsOneWidget);
        expect(
          find.textContaining('Respaldados: 1 motos, 1 viajes'),
          findsOneWidget,
        );

        // 4) Cerrar sesión: vuelve a "Continuar con Google" sin borrar motos ni viajes locales
        await tester.tap(find.byKey(const Key('settings_sign_out_button')));
        await tester.pumpAndSettle();

        expect(authService.isSignedIn, isFalse);
        expect(find.text('Continuar con Google'), findsOneWidget);
        expect(settings.garage.length, equals(2));
        expect(tracker.sessions.length, equals(2));
      },
    );

    testWidgets(
      'Muestra tarjeta de cuenta Google incluso en MODO LOCAL (servidor caído) y ofrece reporte global de diagnóstico',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final settings = AppSettingsState(AppSettingsService(prefs));
        final deviceIdentity = DeviceIdentityService(prefs: prefs);

        // Servidor siempre inaccesible -> MODO LOCAL
        final offlineHttp = _FakeHttpClient(
          (_) async => http.Response('{"ok":false}', 503),
        );
        final apiClient = EstelaApiClient(httpClient: offlineHttp);
        final syncService = SyncService(
          apiClient: apiClient,
          deviceIdentityService: deviceIdentity,
          prefs: prefs,
        );
        await syncService.initialize(fetchRemoteStatus: false);
        addTearDown(syncService.dispose);

        final accountProvider = _FakeGoogleAccountProvider(
          nextAccount: const GoogleSignInAccountResult(
            idToken: 'offline-id-token',
            email: 'juanc@restellar.app',
            displayName: 'Juan Carlos',
          ),
        );
        final authService = AuthService(
          apiClient: apiClient,
          deviceIdentityService: deviceIdentity,
          tokenProvider: accountProvider,
          prefs: prefs,
        );
        await authService.initialize();
        addTearDown(authService.dispose);

        await tester.pumpWidget(
          AppSettingsScope(
            settings: settings,
            child: MaterialApp(
              home: SettingsScreen(
                voiceService: _NoopVoiceService(),
                syncService: syncService,
                authService: authService,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('MODO LOCAL'), findsOneWidget);
        await tester.tap(find.byKey(const Key('settings_google_signin_button')));
        await tester.pumpAndSettle();

        // Aunque el badge siga en MODO LOCAL, se muestra la cuenta Google (y NO "Continuar con Google")
        expect(find.text('MODO LOCAL'), findsOneWidget);
        expect(find.text('Continuar con Google'), findsNothing);
        expect(find.text('Juan Carlos'), findsOneWidget);
        expect(find.text('juanc@restellar.app'), findsOneWidget);
        expect(find.text('JC'), findsOneWidget);
        expect(find.text('Sincronizar ahora'), findsOneWidget);
        expect(find.text('Cerrar sesión'), findsOneWidget);

        // Verifica que la sección SOPORTE Y DIAGNÓSTICO y el reporte global están presentes
        final mainScrollable = find
            .descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            )
            .first;
        final exportBtn = find.byKey(
          const Key('settings_export_global_diagnostic_button'),
        );
        await tester.scrollUntilVisible(
          exportBtn,
          300,
          scrollable: mainScrollable,
        );
        expect(find.text('SOPORTE Y DIAGNÓSTICO'), findsOneWidget);
        expect(find.text('Exportar reporte de diagnóstico'), findsOneWidget);

        // Simular fallo de conexión (503) y verificar que el reporte muestra el error HTTP exacto
        await syncService.testConnection();
        final reportText = await AppDiagnosticReportService.buildFullReport(
          settings: settings,
          authService: authService,
          syncService: syncService,
          buildInfoOverride: const AppBuildInfo(
            buildTime: null,
            buildMode: 'RELEASE',
          ),
        );
        expect(reportText, contains('REstellar · REPORTE GLOBAL DE DIAGNÓSTICO'));
        expect(reportText, contains('Juan Carlos <juanc@restellar.app>'));
        expect(reportText, contains('Último error HTTP/Red: GET /api/health -> HTTP 503'));
        expect(reportText, contains('Historial de errores HTTP/Red recientes:'));
        expect(reportText, contains('GPS Y SEGUIMIENTO DE VIAJES'));
        expect(reportText, contains('MAPA INTERNO / EXTERNO Y PUENTE'));
        expect(reportText, contains('TRIPPER POD / BLE'));

        // Probar botón "Limpiar historial de errores" en SOPORTE Y DIAGNÓSTICO
        final clearErrorsBtn = find.byKey(
          const Key('settings_clear_diagnostic_errors_button'),
        );
        await tester.scrollUntilVisible(
          clearErrorsBtn,
          200,
          scrollable: mainScrollable,
        );
        expect(find.text('Limpiar historial de errores'), findsOneWidget);
        await tester.tap(clearErrorsBtn);
        await tester.pumpAndSettle();

        expect(syncService.lastErrorDetail, isNull);
        expect(syncService.recentNetworkErrors, isEmpty);
        expect(apiClient.lastHttpStatusCode, isNull);
        expect(apiClient.lastEndpoint, isNull);
        expect(apiClient.lastErrorAt, isNull);
        expect(authService.lastErrorMessage, isNull);

        final cleanedReport = await AppDiagnosticReportService.buildFullReport(
          settings: settings,
          authService: authService,
          syncService: syncService,
          buildInfoOverride: const AppBuildInfo(
            buildTime: null,
            buildMode: 'RELEASE',
          ),
        );
        expect(cleanedReport, isNot(contains('HTTP 503')));
        expect(
          cleanedReport,
          isNot(contains('Historial de errores HTTP/Red recientes:')),
        );
      },
    );
  });
}
