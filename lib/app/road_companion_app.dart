import 'dart:async';
import 'package:flutter/material.dart';

import 'state/app_settings_state.dart';
import 'theme/app_theme.dart';
import '../core/network/auth_service.dart';
import '../core/network/sync_service.dart';
import '../domain/entities/coordinates.dart';
import '../features/beta_gate/beta_gate_config.dart';
import '../features/beta_gate/beta_gate_wrapper.dart';
import '../features/entitlements/domain/entities/feature_key.dart';
import '../features/entitlements/domain/services/entitlement_service.dart';
import '../features/fuel_tracker/domain/services/fuel_analytics_service.dart';
import '../features/fuel_tracker/domain/services/fuel_tracker_service.dart';
import '../features/fuel_tracker/domain/services/trip_distance_tracker.dart';
import '../features/home/presentation/home_screen.dart';
import '../features/maintenance/domain/services/maintenance_service.dart';
import '../features/navigation/alerts/tripper_alert_channels.dart';
import '../features/navigation/alerts/tripper_weather_alert_monitor.dart';
import '../features/navigation/domain/entities/destination.dart';
import '../features/navigation/domain/shared_location_parser.dart';
import '../features/navigation/infrastructure/services/flutter_blue_plus_tripper_service.dart';
import '../features/navigation/infrastructure/services/internal_navigation_session_manager.dart';
import '../features/navigation/infrastructure/services/navigation_instruction_bridge.dart';
import '../features/navigation/infrastructure/services/shared_location_intent_service.dart';
import '../features/navigation/infrastructure/services/tripper_reconnection_coordinator.dart';
import '../features/navigation/presentation/navigation_screen.dart';
import '../features/navigation/presentation/state/imported_route_state.dart';

/// Aplicación raíz de REstelar — Navegador de ruta complementario.
///
/// Configura el tema dinámico (Sistema / Claro / Oscuro), el estado de rutas
/// importadas en memoria y monta la pantalla principal [HomeScreen].
class RoadCompanionApp extends StatefulWidget {
  final AppSettingsState settings;
  final ImportedRouteState? routeState;

  const RoadCompanionApp({super.key, required this.settings, this.routeState});

  @override
  State<RoadCompanionApp> createState() => _RoadCompanionAppState();
}

/// Alias para la clase de aplicación con el nombre oficial de marca REstelar.
typedef REstelarApp = RoadCompanionApp;
typedef EstelaApp = RoadCompanionApp;

