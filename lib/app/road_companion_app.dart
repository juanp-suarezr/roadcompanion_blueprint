import 'dart:async';
import 'package:flutter/material.dart';

import 'state/app_settings_state.dart';
import 'theme/app_theme.dart';
import '../core/network/sync_service.dart';
import '../features/entitlements/domain/entities/feature_key.dart';
import '../features/entitlements/domain/services/entitlement_service.dart';
import '../features/fuel_tracker/domain/services/trip_distance_tracker.dart';
import '../features/home/presentation/home_screen.dart';
import '../features/navigation/infrastructure/services/navigation_instruction_bridge.dart';
import '../features/navigation/infrastructure/services/tripper_reconnection_coordinator.dart';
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

class _RoadCompanionAppState extends State<RoadCompanionApp> {
  late final ImportedRouteState _routeState;

  @override
  void initState() {
    super.initState();
    _routeState = widget.routeState ?? ImportedRouteState();
    try {
      NavigationInstructionBridge.instance.start();
    } catch (_) {
      // Tolerar ausencia de canal nativo o fallos no fatales al iniciar el puente global
    }
    try {
      EntitlementService.instance.addListener(_syncAutoReconnectEntitlement);
      unawaited(_initializeEntitlementsAndReconnection());
    } catch (_) {
      // Tolerar fallos no fatales al cargar entitlements y dispositivos emparejados
    }
  }

  Future<void> _initializeEntitlementsAndReconnection() async {
    try {
      await EntitlementService.instance.initialize();
      await TripperReconnectionCoordinator.instance.initialize();
      _syncAutoReconnectEntitlement();
      await TripDistanceTracker.instance.initialize();
      unawaited(SyncService.instance.initialize());
    } catch (_) {
      // Tolerar entornos de prueba sin almacenamiento o plataforma nativa
    }
  }

  void _syncAutoReconnectEntitlement() {
    try {
      TripperReconnectionCoordinator.instance.autoReconnectEnabled =
          EntitlementService.instance.hasAccess(FeatureKey.autoReconnectBle);
    } catch (_) {}
  }

  @override
  void dispose() {
    try {
      EntitlementService.instance.removeListener(_syncAutoReconnectEntitlement);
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
              title: 'REstelar',
              debugShowCheckedModeBanner: false,
              themeMode: widget.settings.themeMode,
              theme: AppTheme.lightTheme,
              darkTheme: AppTheme.darkTheme,
              home: const HomeScreen(),
            );
          },
        ),
      ),
    );
  }
}
