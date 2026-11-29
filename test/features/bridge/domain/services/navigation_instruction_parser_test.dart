import 'package:road_companion/road_companion.dart';
import 'package:test/test.dart';

void main() {
  const parser = NavigationInstructionParser();
  final testDate = DateTime(2026, 10, 22, 14, 15, 0);

  group('NavigationInstructionParser - Pruebas Sintácticas de Referencia', () {
    // NOTA DE TRANSPARENCIA:
    // Estos casos validan el comportamiento sintáctico determinista del parser.
    // No constituyen garantía de concordancia idéntica con todas las versiones de
    // Google Maps o Waze hasta que se capturen volcados auténticos en el Samsung Galaxy A35.

    group('Extracción de distancias en español y unidades mixtas', () {
      test('procesa distancias en metros como «400 m» y «50 metros»', () {
        final result = parser.parse(
          rawTitle: 'Gira a la derecha',
          rawText: 'en 400 m',
          source: BridgeSourceType.googleMaps,
          receivedAt: testDate,
        );

        expect(result.distanceMeters, equals(400));
        expect(result.rawDistanceText, equals('en 400 m'));
        expect(result.maneuverType, equals(ManeuverType.right));
        expect(result.status, equals(BridgeInstructionStatus.recognized));
      });

      test(
        'procesa distancia con coma decimal «1,2 km» a exactamente 1200 metros',
        () {
          final result = parser.parse(
            rawTitle: 'En 1,2 km',
            rawText: 'Gira a la izquierda en Av. Caracas',
            source: BridgeSourceType.googleMaps,
            receivedAt: testDate,
          );

          expect(result.distanceMeters, equals(1200));
          expect(result.maneuverType, equals(ManeuverType.left));
          expect(result.destinationStreet, equals('Av. Caracas'));
          expect(result.status, equals(BridgeInstructionStatus.recognized));
        },
      );

      test(
        'procesa distancia con punto decimal «1.2 km» a exactamente 1200 metros',
        () {
          final result = parser.parse(
            rawTitle: 'En 1.2 km',
            rawText: 'Gira a la izquierda',
            source: BridgeSourceType.waze,
            receivedAt: testDate,
          );

          expect(result.distanceMeters, equals(1200));
          expect(result.maneuverType, equals(ManeuverType.left));
        },
      );

      test('procesa distancias enteras en kilómetros como «2 km»', () {
        final result = parser.parse(
          rawTitle: 'En 2 km',
          rawText: 'Continúa recto',
          source: BridgeSourceType.googleMaps,
          receivedAt: testDate,
        );

        expect(result.distanceMeters, equals(2000));
        expect(result.maneuverType, equals(ManeuverType.straight));
      });

      test('no inventa distancia si el texto carece de métricas numéricas', () {
        final result = parser.parse(
          rawTitle: 'Gira a la derecha',
          rawText: 'en Calle 100',
          source: BridgeSourceType.googleMaps,
          receivedAt: testDate,
        );

        expect(result.distanceMeters, isNull);
        expect(result.rawDistanceText, isNull);
        expect(result.maneuverType, equals(ManeuverType.right));
        expect(result.status, equals(BridgeInstructionStatus.recognized));
      });
    });

    group('Reconocimiento de maniobras en español', () {
      test('identifica giros a la izquierda (leve, normal, pronunciado)', () {
        final slight = parser.parse(
          rawText: 'En 300 m, mantente a la izquierda hacia Autopista Norte',
          source: BridgeSourceType.googleMaps,
          receivedAt: testDate,
        );
        expect(slight.maneuverType, equals(ManeuverType.slightLeft));

        final normal = parser.parse(
          rawText: 'Gira a la izquierda en Carrera 15',
          source: BridgeSourceType.googleMaps,
          receivedAt: testDate,
        );
        expect(normal.maneuverType, equals(ManeuverType.left));

        final sharp = parser.parse(
          rawText: 'Giro cerrado a la izquierda en 50 m',
          source: BridgeSourceType.waze,
          receivedAt: testDate,
        );
        expect(sharp.maneuverType, equals(ManeuverType.sharpLeft));
      });

      test('identifica giros a la derecha (leve, normal, pronunciado)', () {
        final slight = parser.parse(
          rawText: 'En 200 m, bifurcación a la derecha',
          source: BridgeSourceType.googleMaps,
          receivedAt: testDate,
        );
        expect(slight.maneuverType, equals(ManeuverType.slightRight));

        final normal = parser.parse(
          rawText: 'Doble a la derecha',
          source: BridgeSourceType.waze,
          receivedAt: testDate,
        );
        expect(normal.maneuverType, equals(ManeuverType.right));

        final sharp = parser.parse(
          rawText: 'Giro pronunciado a la derecha en 100 m',
          source: BridgeSourceType.googleMaps,
          receivedAt: testDate,
        );
        expect(sharp.maneuverType, equals(ManeuverType.sharpRight));
      });

      test('identifica cambio de sentido / retorno en U', () {
        final uturn1 = parser.parse(
          rawText: 'Haz un cambio de sentido en 150 m',
          source: BridgeSourceType.googleMaps,
          receivedAt: testDate,
        );
        expect(uturn1.maneuverType, equals(ManeuverType.uTurn));

        final uturn2 = parser.parse(
          rawText: 'Retorno en U-turn',
          source: BridgeSourceType.waze,
          receivedAt: testDate,
        );
        expect(uturn2.maneuverType, equals(ManeuverType.uTurn));
      });

      test('identifica rotondas con número de salida ordinal o cardinal', () {
        final r1 = parser.parse(
          rawText: 'En la rotonda, toma la 2ª salida hacia Av. El Dorado',
          source: BridgeSourceType.googleMaps,
          receivedAt: testDate,
        );
        expect(r1.maneuverType, equals(ManeuverType.roundabout));
        expect(r1.roundaboutExit, equals(2));

        final r2 = parser.parse(
          rawText: 'En la glorieta toma la salida 1',
          source: BridgeSourceType.waze,
          receivedAt: testDate,
        );
        expect(r2.maneuverType, equals(ManeuverType.roundabout));
        expect(r2.roundaboutExit, equals(1));

        final r3 = parser.parse(
          rawText: 'At the roundabout, take the 3rd exit',
          source: BridgeSourceType.googleMaps,
          receivedAt: testDate,
        );
        expect(r3.maneuverType, equals(ManeuverType.roundabout));
        expect(r3.roundaboutExit, equals(3));
      });

      test('identifica llegada al destino', () {
        final arr1 = parser.parse(
          rawText: 'Has llegado a tu destino',
          source: BridgeSourceType.googleMaps,
          receivedAt: testDate,
        );
        expect(arr1.maneuverType, equals(ManeuverType.arrive));
        expect(arr1.status, equals(BridgeInstructionStatus.recognized));

        final arr2 = parser.parse(
          rawText: 'Destino alcanzado',
          source: BridgeSourceType.waze,
          receivedAt: testDate,
        );
        expect(arr2.maneuverType, equals(ManeuverType.arrive));
      });

      test('identifica continuar recto', () {
        final straight = parser.parse(
          rawText: 'Continúa recto por Calle 26 durante 3 km',
          source: BridgeSourceType.googleMaps,
          receivedAt: testDate,
        );
        expect(straight.maneuverType, equals(ManeuverType.straight));
        expect(straight.status, equals(BridgeInstructionStatus.recognized));
      });
    });

    group('Seguridad y Manejo de Textos No Reconocidos o Incompletos', () {
      test('NO convierte texto desconocido en un giro recto por defecto', () {
        final unknownText = parser.parse(
          rawText: 'Precaución: radar fijo en la vía',
          source: BridgeSourceType.waze,
          receivedAt: testDate,
        );

        expect(unknownText.maneuverType, equals(ManeuverType.unknown));
        expect(
          unknownText.status,
          equals(BridgeInstructionStatus.unrecognized),
        );
      });

      test(
        'mensajes de estado de GPS y sesión se clasifican como unrecognized',
        () {
          final gps = parser.parse(
            rawTitle: 'Google Maps',
            rawText: 'Buscando señal GPS...',
            source: BridgeSourceType.googleMaps,
            receivedAt: testDate,
          );
          expect(gps.maneuverType, equals(ManeuverType.unknown));
          expect(gps.status, equals(BridgeInstructionStatus.unrecognized));

          final waze = parser.parse(
            rawTitle: 'Waze',
            rawText: 'Bienvenido a Waze — Sesión iniciada',
            source: BridgeSourceType.waze,
            receivedAt: testDate,
          );
          expect(waze.maneuverType, equals(ManeuverType.unknown));
          expect(waze.status, equals(BridgeInstructionStatus.unrecognized));
        },
      );

      test(
        'texto con distancia pero sin maniobra se clasifica como incomplete',
        () {
          final incomplete = parser.parse(
            rawText: 'en 400 m',
            source: BridgeSourceType.googleMaps,
            receivedAt: testDate,
          );

          expect(incomplete.distanceMeters, equals(400));
          expect(incomplete.maneuverType, equals(ManeuverType.unknown));
          expect(incomplete.status, equals(BridgeInstructionStatus.incomplete));
          expect(incomplete.isIncomplete, isTrue);
          expect(incomplete.isRecognized, isFalse);
        },
      );

      test(
        'entrada totalmente vacía se maneja de forma segura como unrecognized',
        () {
          final empty = parser.parse(
            rawTitle: null,
            rawText: '',
            rawSubText: '   ',
            source: BridgeSourceType.unknown,
            receivedAt: testDate,
          );

          expect(empty.maneuverType, equals(ManeuverType.unknown));
          expect(empty.status, equals(BridgeInstructionStatus.unrecognized));
        },
      );

      test(
        '«Waze — En ejecución. Toca para abrir.» y «Waze — Running. Tap to open.» NO se convierten en recto ni extraen vía falsa',
        () {
          final bannerEs = parser.parse(
            rawTitle: 'Waze',
            rawText: 'En ejecución. Toca para abrir.',
            source: BridgeSourceType.waze,
            receivedAt: testDate,
            availableExtras: const ['android.title', 'android.text'],
            remoteViewsTexts: const [],
          );

          expect(bannerEs.isAppRunningNotification, isTrue);
          expect(bannerEs.maneuverType, equals(ManeuverType.unknown));
          expect(bannerEs.status, equals(BridgeInstructionStatus.unrecognized));
          expect(bannerEs.destinationStreet, isNull);
          expect(bannerEs.distanceMeters, isNull);
          expect(bannerEs.isCompatibleWithTripper, isFalse);
          expect(bannerEs.discardReason, isNotNull);
          expect(
            bannerEs.availableExtras,
            equals(['android.title', 'android.text']),
          );

          final bannerEn = parser.parse(
            rawTitle: 'Waze',
            rawText: 'Running. Tap to open.',
            source: BridgeSourceType.waze,
            receivedAt: testDate,
          );
          expect(bannerEn.isAppRunningNotification, isTrue);
          expect(bannerEn.maneuverType, equals(ManeuverType.unknown));
          expect(bannerEn.isCompatibleWithTripper, isFalse);
        },
      );

      test(
        'Evidencia real Galaxy A35 (Google Maps): «Starting navigation», «Head north», «Rerouting» y tráfico se descartan; solo «Turn right — 600 m» es maniobra válida',
        () {
          final starting = parser.parseGoogleMaps(
            rawTitle: 'Starting navigation',
            rawText: '',
            receivedAt: testDate,
          );
          expect(starting.maneuverType, equals(ManeuverType.unknown));
          expect(starting.isCompatibleWithTripper, isFalse);
          expect(starting.discardReason, contains('Starting navigation'));

          final headNorth = parser.parseGoogleMaps(
            rawTitle: 'Head north',
            rawText: '200 m',
            receivedAt: testDate,
          );
          expect(headNorth.maneuverType, equals(ManeuverType.unknown));
          expect(headNorth.distanceMeters, isNull);
          expect(headNorth.isCompatibleWithTripper, isFalse);
          expect(headNorth.discardReason, contains('Head north'));

          final rerouting = parser.parseGoogleMaps(
            rawTitle: 'Rerouting',
            rawText: '',
            receivedAt: testDate,
          );
          expect(rerouting.maneuverType, equals(ManeuverType.unknown));
          expect(rerouting.isCompatibleWithTripper, isFalse);
          expect(rerouting.discardReason, contains('Rerouting'));

          final traffic = parser.parseGoogleMaps(
            rawTitle: 'Google Maps',
            rawText: 'Heavy traffic ahead — 5 min delay',
            receivedAt: testDate,
          );
          expect(traffic.maneuverType, equals(ManeuverType.unknown));
          expect(traffic.isCompatibleWithTripper, isFalse);

          final turnRight = parser.parseGoogleMaps(
            rawTitle: 'Turn right',
            rawText: '600 m',
            receivedAt: testDate,
            availableExtras: const ['android.title', 'android.text'],
          );
          expect(turnRight.maneuverType, equals(ManeuverType.right));
          expect(turnRight.distanceMeters, equals(600));
          expect(turnRight.status, equals(BridgeInstructionStatus.recognized));
          expect(turnRight.isCompatibleWithTripper, isTrue);
          expect(turnRight.discardReason, isNull);
        },
      );

      test(
        'reconoce frases reales de Waze y Google Maps en español latinoamericano',
        () {
          final wazeRight = parser.parse(
            rawTitle: '250 m',
            rawText: 'Gire a la derecha hacia Av. Paralela',
            source: BridgeSourceType.waze,
            receivedAt: testDate,
          );
          expect(wazeRight.maneuverType, equals(ManeuverType.right));
          expect(wazeRight.distanceMeters, equals(250));
          expect(wazeRight.destinationStreet, equals('Av. Paralela'));
          expect(wazeRight.isCompatibleWithTripper, isTrue);

          final wazeStraight = parser.parse(
            rawTitle: '1.5 km',
            rawText: 'Sigue derecho por Autopista del Café',
            source: BridgeSourceType.waze,
            receivedAt: testDate,
          );
          expect(wazeStraight.maneuverType, equals(ManeuverType.straight));
          expect(wazeStraight.distanceMeters, equals(1500));
          expect(wazeStraight.isCompatibleWithTripper, isTrue);

          final gmapsRoundabout = parser.parse(
            rawTitle: 'En 180 m, en la glorieta, tome la 2da salida',
            rawText: 'hacia Carrera 23',
            source: BridgeSourceType.googleMaps,
            receivedAt: testDate,
          );
          expect(gmapsRoundabout.maneuverType, equals(ManeuverType.roundabout));
          expect(gmapsRoundabout.roundaboutExit, equals(2));
          expect(gmapsRoundabout.distanceMeters, equals(180));
          expect(gmapsRoundabout.isCompatibleWithTripper, isTrue);
        },
      );

      test(
        'extrae maniobra y distancia de Waze desde RemoteViews cuando EXTRA_TITLE es solo "Waze" y EXTRA_TEXT está vacío',
        () {
          final wazeFromRemoteViews = parser.parseWaze(
            rawTitle: 'Waze',
            rawText: '',
            receivedAt: testDate,
            notificationKey: '0|com.waze|1001|null|10234',
            notificationCategory: 'navigation',
            availableExtras: const ['android.title', 'bigContentView'],
            remoteViewsTexts: const [
              'Waze',
              '300 m',
              'Derecha en Av. 30 de Agosto',
              'Cerrar',
            ],
          );

          expect(wazeFromRemoteViews.maneuverType, equals(ManeuverType.right));
          expect(wazeFromRemoteViews.distanceMeters, equals(300));
          expect(
            wazeFromRemoteViews.destinationStreet,
            equals('Av. 30 de Agosto'),
          );
          expect(wazeFromRemoteViews.isCompatibleWithTripper, isTrue);
          expect(wazeFromRemoteViews.isEmptyNotification, isFalse);
          expect(
            wazeFromRemoteViews.notificationKey,
            equals('0|com.waze|1001|null|10234'),
          );

          final wazeSharpLeftCo = parser.parseWaze(
            rawTitle: '150 mts',
            rawText: 'Fuerte a la izquierda hacia Cra. 7',
            receivedAt: testDate,
          );
          expect(wazeSharpLeftCo.maneuverType, equals(ManeuverType.sharpLeft));
          expect(wazeSharpLeftCo.distanceMeters, equals(150));
          expect(wazeSharpLeftCo.destinationStreet, equals('Cra. 7'));
          expect(wazeSharpLeftCo.isCompatibleWithTripper, isTrue);
        },
      );

      test(
        'diferencia notificación activa sin texto extraíble (isEmptyNotification=true, status=unrecognized) de evento STALE',
        () {
          final emptyNotif = parser.parseWaze(
            rawTitle: '',
            rawText: null,
            receivedAt: testDate,
            notificationKey: '0|com.waze|99|null|10234',
            notificationCategory: 'service',
            availableExtras: const ['contentView'],
            remoteViewsTexts: const ['Waze', 'Cerrar'],
          );

          expect(emptyNotif.isEmptyNotification, isTrue);
          expect(
            emptyNotif.status,
            equals(BridgeInstructionStatus.unrecognized),
          );
          expect(emptyNotif.isStale, isFalse);
          expect(emptyNotif.maneuverType, equals(ManeuverType.unknown));
          expect(emptyNotif.discardReason, contains('notification_text_empty'));
        },
      );

      test(
        'filtra banner de paquete "com.waze" y "Waze" marcándolo como banner genérico (appRunningOnly)',
        () {
          final pkgNotif = parser.parseWaze(
            rawTitle: 'Waze',
            rawText: 'com.waze',
            receivedAt: testDate,
            notificationKey: '0|com.waze|100|null|10234',
          );

          expect(pkgNotif.isUnrecognized, isTrue);
          expect(pkgNotif.isAppRunningNotification, isTrue);
          expect(pkgNotif.status, equals(BridgeInstructionStatus.unrecognized));
          expect(pkgNotif.discardReason, contains('segundo plano'));
          expect(pkgNotif.isCompatibleWithTripper, isFalse);
        },
      );

      test(
        'extrae distancias con preposición "a 500 m" y giros inmediatos "gira ahora"',
        () {
          final prepDistance = parser.parseWaze(
            rawTitle: 'a 500 m',
            rawText: 'Gira a la derecha por Calle 10',
            receivedAt: testDate,
          );
          expect(
            prepDistance.status,
            equals(BridgeInstructionStatus.recognized),
          );
          expect(prepDistance.distanceMeters, equals(500));
          expect(prepDistance.maneuverType, equals(ManeuverType.right));
          expect(prepDistance.destinationStreet, equals('Calle 10'));

          final immediateTurn = parser.parseWaze(
            rawTitle: 'Gira ahora a la izquierda',
            rawText: 'Av. Circunvalar',
            receivedAt: testDate,
          );
          expect(
            immediateTurn.status,
            equals(BridgeInstructionStatus.recognized),
          );
          expect(immediateTurn.distanceMeters, equals(0));
          expect(immediateTurn.maneuverType, equals(ManeuverType.left));
        },
      );
    });

    group('Casos Obligatorios de Interpretación de Google Maps (Sección 4)', () {
      test(
        '1. Reconoce salida y distancia de 700 m en «700 m · Take the Av. Circunvalar exit — 700 m — Arrive 1:54 PM»',
        () {
          final parsed = parser.parseGoogleMaps(
            rawTitle: '700 m · Take the Av. Circunvalar exit',
            rawText: '700 m',
            rawSubText: 'Arrive 1:54 PM',
            receivedAt: testDate,
          );
          expect(parsed.maneuverType, equals(ManeuverType.slightRight));
          expect(parsed.distanceMeters, equals(700));
          expect(parsed.destinationStreet, equals('Av. Circunvalar'));
          expect(parsed.status, equals(BridgeInstructionStatus.recognized));
          expect(parsed.isCompatibleWithTripper, isTrue);
          expect(parsed.isDestinationInfo, isFalse);

          // También si llega como texto combinado único
          final combined = parser.parseGoogleMaps(
            rawText:
                '700 m · Take the Av. Circunvalar exit — 700 m — Arrive 1:54 PM',
            receivedAt: testDate,
          );
          expect(combined.maneuverType, equals(ManeuverType.slightRight));
          expect(combined.distanceMeters, equals(700));
          expect(combined.destinationStreet, equals('Av. Circunvalar'));
          expect(combined.status, equals(BridgeInstructionStatus.recognized));
          expect(combined.isCompatibleWithTripper, isTrue);
          expect(combined.isDestinationInfo, isFalse);
        },
      );

      test(
        '2. Identifica notificación informativa de rumbo sin maniobra en «Head toward Vereda Montelargo — Arrive 1:51 PM»',
        () {
          final parsed = parser.parseGoogleMaps(
            rawTitle: 'Head toward Vereda Montelargo',
            rawSubText: 'Arrive 1:51 PM',
            receivedAt: testDate,
          );
          expect(parsed.maneuverType, equals(ManeuverType.unknown));
          expect(parsed.distanceMeters, isNull);
          expect(parsed.status, equals(BridgeInstructionStatus.unrecognized));
          expect(parsed.isDestinationInfo, isTrue);
          expect(parsed.isCompatibleWithTripper, isFalse);
          expect(parsed.discardReason, contains('Head toward'));

          final combined = parser.parseGoogleMaps(
            rawText: 'Head toward Vereda Montelargo — Arrive 1:51 PM',
            receivedAt: testDate,
          );
          expect(combined.maneuverType, equals(ManeuverType.unknown));
          expect(combined.distanceMeters, isNull);
          expect(combined.status, equals(BridgeInstructionStatus.unrecognized));
          expect(combined.isDestinationInfo, isTrue);
          expect(combined.isCompatibleWithTripper, isFalse);
        },
      );

      test(
        '3. Reconoce giro a la izquierda y distancia en «Turn left in 300 m»',
        () {
          final parsed = parser.parseGoogleMaps(
            rawText: 'Turn left in 300 m',
            receivedAt: testDate,
          );
          expect(parsed.maneuverType, equals(ManeuverType.left));
          expect(parsed.distanceMeters, equals(300));
          expect(parsed.status, equals(BridgeInstructionStatus.recognized));
          expect(parsed.isCompatibleWithTripper, isTrue);
        },
      );

      test(
        '4. Reconoce giro a la derecha y distancia en «Turn right in 500 m»',
        () {
          final parsed = parser.parseGoogleMaps(
            rawText: 'Turn right in 500 m',
            receivedAt: testDate,
          );
          expect(parsed.maneuverType, equals(ManeuverType.right));
          expect(parsed.distanceMeters, equals(500));
          expect(parsed.status, equals(BridgeInstructionStatus.recognized));
          expect(parsed.isCompatibleWithTripper, isTrue);
        },
      );

      test(
        '5. Reconoce continuar recto y distancia en «Continue straight for 2 km»',
        () {
          final parsed = parser.parseGoogleMaps(
            rawText: 'Continue straight for 2 km',
            receivedAt: testDate,
          );
          expect(parsed.maneuverType, equals(ManeuverType.straight));
          expect(parsed.distanceMeters, equals(2000));
          expect(parsed.status, equals(BridgeInstructionStatus.recognized));
          expect(parsed.isCompatibleWithTripper, isTrue);
        },
      );

      test(
        '6. Reconoce salida de glorieta en «Take the second exit at the roundabout»',
        () {
          final parsed = parser.parseGoogleMaps(
            rawText: 'Take the second exit at the roundabout',
            receivedAt: testDate,
          );
          expect(parsed.maneuverType, equals(ManeuverType.roundabout));
          expect(parsed.roundaboutExit, equals(2));
          expect(parsed.isRecognized, isTrue);

          final withDist = parser.parseGoogleMaps(
            rawTitle: 'In 250 m',
            rawText: 'At the roundabout, take the 3rd exit',
            receivedAt: testDate,
          );
          expect(withDist.maneuverType, equals(ManeuverType.roundabout));
          expect(withDist.roundaboutExit, equals(3));
          expect(withDist.distanceMeters, equals(250));
          expect(withDist.isCompatibleWithTripper, isTrue);
        },
      );

      test(
        '7. Evita generar instrucciones o distancias duplicadas cuando los campos vienen repetidos',
        () {
          final parsed = parser.parseGoogleMaps(
            rawTitle: 'Turn right in 500 m',
            rawText: 'Turn right in 500 m',
            rawSubText: '500 m',
            receivedAt: testDate,
          );
          expect(parsed.maneuverType, equals(ManeuverType.right));
          expect(parsed.distanceMeters, equals(500));
          expect(parsed.rawText, equals('Turn right in 500 m'));
          expect(
            parsed.rawText.contains('Turn right in 500 m — Turn right in 500 m'),
            isFalse,
          );
        },
      );

      test(
        '8. Notificaciones de llegada no generan maniobras ficticias y no confunden ETA con llegada',
        () {
          final arrival = parser.parseGoogleMaps(
            rawText: 'You have arrived at your destination',
            receivedAt: testDate,
          );
          expect(arrival.maneuverType, equals(ManeuverType.arrive));
          expect(arrival.status, equals(BridgeInstructionStatus.recognized));
          expect(arrival.distanceMeters, equals(0));
          expect(arrival.isCompatibleWithTripper, isTrue);

          final etaOnly = parser.parseGoogleMaps(
            rawTitle: 'Google Maps',
            rawSubText: 'Arrive 1:54 PM',
            receivedAt: testDate,
          );
          expect(etaOnly.maneuverType, equals(ManeuverType.unknown));
          expect(etaOnly.status, equals(BridgeInstructionStatus.unrecognized));
          expect(etaOnly.isCompatibleWithTripper, isFalse);
        },
      );

      test(
        'Reconoce expresiones adicionales: Continue onto, Turn left onto, Turn right onto, Keep left, Keep right, Merge onto',
        () {
          final cont = parser.parseGoogleMaps(
            rawTitle: 'In 500 m',
            rawText: 'Continue onto Carrera 7',
            receivedAt: testDate,
          );
          expect(cont.maneuverType, equals(ManeuverType.straight));
          expect(cont.destinationStreet, equals('Carrera 7'));
          expect(cont.distanceMeters, equals(500));

          final tl = parser.parseGoogleMaps(
            rawText: 'Turn left onto Calle 72 in 200 m',
            receivedAt: testDate,
          );
          expect(tl.maneuverType, equals(ManeuverType.left));
          expect(tl.destinationStreet, equals('Calle 72'));
          expect(tl.distanceMeters, equals(200));

          final tr = parser.parseGoogleMaps(
            rawText: 'Turn right onto Calle 100 in 400 m',
            receivedAt: testDate,
          );
          expect(tr.maneuverType, equals(ManeuverType.right));
          expect(tr.destinationStreet, equals('Calle 100'));
          expect(tr.distanceMeters, equals(400));

          final kl = parser.parseGoogleMaps(
            rawText: 'In 300 m, keep left',
            receivedAt: testDate,
          );
          expect(kl.maneuverType, equals(ManeuverType.slightLeft));
          expect(kl.distanceMeters, equals(300));

          final kr = parser.parseGoogleMaps(
            rawText: 'In 300 m, keep right',
            receivedAt: testDate,
          );
          expect(kr.maneuverType, equals(ManeuverType.slightRight));
          expect(kr.distanceMeters, equals(300));

          final merge = parser.parseGoogleMaps(
            rawTitle: 'In 600 m',
            rawText: 'Merge onto Autopista Norte',
            receivedAt: testDate,
          );
          expect(merge.maneuverType, equals(ManeuverType.slightRight));
          expect(merge.destinationStreet, equals('Autopista Norte'));
          expect(merge.distanceMeters, equals(600));
        },
      );
    });
  });
}
