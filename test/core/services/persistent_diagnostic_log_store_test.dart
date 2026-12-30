import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:road_companion/core/services/app_build_info_service.dart';
import 'package:road_companion/core/services/app_diagnostic_report_service.dart';
import 'package:road_companion/core/services/persistent_diagnostic_log_store.dart';
import 'package:road_companion/features/bridge/domain/entities/bridge_source_type.dart';
import 'package:road_companion/features/bridge/infrastructure/services/bridge_native_channel.dart';
import 'package:road_companion/features/bridge/infrastructure/services/bridge_navigation_source.dart';
import 'package:road_companion/features/navigation/domain/entities/tripper_connection_state.dart';
import 'package:road_companion/features/navigation/domain/entities/tripper_device.dart';
import 'package:road_companion/features/navigation/domain/entities/tripper_gatt_info.dart';
import 'package:road_companion/features/navigation/domain/services/auto_navigation_source_arbiter.dart';
import 'package:road_companion/features/navigation/domain/services/navigation_diagnostic_logger.dart';
import 'package:road_companion/features/navigation/domain/services/tripper_ble_service.dart';
import 'package:road_companion/features/navigation/presentation/screens/tripper_diagnostic_screen.dart';

class _FakeEmptyBleService extends TripperBleService {
  final _stateCtrl = StreamController<TripperConnectionState>.broadcast();
  final _devCtrl = StreamController<List<TripperDevice>>.broadcast();
  final _gattCtrl = StreamController<List<TripperGattService>>.broadcast();
  final _logCtrl = StreamController<String>.broadcast();
  final _errCtrl = StreamController<String?>.broadcast();

  final List<String> _logs;
  int clearCalls = 0;

  _FakeEmptyBleService({List<String>? initialLogs})
      : _logs = List<String>.from(
          initialLogs ??
              const ['[16:00:00.000] Servicio Tripper BLE inicializado.'],
        );

  @override
  TripperConnectionState get currentState => TripperConnectionState.idle;

  @override
  TripperDevice? get connectedDevice => null;

  @override
  Stream<TripperConnectionState> get stateStream => _stateCtrl.stream;

  @override
  List<TripperDevice> get discoveredDevices => const [];

  @override
  Stream<List<TripperDevice>> get discoveredDevicesStream => _devCtrl.stream;

  @override
  List<TripperGattService> get discoveredGattServices => const [];

  @override
  Stream<List<TripperGattService>> get discoveredGattServicesStream =>
      _gattCtrl.stream;

  @override
  List<String> get diagnosticLogs => List.unmodifiable(_logs);

  @override
  Stream<String> get diagnosticLogStream => _logCtrl.stream;

  @override
  Stream<String?> get scanErrorStream => _errCtrl.stream;

  @override
  Future<bool> isBluetoothAvailable() async => false;

  @override
  Future<void> startScan({Duration timeout = const Duration(seconds: 15)}) async {}

  @override
  Future<void> stopScan() async {}

  @override
  Future<bool> connect(TripperDevice device) async => false;

  @override
  Future<void> disconnect() async {}

  @override
  Future<bool> sendManeuver(maneuver) async => false;

  @override
  void clearDiagnosticLogs() {
    clearCalls++;
    _logs.clear();
  }

  @override
  void clearDiscoveredDevices() {}

  @override
  String exportFullDiagnosticReport() => '';

  @override
  Future<bool> sendRawPacket(List<int> bytes) async => true;

  @override
  Future<bool> stopNavigation() async => true;

