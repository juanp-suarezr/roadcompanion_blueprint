import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:road_companion/app/state/app_settings_service.dart';
import 'package:road_companion/app/state/app_settings_state.dart';
import 'package:road_companion/features/navigation/domain/entities/tripper_connection_state.dart';
import 'package:road_companion/features/navigation/domain/entities/tripper_device.dart';
import 'package:road_companion/features/navigation/domain/entities/tripper_gatt_info.dart';
import 'package:road_companion/features/navigation/domain/services/tripper_ble_service.dart';
import 'package:road_companion/features/navigation/domain/services/tripper_device_sorter.dart';
import 'package:road_companion/features/navigation/presentation/screens/tripper_diagnostic_screen.dart';

class _FakeScanBleService implements TripperBleService {
  final _stateCtrl = StreamController<TripperConnectionState>.broadcast();
  final _devicesCtrl = StreamController<List<TripperDevice>>.broadcast();
  final _gattCtrl = StreamController<List<TripperGattService>>.broadcast();
  final _logsCtrl = StreamController<String>.broadcast();
  final _errCtrl = StreamController<String?>.broadcast();

  final List<TripperDevice> _devices;

  _FakeScanBleService(this._devices);

  @override
  Stream<TripperConnectionState> get stateStream => _stateCtrl.stream;

  @override
  TripperConnectionState get currentState => TripperConnectionState.idle;

  @override
  Stream<List<TripperDevice>> get discoveredDevicesStream =>
      _devicesCtrl.stream;

  @override
  List<TripperDevice> get discoveredDevices => List.unmodifiable(_devices);

  @override
  Stream<List<TripperGattService>> get discoveredGattServicesStream =>
      _gattCtrl.stream;

  @override
  List<TripperGattService> get discoveredGattServices => const [];

  @override
  Stream<String> get diagnosticLogStream => _logsCtrl.stream;

  @override
  List<String> get diagnosticLogs => const [];

  @override
  Stream<String?> get scanErrorStream => _errCtrl.stream;

  @override
  String? get lastScanError => null;

  @override
  TripperDevice? get connectedDevice => null;

  @override
  bool get isConnecting => false;

  @override
  bool get isLocalDisconnectRequested => false;

  @override
  bool get isNavScreenActive => false;

  @override
  bool get isTestManeuverActive => false;

  @override
  String get currentConnectionPhase => 'ninguna';

  @override
  Future<bool> isBluetoothAvailable() async => true;

  void closeStreams() {
    _stateCtrl.close();
    _devicesCtrl.close();
    _gattCtrl.close();
    _logsCtrl.close();
    _errCtrl.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('TripperDeviceSorter - Ordenamiento inteligente de dispositivos BLE', () {
    test(
      'Ordena Mi Tripper primero (sin importar RSSI/mayúsculas/separadores), luego otros Tripper por RSSI y al final otros BLE',
      () {
        final headphones = TripperDevice.evaluate(
          id: 'AA:11:22:33:44:55',
          name: 'Galaxy Buds',
          rssi: -40,
        );
        final smartTv = TripperDevice.evaluate(
          id: 'BB:11:22:33:44:55',
          name: 'Samsung QLED TV',
          rssi: -65,
        );
        final otherTripperWeak = TripperDevice.evaluate(
          id: '00:60:37:11:22:33',
          name: 'RE_DISP',
          rssi: -76,
        );
        final otherTripperStrong = TripperDevice.evaluate(
          id: '00:60:37:AA:BB:CC',
          name: 'RE_DISP',
          rssi: -52,
        );
        final myTripperWeakSignal = TripperDevice.evaluate(
          id: '00-60-37-c8-f3-ad',
          name: 'RE_DISP',
          rssi: -88,
        );

        final sorted = TripperDeviceSorter.sortDiscoveredDevices(
          [
            headphones,
            otherTripperWeak,
            smartTv,
            myTripperWeakSignal,
            otherTripperStrong,
          ],
          activeMotorcycleTripperMac: ' 00:60:37:C8:F3:AD ',
        );

        expect(
          sorted.map((d) => d.id).toList(),
          equals([
            '00-60-37-c8-f3-ad', // 1. Mi Tripper (aunque tenga -88 dBm)
            '00:60:37:AA:BB:CC', // 2. Otro Tripper más fuerte (-52 dBm)
            '00:60:37:11:22:33', // 3. Otro Tripper más débil (-76 dBm)
            'AA:11:22:33:44:55', // 4. No-Tripper más fuerte (-40 dBm)
            'BB:11:22:33:44:55', // 5. No-Tripper más débil (-65 dBm)
          ]),
        );

        expect(
          TripperDeviceSorter.matchesSavedMac(
            myTripperWeakSignal,
            '00:60:37:C8:F3:AD',
          ),
          isTrue,
        );
        expect(
          TripperDeviceSorter.matchesSavedMac(
            otherTripperStrong,
            '00:60:37:C8:F3:AD',
          ),
          isFalse,
        );
      },
    );

    testWidgets(
      'TripperDiagnosticScreen muestra "Mi Tripper · StormBlue" primero y "Otro Tripper cercano" con su MAC visible',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final settings = AppSettingsState(AppSettingsService(prefs));
        await settings.updateMotorcycleProfile(
          customName: 'StormBlue',
          tripperMacAddress: '00:60:37:C8:F3:AD',
        );

        final otherDevice = TripperDevice.evaluate(
          id: 'CC:DD:EE:11:22:33',
          name: 'Audifonos BT',
          rssi: -45,
        );
        final otherTripper = TripperDevice.evaluate(
          id: '00:60:37:AA:BB:CC',
          name: 'RE_DISP',
          rssi: -50,
        );
        final myTripper = TripperDevice.evaluate(
          id: '00:60:37:c8:f3:ad',
          name: 'RE_DISP',
          rssi: -82,
        );

        final ble = _FakeScanBleService([otherDevice, otherTripper, myTripper]);

        tester.view.physicalSize = const Size(1080, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          ble.closeStreams();
          settings.dispose();
        });

        await tester.pumpWidget(
          AppSettingsScope(
            settings: settings,
            child: MaterialApp(
              theme: ThemeData.dark(),
              home: TripperDiagnosticScreen(
                bleService: ble,
                autoCheckHardware: false,
                developerModeOverride: false,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final myCard = find.byKey(
          const ValueKey('discovered_ble_device_00:60:37:c8:f3:ad'),
        );
        final otherTripperCard = find.byKey(
          const ValueKey('discovered_ble_device_00:60:37:AA:BB:CC'),
        );
        final otherBleCard = find.byKey(
          const ValueKey('discovered_ble_device_CC:DD:EE:11:22:33'),
        );

        await tester.scrollUntilVisible(
          myCard,
          250,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();

        expect(myCard, findsOneWidget);
        expect(otherTripperCard, findsOneWidget);
        expect(otherBleCard, findsOneWidget);

        // Verificar insignias visuales y MAC visible
        expect(find.text('Mi Tripper · StormBlue'), findsOneWidget);
        expect(find.text('Otro Tripper cercano'), findsOneWidget);
        expect(find.text('ID: 00:60:37:AA:BB:CC'), findsOneWidget);

        // Verificar orden visual arriba -> abajo: Mi Tripper < Otro Tripper < Otros BLE
        final yMy = tester.getTopLeft(myCard).dy;
        final yOtherTripper = tester.getTopLeft(otherTripperCard).dy;
        final yOtherBle = tester.getTopLeft(otherBleCard).dy;
        expect(yMy, lessThan(yOtherTripper));
        expect(yOtherTripper, lessThan(yOtherBle));
      },
    );
  });
}
