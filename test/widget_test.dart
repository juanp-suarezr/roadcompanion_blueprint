import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:road_companion/app/road_companion_app.dart';
import 'package:road_companion/app/state/app_settings_service.dart';
import 'package:road_companion/app/state/app_settings_state.dart';
import 'package:road_companion/features/home/presentation/home_screen.dart';
import 'package:road_companion/features/navigation/infrastructure/services/navigation_instruction_bridge.dart';
import 'package:road_companion/features/navigation/presentation/navigation_screen.dart';
import 'package:road_companion/features/settings/presentation/settings_screen.dart';
import 'package:road_companion/features/trips/presentation/screens/my_trips_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late AppSettingsState settings;

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'rc_theme_mode': 'system',
      'rc_moto_brand': 'Royal Enfield',
      'rc_moto_model': 'Meteor 350',
      'rc_moto_custom_name': 'StormBlue',
    });
    final prefs = await SharedPreferences.getInstance();
    final service = AppSettingsService(prefs);
    settings = AppSettingsState(service);
  });

  Future<void> pumpApp(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(RoadCompanionApp(settings: settings));
    await tester.pumpAndSettle();
  }

  tearDown(() {
    NavigationInstructionBridge.instance.stop();
  });

  testWidgets(
    'RoadCompanionApp se inicializa, arranca el puente global y muestra la pantalla principal',
    (WidgetTester tester) async {
      await pumpApp(tester);

      // El puente unificado global debe quedar activo al iniciar la app
      expect(NavigationInstructionBridge.instance.isActive, isTrue);

      // Verificación de elementos clave de la identidad REstellar
      expect(find.text('REstellar'), findsWidgets);
      expect(find.text('NAVEGADOR DE RUTA COMPLEMENTARIO'), findsOneWidget);
      expect(find.text('LISTO PARA RODAR'), findsOneWidget);
      expect(find.text('Ir ahora'), findsOneWidget);
      expect(find.text('Pantalla externa: '), findsOneWidget);
      expect(find.text('No conectada'), findsOneWidget);
      expect(find.text('Cockpit'), findsOneWidget);
      expect(find.text('Planificador y mapa'), findsOneWidget);
      expect(find.text('Mis viajes'), findsOneWidget);
      expect(find.text('Motocicleta'), findsOneWidget);
      expect(find.byTooltip('Ajustes de la aplicación'), findsOneWidget);
    },
  );

  testWidgets(
    'Navega a Ir ahora y renderiza la pantalla de navegación rápida',
    (WidgetTester tester) async {
      await pumpApp(tester);

      final irAhoraCard = find.text('Ir ahora');
      expect(irAhoraCard, findsOneWidget);
      await tester.tap(irAhoraCard);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(
        find.text('Navegación rápida directa hacia tu destino'),
        findsOneWidget,
      );
      expect(find.text('Mi ubicación actual'), findsOneWidget);
    },
  );

  testWidgets(
    'Navega a la pantalla de navegación asistida y renderiza componentes demo (en Modo desarrollador)',
    (WidgetTester tester) async {
      settings.setDeveloperModeEnabled(true);
      await pumpApp(tester);

      // Abrir selector "Planificador y mapa" y elegir "Navegación interna"
      await tester.tap(find.text('Planificador y mapa'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Navegación interna'));
      await tester.pumpAndSettle();

      // Verificación de pantalla de navegación
      expect(find.byType(NavigationScreen), findsOneWidget);
      expect(find.text('Navegación'), findsOneWidget);
      expect(find.text('DEMO'), findsOneWidget);

      // Cambiar a la vista Demo
      await tester.tap(find.text('DEMO'));
      await tester.pumpAndSettle();

      expect(
        find.text('Esquema de calzada • No es mapa GPS real'),
        findsOneWidget,
      );
      expect(find.text('PROGRESO'), findsOneWidget);
      expect(find.text('Simular'), findsOneWidget);

      // Iniciar simulación y verificar que cambia a "Pausar"
      await tester.tap(find.text('Simular'));
      await tester.pump();
      expect(find.text('Pausar'), findsOneWidget);

      // Pausar simulación
      await tester.tap(find.text('Pausar'));
      await tester.pump();
      expect(find.text('Simular'), findsOneWidget);
    },
  );

  testWidgets(
    'Navega a Ajustes, cambia el tema y persiste el modo seleccionado',
    (WidgetTester tester) async {
      await pumpApp(tester);

      // Tocar el icono de ajustes en el encabezado
      await tester.tap(find.byTooltip('Ajustes de la aplicación'));
      await tester.pumpAndSettle();

      expect(find.byType(SettingsScreen), findsOneWidget);
      expect(find.text('Ajustes'), findsOneWidget);
      expect(find.text('NUBE Y RESPALDO'), findsOneWidget);
      expect(find.text('APARIENCIA'), findsOneWidget);
      expect(find.text('MOTOCICLETA'), findsOneWidget);
      expect(find.text('VOZ Y NAVEGACIÓN'), findsOneWidget);
      expect(find.text('INFORMACIÓN'), findsOneWidget);

      // En vista pública: Nube primero, sin DISPOSITIVOS, sin FUENTE DE NAVEGACIÓN y sin "Probar voz"
      expect(
        tester.getTopLeft(find.text('NUBE Y RESPALDO')).dy,
        lessThan(tester.getTopLeft(find.text('APARIENCIA')).dy),
      );
      expect(find.text('DISPOSITIVOS'), findsNothing);
      expect(find.text('FUENTE DE NAVEGACIÓN'), findsNothing);
      expect(find.text('Probar voz'), findsNothing);

      // Cambiar a modo Oscuro
      await tester.tap(find.text('Oscuro'));
      await tester.pumpAndSettle();

      expect(settings.themeMode, equals(ThemeMode.dark));

      // Cambiar a modo Claro
      await tester.tap(find.text('Claro'));
      await tester.pumpAndSettle();

      expect(settings.themeMode, equals(ThemeMode.light));

      // Cambiar de vuelta a Sistema
      await tester.tap(find.text('Sistema'));
      await tester.pumpAndSettle();

      expect(settings.themeMode, equals(ThemeMode.system));
    },
  );

  testWidgets('Permite editar y guardar el perfil de la motocicleta', (
    WidgetTester tester,
  ) async {
    await pumpApp(tester);

    // Abrir Ajustes
    await tester.tap(find.byTooltip('Ajustes de la aplicación'));
    await tester.pumpAndSettle();

    // Localizar campos de texto
    final customNameField = find.widgetWithText(TextField, 'StormBlue');
    expect(customNameField, findsOneWidget);

    // Modificar el nombre personalizado
    await tester.enterText(customNameField, 'StormBlue Stellar');
    await tester.pump();

    // Scroll hasta el botón si fuese necesario y guardar perfil
    final saveButton = find.text('Guardar perfil de motocicleta');
    await tester.ensureVisible(saveButton);
    await tester.tap(saveButton);
    await tester.pump();

    expect(settings.motorcycleCustomName, equals('StormBlue Stellar'));
    expect(find.text('Perfil de motocicleta actualizado.'), findsOneWidget);
  });

  testWidgets('Acceso a Mis viajes abre la pantalla real de historial de viajes', (
    WidgetTester tester,
  ) async {
    await pumpApp(tester);

    final misViajesFinder = find.text('Mis viajes');
    await tester.ensureVisible(misViajesFinder);
    await tester.tap(misViajesFinder);
    await tester.pumpAndSettle();

    expect(find.byType(MyTripsScreen), findsOneWidget);
    expect(find.text('HISTORIAL DE VIAJES · 0'), findsOneWidget);
    expect(find.text('LOGROS DE RUTA'), findsOneWidget);

    await tester.pageBack();
    await tester.pumpAndSettle();

    expect(find.byType(HomeScreen), findsOneWidget);
  });
}