class _RoadCompanionAppState extends State<RoadCompanionApp>
    with WidgetsBindingObserver {
  final GlobalKey<NavigatorState> _navigatorKey = GlobalKey<NavigatorState>();
  final GlobalKey<ScaffoldMessengerState> _scaffoldMessengerKey =
      GlobalKey<ScaffoldMessengerState>();
  final SharedLocationParser _sharedLocationParser = SharedLocationParser();
  StreamSubscription<String>? _sharedLocationSub;
  late final ImportedRouteState _routeState;
  String? _lastAutoSelectedTripperMac;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _routeState = widget.routeState ?? ImportedRouteState();
    try {
      NavigationInstructionBridge.instance.start();
    } catch (_) {
      // Tolerar ausencia de canal nativo o fallos no fatales al iniciar el puente global
    }
    try {
      final alertsEnabled = widget.settings.enableTripperAlerts;
      unawaited(TripperAlertChannels.instance.setEnabled(alertsEnabled));
      TripperWeatherAlertMonitor.instance.setEnabled(alertsEnabled);
    } catch (_) {
      // Aislamiento total: si falla la capa de alertas, la navegación continúa intacta
    }
    try {
      _sharedLocationSub = SharedLocationIntentService.instance.sharedTextStream
          .listen(
            (rawText) => unawaited(_handleIncomingSharedLocation(rawText)),
            onError: (_) {},
          );
      unawaited(SharedLocationIntentService.instance.start());
    } catch (_) {
      // Tolerar ausencia de canal nativo de Share Intent en tests
    }
    try {
      SyncService.instance.configureAutoSync(
        settings: widget.settings,
        isActiveRideProvider: () {
          try {
            return InternalNavigationSessionManager.instance.isNavigating ||
                FlutterBluePlusTripperService().isNavScreenActive;
          } catch (_) {
            return false;
          }
        },
      );
      AuthService.instance.addListener(_onAuthStateChanged);
      TripDistanceTracker.instance.setActiveMotorcycleProvider(() {
        final active = widget.settings.activeMotorcycle;
        return ActiveMotorcycleSnapshot(
          id: active.id,
          name: active.shortLabel,
        );
      });
      TripperReconnectionCoordinator.instance.addListener(
        _onTripperConnectionUpdated,
      );
      EntitlementService.instance.addListener(_syncAutoReconnectEntitlement);
      unawaited(_initializeEntitlementsAndReconnection());
    } catch (_) {
      // Tolerar fallos no fatales al cargar entitlements y dispositivos emparejados
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final isResumed = state == AppLifecycleState.resumed;
    SyncService.instance.setAppInForeground(isResumed);
    if (isResumed) {
      unawaited(SyncService.instance.triggerSyncIfStale(force: true));
    }
  }

  void _onAuthStateChanged() {
    try {
      if (AuthService.instance.hasCloudToken) {
        unawaited(SyncService.instance.triggerSyncIfStale(force: true));
      }
    } catch (_) {}
  }

  Future<void> _initializeEntitlementsAndReconnection() async {
    try {
      await EntitlementService.instance.initialize();
      await TripperReconnectionCoordinator.instance.initialize();
      _syncAutoReconnectEntitlement();
      _onTripperConnectionUpdated();
      await TripDistanceTracker.instance.initialize();
      await FuelTrackerService.instance.initialize();
      FuelTrackerService.instance.setActiveMotorcycleId(
        widget.settings.activeMotorcycleId,
      );
      await FuelAnalyticsService.instance.initialize();
      await FuelAnalyticsService.instance.seedOdometerFromMotoIfEmpty(
        widget.settings.activeMotorcycle.odometerKm,
      );
      await MaintenanceService.instance.initialize();
      if (MaintenanceService.instance.motoProfile !=
          widget.settings.activeMotorcycle) {
        await MaintenanceService.instance.updateMotoProfile(
          widget.settings.activeMotorcycle,
        );
      }
      await AuthService.instance.initialize();
      await SyncService.instance.initialize();
      unawaited(SyncService.instance.triggerSyncIfStale(force: true));
    } catch (_) {
      // Tolerar entornos de prueba sin almacenamiento o plataforma nativa
    }
  }

  void _onTripperConnectionUpdated() {
    try {
      final coordinator = TripperReconnectionCoordinator.instance;
      if (!coordinator.isConnected) {
        _lastAutoSelectedTripperMac = null;
        return;
      }
      final connectedMac =
          coordinator.bleService.connectedDevice?.id ??
          coordinator.primaryDevice?.deviceId;
      final normalized = connectedMac?.trim().toUpperCase();
      if (normalized == null ||
          normalized.isEmpty ||
          normalized == _lastAutoSelectedTripperMac) {
        return;
      }
      _lastAutoSelectedTripperMac = normalized;
      unawaited(_autoSelectMotorcycleByMac(normalized));
    } catch (_) {}
  }

  Future<void> _autoSelectMotorcycleByMac(String mac) async {
    try {
      final matched = await widget.settings.selectMotorcycleByTripperMac(mac);
      if (matched == null) return;
      TripDistanceTracker.instance.updateActiveTripMotorcycle(
        matched.id,
        matched.shortLabel,
      );
      if (MaintenanceService.instance.isInitialized) {
        await MaintenanceService.instance.updateMotoProfile(matched);
      }
      FuelTrackerService.instance.setActiveMotorcycleId(matched.id);
    } catch (_) {}
  }

  void _syncAutoReconnectEntitlement() {
    try {
      TripperReconnectionCoordinator.instance.autoReconnectEnabled =
          EntitlementService.instance.hasAccess(FeatureKey.autoReconnectBle);
    } catch (_) {}
  }

  Future<void> _handleIncomingSharedLocation(String rawText) async {
    try {
      final result = await _sharedLocationParser.parseDetailed(rawText);
      if (!mounted) return;
      final loc = result.location;
      if (loc == null) {
        final msg =
            result.errorMessage ??
            'No se encontraron coordenadas válidas en el enlace compartido.';
        _scaffoldMessengerKey.currentState?.showSnackBar(
          SnackBar(
            content: Text(msg),
            behavior: SnackBarBehavior.floating,
          ),
        );
        return;
      }

      final (lat, lng, label) = loc;
      final destination = Destination(
        id: 'shared_${DateTime.now().millisecondsSinceEpoch}',
        title: (label != null && label.trim().isNotEmpty)
            ? label.trim()
            : 'Destino compartido',
        subtitle: '${lat.toStringAsFixed(5)}, ${lng.toStringAsFixed(5)}',
        coordinates: Coordinates(lat, lng),
        category: 'shared_location',
      );

      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _navigatorKey.currentState?.push(
          MaterialPageRoute(
            builder: (_) => NavigationScreen(
              initialMode: NavigationScreenMode.realMap,
              initialDestination: destination,
            ),
          ),
        );
      });
    } catch (_) {}
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _sharedLocationSub?.cancel();
    _sharedLocationSub = null;
    _sharedLocationParser.dispose();
    try {
      AuthService.instance.removeListener(_onAuthStateChanged);
      SyncService.instance.clearAutoSyncConfiguration();
      EntitlementService.instance.removeListener(_syncAutoReconnectEntitlement);
      TripperReconnectionCoordinator.instance.removeListener(
        _onTripperConnectionUpdated,
      );
    } catch (_) {}
    if (widget.routeState == null) {
      _routeState.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AppSettingsScope(
      settings: widget.settings,
      child: ImportedRouteScope(
        routeState: _routeState,
        child: ListenableBuilder(
          listenable: widget.settings,
          builder: (context, _) {
            return MaterialApp(
              navigatorKey: _navigatorKey,
              scaffoldMessengerKey: _scaffoldMessengerKey,
              title: 'REstelar',
              debugShowCheckedModeBanner: false,
              themeMode: widget.settings.themeMode,
              theme: AppTheme.lightTheme,
              darkTheme: AppTheme.darkTheme,
              home: BetaGateConfig.isBetaBuild
                  ? const BetaGateWrapper(child: HomeScreen())
                  : const HomeScreen(),
            );
          },
        ),
      ),
    );
  }
}
