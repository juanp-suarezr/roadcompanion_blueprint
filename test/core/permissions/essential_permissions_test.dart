import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:road_companion/app/state/app_settings_service.dart';
import 'package:road_companion/app/state/app_settings_state.dart';
import 'package:road_companion/core/permissions/essential_permissions_service.dart';
import 'package:road_companion/core/permissions/essential_permissions_sheet.dart';
import 'package:road_companion/features/bridge/infrastructure/services/bridge_native_channel.dart';
import 'package:road_companion/features/navigation/alerts/tripper_alert_channels.dart';
import 'package:road_companion/features/settings/presentation/settings_screen.dart';

class _FakePermissionsBackend implements EssentialPermissionsBackend {
  EssentialPermissionsSnapshot current;
  final bool iosMode;
  final List<EssentialPermissionType> requested = [];
  int checkCount = 0;

  _FakePermissionsBackend(this.current, {this.iosMode = false});

  @override
  bool get isSupportedPlatform => true;

  @override
  bool get isIosPlatform => iosMode;

  @override
  List<EssentialPermissionType> get relevantPermissions => iosMode
      ? EssentialPermissionsSnapshot.iosRelevantTypes
      : EssentialPermissionType.values;

  @override
  Future<EssentialPermissionsSnapshot> checkAll() async {
    checkCount += 1;
    return current;
  }

