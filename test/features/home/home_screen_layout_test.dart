import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:road_companion/app/road_companion_app.dart';
import 'package:road_companion/app/state/app_settings_service.dart';
import 'package:road_companion/app/state/app_settings_state.dart';
import 'package:road_companion/features/navigation/infrastructure/services/navigation_instruction_bridge.dart';

void main() {
  late AppSettingsState settings;

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'rc_theme_mode': 'dark',
      'rc_moto_brand': 'Royal Enfield',
      'rc_moto_model': 'Meteor 350',
      'rc_moto_custom_name': 'StormBlue',
    });
    final prefs = await SharedPreferences.getInstance();
    settings = AppSettingsState(AppSettingsService(prefs));
  });

  tearDown(() {
    NavigationInstructionBridge.instance.stop();
  });

  testWidgets(
    'HomeScreen renderiza las 4 secciones, badges PRO / RE · TRIPPER y Modo Compañero sin truncamiento ni overflow en 390x844',
    (tester) async {
      final errors = <FlutterErrorDetails>[];
      final previousOnError = FlutterError.onError;
      FlutterError.onError = (details) {
        errors.add(details);
        previousOnError?.call(details);
      };
      addTearDown(() => FlutterError.onError = previousOnError);

      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(RoadCompanionApp(settings: settings));
      await tester.pumpAndSettle();

      // Banner BLE actualizado (sin el texto antiguo "en desarrollo")
      expect(
        find.text('Conecta tu Tripper Pod para navegación giro a giro.'),
        findsOneWidget,
      );
      expect(
        find.text('Integración con pods de manillar en desarrollo.'),
        findsNothing,
      );

      // Sin tarjeta duplicada de Ajustes en el cuerpo (solo el engranaje del encabezado)
      expect(find.byTooltip('Ajustes de la aplicación'), findsOneWidget);
      expect(find.text('Ajustes'), findsNothing);

      // Sección 1: NAVEGACIÓN Y RUTA
      expect(find.text('NAVEGACIÓN Y RUTA'), findsOneWidget);
      expect(find.text('Ir ahora'), findsOneWidget);
      expect(find.text('Cockpit'), findsOneWidget);
      expect(find.text('Planificador'), findsOneWidget);
      expect(find.text('Mis viajes'), findsOneWidget);
      expect(find.text('Navegación interna'), findsOneWidget);

      // Desplazar para verificar secciones inferiores dentro del viewport 390x844
      await tester.scrollUntilVisible(
        find.text('MI MOTO'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('MI MOTO'), findsOneWidget);
      expect(find.text('StormBlue'), findsOneWidget);
      expect(find.text('Combustible'), findsOneWidget);
      expect(find.text('Mantenimiento'), findsOneWidget);
      expect(find.text('Motocicleta'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.text('SOLO ROYAL ENFIELD'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('SOLO ROYAL ENFIELD'), findsOneWidget);
      expect(find.text('RE'), findsOneWidget);
      expect(find.text('Laboratorio Tripper'), findsOneWidget);
      expect(find.text('Modo Compañero'), findsOneWidget);
      expect(find.text('RE · TRIPPER'), findsNWidgets(2));

      // Verificar que "Modo Compañero" cabe completo en su caja sin truncarse con "..."
      final modoCompaneroFinder = find.text('Modo Compañero');
      final modoWidget = tester.widget<Text>(modoCompaneroFinder);
      final modoBox = tester.renderObject<RenderBox>(modoCompaneroFinder);
      final painter = TextPainter(
        text: TextSpan(text: modoWidget.data, style: modoWidget.style),
        maxLines: modoWidget.maxLines,
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: modoBox.size.width + 1.0);
      expect(painter.didExceedMaxLines, isFalse);

      await tester.scrollUntilVisible(
        find.text('PLAN ESTELA'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('PLAN ESTELA'), findsOneWidget);
      expect(find.text('Estela Pro'), findsOneWidget);

      // Badges PRO presentes en las tarjetas correspondientes
      expect(find.text('PRO'), findsWidgets);

      // Ningún error de layout / RenderFlex overflow durante todo el renderizado y scroll
      expect(
        errors.where(
          (e) => e.exceptionAsString().contains('RenderFlex overflowed'),
        ),
        isEmpty,
      );
    },
  );
}