  Future<void> dispose() async {
    await _stateCtrl.close();
    await _devCtrl.close();
    await _gattCtrl.close();
    await _logCtrl.close();
    await _errCtrl.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    NavigationDiagnosticLogger.clearPipelineEntries();
    PersistentDiagnosticLogStore.resetInstance();
  });

  group('PersistentDiagnosticLogStore — FIFO 60/60 y retención 24h', () {
    test(
      'Respeta el tope estricto FIFO de 60 líneas BLE y 60 entradas Bridge y conserva fecha/hora YYYY-MM-DD HH:mm:ss',
      () async {
        final baseTime = DateTime(2026, 12, 30, 14, 0, 0);
        final store = PersistentDiagnosticLogStore.forTesting(
          clock: () => baseTime.add(const Duration(minutes: 10)),
        );

        // Insertar 75 líneas BLE (deben quedar las últimas 60: #16 .. #75)
        for (int i = 1; i <= 75; i++) {
          store.recordBleEvent(
            'NAV_WRITE_SUCCESS | giro #$i | hex=10 11 15',
            timestamp: baseTime.add(Duration(seconds: i)),
          );
        }

        // Insertar 75 entradas Bridge (deben quedar las últimas 60: #16 .. #75)
        for (int i = 1; i <= 75; i++) {
          store.recordBridgeEvent(
            packageName: 'com.waze',
            title: 'Waze',
            text: 'Evento #$i',
            status: 'unrecognized',
            tripperDisposition: 'rejected',
            availableExtras: const ['android.title', 'android.bigText'],
            timestamp: baseTime.add(Duration(seconds: i)),
          );
        }

        await store.flush(now: baseTime.add(const Duration(minutes: 10)));

        // Simular reinicio de app con una instancia nueva leyendo desde SharedPreferences
        final reloaded = PersistentDiagnosticLogStore.forTesting(
          clock: () => baseTime.add(const Duration(minutes: 15)),
        );
        final snap = await reloaded.getSnapshot(
          now: baseTime.add(const Duration(minutes: 15)),
        );

        expect(snap.bleEntries.length, equals(60));
        expect(snap.bridgeEntries.length, equals(60));

        // FIFO: las primeras 15 fueron descartadas
        expect(snap.bleEntries.first.message, contains('giro #16'));
        expect(snap.bleEntries.last.message, contains('giro #75'));
        expect(snap.bridgeEntries.first.message, contains('Evento #16'));
        expect(snap.bridgeEntries.last.message, contains('Evento #75'));
        expect(
          snap.bridgeEntries.last.message,
          contains('extras=[android.title, android.bigText]'),
        );

        // Formato completo YYYY-MM-DD HH:mm:ss
        final formattedBle = snap.bleEntries.first.formatLine();
        expect(
          formattedBle,
          matches(RegExp(r'^\[\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\] ')),
        );
        expect(formattedBle, startsWith('[2026-12-30 14:00:16] '));
      },
    );

    test(
      'Limpia automáticamente eventos mayores a 24 horas y conserva los de las últimas 24 horas',
      () async {
        final now = DateTime(2026, 12, 30, 16, 30, 0);
        final tooOld = now.subtract(const Duration(hours: 24, minutes: 5));
        final yesterdayValid = now.subtract(const Duration(hours: 18));
        final todayValid = now.subtract(const Duration(minutes: 10));

        final writer = PersistentDiagnosticLogStore.forTesting(
          clock: () => tooOld,
        );
        writer.recordBleEvent(
          'STATE=disconnected | code=8 (viejo >24h)',
          timestamp: tooOld,
        );
        writer.recordBridgeEvent(
          packageName: 'com.google.android.apps.maps',
          title: 'Viejo',
          text: 'Hace mas de 24h',
          status: 'ignored',
          tripperDisposition: 'rejected',
          availableExtras: const ['android.title'],
          timestamp: tooOld,
        );

        writer.setClockForTesting(() => yesterdayValid);
        writer.recordBleEvent(
          'STATE=connected | dev=RE_DISP (ayer válido)',
          timestamp: yesterdayValid,
        );
        writer.recordBridgeEvent(
          packageName: 'com.waze',
          title: '300 m',
          text: 'Gira a la derecha',
          status: 'parsed',
          tripperDisposition: 'sent',
          timestamp: yesterdayValid,
        );

        writer.setClockForTesting(() => todayValid);
        writer.recordBleEvent(
          'NAV_WRITE_SUCCESS | Giro derecha 300m',
          timestamp: todayValid,
        );
        await writer.flush(now: todayValid);

        // Al leer en `now`, lo de >24h debe haber sido podado automáticamente
        final reader = PersistentDiagnosticLogStore.forTesting(
          clock: () => now,
        );
        final snap = await reader.getSnapshot(now: now);

        expect(snap.bleEntries.length, equals(2));
        expect(
          snap.bleEntries.any((e) => e.message.contains('viejo >24h')),
          isFalse,
        );
        expect(snap.bleEntries.first.formatLine(), startsWith('[2026-12-29 22:30:00]'));
        expect(snap.bleEntries.last.formatLine(), startsWith('[2026-12-30 16:20:00]'));

        expect(snap.bridgeEntries.length, equals(1));
        expect(snap.bridgeEntries.first.message, contains('status=parsed'));
        expect(snap.bridgeEntries.first.message, contains('tripper=sent'));
      },
    );

    test(
      'AppDiagnosticReportService anexa "--- ÚLTIMA SESIÓN PERSISTIDA (máx. 24h) ---" tras reinicio con buffers vacíos',
      () async {
        final now = DateTime(2026, 12, 30, 16, 30, 0);
        final rideTime = DateTime(2026, 12, 30, 8, 15, 42);

        PersistentDiagnosticLogStore.resetInstance(clock: () => rideTime);
        PersistentDiagnosticLogStore.instance.recordBleEvent(
          'STATE=connected | dev=RE_DISP (00:60:37:C8:F3:AD)',
          timestamp: rideTime,
        );
        PersistentDiagnosticLogStore.instance.recordBleEvent(
          'NAV_WRITE_SUCCESS | Giro izquierda 250m | hex=10 11 14',
          timestamp: rideTime.add(const Duration(seconds: 12)),
        );

        // También validar la captura real desde BridgeNavigationSource (incluyendo extras en descarte)
        final bridgeSource = BridgeNavigationSource(
          arbiter: AutoNavigationSourceArbiter(),
        );
        bridgeSource.processNotificationEvent(
          BridgeNotificationEvent(
            source: BridgeSourceType.waze,
            title: 'Waze',
            text: 'Waze',
            availableExtras: const ['android.title', 'android.bigText', 'contentView'],
            timestamp: rideTime.add(const Duration(seconds: 20)),
          ),
        );
        await PersistentDiagnosticLogStore.instance.flush(
          now: rideTime.add(const Duration(seconds: 25)),
        );
        bridgeSource.dispose();

        // Simular cierre y reapertura de la app (buffers en memoria limpios/recién iniciados)
        NavigationDiagnosticLogger.clearPipelineEntries();
        PersistentDiagnosticLogStore.resetInstance(clock: () => now);
        final freshBle = _FakeEmptyBleService();
        addTearDown(freshBle.dispose);

        final report = await AppDiagnosticReportService.buildFullReport(
          bleService: freshBle,
          buildInfoOverride: AppBuildInfo(
            buildTime: now,
            buildMode: 'RELEASE',
          ),
          now: now,
        );

        expect(report, contains('--- ÚLTIMA SESIÓN PERSISTIDA (máx. 24h) ---'));
        expect(report, contains('[2026-12-30 08:15:42] STATE=connected'));
        expect(report, contains('NAV_WRITE_SUCCESS | Giro izquierda 250m'));
        expect(report, contains('pkg=com.waze'));
        expect(report, contains('status=unrecognized'));
        expect(report, contains('tripper=rejected'));
        expect(
          report,
          contains('extras=[android.title, android.bigText, contentView]'),
        );
      },
    );

    testWidgets(
      'Botón discreto "Limpiar logs" en TripperDiagnosticScreen borra memoria y disco',
      (tester) async {
        final now = DateTime(2026, 12, 30, 16, 30, 0);
        PersistentDiagnosticLogStore.resetInstance(clock: () => now);
        PersistentDiagnosticLogStore.instance.recordBleEvent(
          'STATE=connected | dev=RE_DISP',
          timestamp: now,
        );
        await PersistentDiagnosticLogStore.instance.flush(now: now);

        final fakeBle = _FakeEmptyBleService(
          initialLogs: ['[16:30:00.000] Evento BLE en memoria'],
        );
        addTearDown(fakeBle.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: TripperDiagnosticScreen(
              bleService: fakeBle,
              autoCheckHardware: false,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final clearBtn = find.byKey(const Key('clear_diagnostic_logs_button'));
        expect(clearBtn, findsOneWidget);
        expect(find.text('Limpiar logs'), findsOneWidget);

        await tester.ensureVisible(clearBtn);
        await tester.tap(clearBtn);
        await tester.pumpAndSettle();

        expect(fakeBle.clearCalls, equals(1));
        expect(fakeBle.diagnosticLogs, isEmpty);

        // Confirmar que también se borró de SharedPreferences (disco)
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getString(PersistentDiagnosticLogStore.storageKey), isNull);

        final snap = await PersistentDiagnosticLogStore.instance.getSnapshot(
          now: now,
        );
        expect(snap.isEmpty, isTrue);
      },
    );
  });
}