  @override
  Future<void> requestPermission(EssentialPermissionType type) async {
    requested.add(type);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('EssentialPermissionsService & Sheet - Permisos esenciales guiados', () {
    test(
      'Detecta permisos pendientes en arranque, respeta "Configurar después" y re-evalúa al activar',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final backend = _FakePermissionsBackend(
          const EssentialPermissionsSnapshot(
            backgroundBatteryGranted: false,
            bluetoothGranted: true,
            notificationAccessGranted: false,
            locationGpsGranted: true,
          ),
        );
        final service = EssentialPermissionsService(
          backend: backend,
          prefs: prefs,
        );

        expect(await service.shouldShowStartupPrompt(), isTrue);
        expect(service.snapshot.grantedCount, equals(2));
        expect(service.snapshot.pendingCount, equals(2));

        // Omitir por ahora ("Configurar después")
        await service.dismissForNow();
        expect(await service.shouldShowStartupPrompt(), isFalse);

        // Si el usuario activa todo, ya no quedan pendientes
        backend.current = const EssentialPermissionsSnapshot.allReady();
        await service.refresh();
        expect(service.snapshot.allGranted, isTrue);
        expect(service.snapshot.grantedCount, equals(4));

        service.dispose();
      },
    );

    testWidgets(
      'Checklist muestra estados Activo/Pendiente, dispara Activar y se actualiza en vivo al volver con AppLifecycleState.resumed',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final backend = _FakePermissionsBackend(
          const EssentialPermissionsSnapshot(
            backgroundBatteryGranted: false,
            bluetoothGranted: true,
            notificationAccessGranted: false,
            locationGpsGranted: true,
          ),
        );
        final service = EssentialPermissionsService(
          backend: backend,
          prefs: prefs,
        );
        addTearDown(service.dispose);

        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(),
            home: Scaffold(
              body: Builder(
                builder: (ctx) => Center(
                  child: ElevatedButton(
                    onPressed: () => showEssentialPermissionsSheet(
                      ctx,
                      service: service,
                      showSkipButton: true,
                    ),
                    child: const Text('Abrir checklist'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Abrir checklist'));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('essential_permissions_sheet')), findsOneWidget);
        expect(find.text('2/4 activos'), findsOneWidget);
        expect(find.text('Configurar después'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('activate_perm_backgroundBattery')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('activate_perm_notificationAccess')),
          findsOneWidget,
        );
        // Los que ya están activos no muestran botón Activar
        expect(
          find.byKey(const ValueKey('activate_perm_bluetooth')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('activate_perm_locationGps')),
          findsNothing,
        );

        // Tocar Activar en Segundo plano y batería
        await tester.tap(
          find.byKey(const ValueKey('activate_perm_backgroundBattery')),
        );
        await tester.pumpAndSettle();
        expect(
          backend.requested,
          contains(EssentialPermissionType.backgroundBattery),
        );

        // Simular que el usuario concedió ambos permisos en Ajustes de Android y volvió a la app
        backend.current = const EssentialPermissionsSnapshot.allReady();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();

        expect(find.text('4/4 activos'), findsOneWidget);
        expect(find.text('¡Todo listo!'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('activate_perm_backgroundBattery')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('activate_perm_notificationAccess')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'SettingsScreen muestra "Estado de permisos y segundo plano" y abre el checklist al pulsar el botón',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final settings = AppSettingsState(AppSettingsService(prefs));
        final backend = _FakePermissionsBackend(
          const EssentialPermissionsSnapshot(
            backgroundBatteryGranted: false,
            bluetoothGranted: true,
            notificationAccessGranted: true,
            locationGpsGranted: false,
          ),
        );
        final permsService = EssentialPermissionsService(
          backend: backend,
          prefs: prefs,
        );
        addTearDown(() {
          settings.dispose();
          permsService.dispose();
        });

        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          AppSettingsScope(
            settings: settings,
            child: MaterialApp(
              theme: ThemeData.dark(),
              home: SettingsScreen(permissionsService: permsService),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final cardFinder = find.byKey(const Key('settings_permissions_card'));
        await tester.scrollUntilVisible(
          cardFinder,
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();

        expect(cardFinder, findsOneWidget);
        expect(find.text('Estado de permisos y segundo plano'), findsOneWidget);
        expect(find.text('2 pendientes'), findsOneWidget);

        await tester.tap(
          find.byKey(const Key('settings_open_permissions_btn')),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('essential_permissions_sheet')),
          findsOneWidget,
        );
        expect(find.text('Permisos esenciales para rodar'), findsOneWidget);
      },
    );

    testWidgets(
      'En iOS muestra únicamente Bluetooth y GPS con nota de mapa interno (sin pendientes imposibles de Android)',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final iosBackend = _FakePermissionsBackend(
          const EssentialPermissionsSnapshot(
            backgroundBatteryGranted: true,
            bluetoothGranted: false,
            notificationAccessGranted: true,
            locationGpsGranted: true,
            relevantTypes: EssentialPermissionsSnapshot.iosRelevantTypes,
          ),
          iosMode: true,
        );
        final service = EssentialPermissionsService(
          backend: iosBackend,
          prefs: prefs,
        );
        addTearDown(service.dispose);

        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(),
            home: Scaffold(
              body: Builder(
                builder: (ctx) => Center(
                  child: ElevatedButton(
                    onPressed: () => showEssentialPermissionsSheet(
                      ctx,
                      service: service,
                      showSkipButton: true,
                    ),
                    child: const Text('Abrir iOS'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Abrir iOS'));
        await tester.pumpAndSettle();

        expect(find.text('1/2 activos'), findsOneWidget);
        expect(find.byKey(const ValueKey('perm_item_bluetooth')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('perm_item_locationGps')),
          findsOneWidget,
        );
        // Nunca debe mostrar permisos exclusivos de Android en iOS
        expect(
          find.byKey(const ValueKey('perm_item_backgroundBattery')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('perm_item_notificationAccess')),
          findsNothing,
        );
        // Muestra nota clara sobre mapa interno hacia el Tripper Pod en iOS
        expect(
          find.byKey(const Key('ios_tripper_internal_map_note')),
          findsOneWidget,
        );
        expect(find.textContaining('mapa interno de REstelar'), findsOneWidget);

        // Al conceder Bluetooth, pasa a 2/2 activos
        iosBackend.current = const EssentialPermissionsSnapshot.allReady(
          relevantTypes: EssentialPermissionsSnapshot.iosRelevantTypes,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        expect(find.text('2/2 activos'), findsOneWidget);
        expect(find.text('¡Todo listo!'), findsOneWidget);
      },
    );

    test(
      'Canales exclusivos de Android (BridgeNativeChannel y TripperAlertChannels) no lanzan MissingPluginException en iOS',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        try {
          final bridge = BridgeNativeChannel();
          expect(
            await bridge.checkNotificationPermission(),
            equals(BridgePermissionStatus.unknown),
          );
          expect(await bridge.openNotificationAccessSettings(), isFalse);
          expect(await bridge.isListenerConnected(), isFalse);
          expect(await bridge.getSelectedSourcePackage(), isNull);
          await bridge.clearNativeCache();
          await bridge.syncActiveNotifications();
          await bridge.setSelectedSourcePackage('com.waze');

          final sub = bridge.notificationStream.listen((_) {});
          await sub.cancel();

          final alertsChannel = TripperAlertChannels();
          expect(await alertsChannel.readNativeEnabledFallback(), isNull);
          await alertsChannel.setEnabled(true);
          expect(alertsChannel.isListening, isFalse);
          await alertsChannel.setEnabled(false);
          alertsChannel.dispose();
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );
  });
}
