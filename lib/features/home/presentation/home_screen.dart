import 'package:flutter/material.dart';

import '../../../app/state/app_settings_state.dart';
import '../../../core/widgets/app_build_info_widget.dart';
import '../../../core/widgets/road_header.dart';
import '../../bridge/presentation/screens/bridge_diagnostic_screen.dart';
import '../../entitlements/presentation/screens/estela_pro_paywall_screen.dart';
import '../../fuel_tracker/presentation/screens/fuel_tracker_screen.dart';
import '../../fuel_tracker/presentation/screens/solo_cockpit_screen.dart';
import '../../itinerary/presentation/screens/quick_navigation_screen.dart';
import '../../itinerary/presentation/screens/trip_planner_screen.dart';
import '../../maintenance/presentation/screens/maintenance_screen.dart';
import '../../navigation/infrastructure/services/flutter_blue_plus_tripper_service.dart';
import '../../navigation/presentation/navigation_screen.dart';
import '../../navigation/presentation/screens/tripper_diagnostic_screen.dart';
import '../../navigation/presentation/widgets/tripper_quick_reconnect_card.dart';
import '../../placeholder/presentation/coming_soon_screen.dart';
import '../../settings/presentation/settings_screen.dart';
import 'widgets/external_display_banner.dart';
import 'widgets/feature_badge.dart';
import 'widgets/home_grid_card.dart';
import 'widgets/home_section_header.dart';
import 'widgets/ready_to_ride_card.dart';

/// Pantalla principal de REstelar organizada en secciones agrupadas y grids compactos.
class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key});

  void _navigateTo(BuildContext context, Widget screen) {
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => screen));
  }

  Widget _buildTwoColumnRow(Widget left, Widget right) {
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: left),
          const SizedBox(width: 10.0),
          Expanded(child: right),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final settings = AppSettingsScope.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final proAccent = isDark
        ? const Color(0xFFF59E0B)
        : const Color(0xFFB45309);
    final reAccent = isDark
        ? const Color(0xFFE05A6D)
        : const Color(0xFFBE123C);

    return Scaffold(
      body: SafeArea(
        child: ListView(
          padding: EdgeInsets.zero,
          children: [
            // 1. Encabezado principal con identidad de marca y engranaje a Ajustes
            RoadHeader(
              onSettingsTap: () => _navigateTo(context, const SettingsScreen()),
            ),
            const SizedBox(height: 6.0),

            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // 2. Hero compacto y acción protagonista hacia Cockpit
                  ReadyToRideCard(
                    primaryButtonLabel: 'Abrir Cockpit',
                    primaryButtonIcon: Icons.speed_rounded,
                    onExploreNavigation: () =>
                        _navigateTo(context, const SoloCockpitScreen()),
                  ),
                  const SizedBox(height: 12.0),

                  // 3. Banner de pantalla externa y tarjeta de reconexión rápida BLE
                  ExternalDisplayBanner(
                    onTap: () => _navigateTo(
                      context,
                      TripperDiagnosticScreen(
                        bleService: FlutterBluePlusTripperService(),
                      ),
                    ),
                  ),
                  const HomeTripperQuickReconnectSection(),
                  const SizedBox(height: 20.0),

                  // 4. SECCIÓN 1 — NAVEGACIÓN Y RUTA
                  const HomeSectionHeader(
                    title: 'NAVEGACIÓN Y RUTA',
                    icon: Icons.explore_outlined,
                  ),
                  const SizedBox(height: 10.0),
                  _buildTwoColumnRow(
                    HomeGridCard(
                      icon: Icons.near_me_rounded,
                      title: 'Ir ahora',
                      subtitle: 'Ruta rápida con Maps o Waze',
                      onTap: () =>
                          _navigateTo(context, const QuickNavigationScreen()),
                    ),
                    HomeGridCard(
                      icon: Icons.speed_rounded,
                      title: 'Cockpit',
                      subtitle: 'Tablero en vivo sin mapa',
                      badge: const FeatureBadge.pro(),
                      onTap: () =>
                          _navigateTo(context, const SoloCockpitScreen()),
                    ),
                  ),
                  const SizedBox(height: 10.0),
                  _buildTwoColumnRow(
                    HomeGridCard(
                      icon: Icons.alt_route_rounded,
                      title: 'Planificador',
                      subtitle: 'Rutas con varias paradas',
                      onTap: () =>
                          _navigateTo(context, const TripPlannerScreen()),
                    ),
                    HomeGridCard(
                      icon: Icons.map_outlined,
                      title: 'Mis viajes',
                      subtitle: 'Historial y bitácora de rutas',
                      onTap: () => _navigateTo(
                        context,
                        const ComingSoonScreen(
                          title: 'Mis viajes',
                          description:
                              'Próximamente podrás registrar, guardar y revivir tus recorridos favoritos con métricas completas de ruta.',
                          icon: Icons.map_outlined,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10.0),
                  HomeWideCard(
                    icon: Icons.navigation_outlined,
                    title: 'Navegación interna',
                    subtitle: 'Mapa local sin datos',
                    onTap: () => _navigateTo(context, const NavigationScreen()),
                  ),
                  const SizedBox(height: 20.0),

                  // 5. SECCIÓN 2 — MI MOTO
                  HomeSectionHeader(
                    title: 'MI MOTO',
                    icon: Icons.two_wheeler_rounded,
                    trailingText: settings.motorcycleCustomName,
                  ),
                  const SizedBox(height: 10.0),
                  _buildTwoColumnRow(
                    HomeGridCard(
                      icon: Icons.local_gas_station_outlined,
                      title: 'Combustible',
                      subtitle: 'Tanqueadas y consumo real',
                      badge: const FeatureBadge.pro(),
                      onTap: () =>
                          _navigateTo(context, const FuelTrackerScreen()),
                    ),
                    HomeGridCard(
                      icon: Icons.build_circle_outlined,
                      title: 'Mantenimiento',
                      subtitle: '500 km, aceite y SOAT',
                      onTap: () =>
                          _navigateTo(context, const MaintenanceScreen()),
                    ),
                  ),
                  const SizedBox(height: 10.0),
                  HomeWideCard(
                    icon: Icons.two_wheeler,
                    title: 'Motocicleta',
                    subtitle: 'Perfil, apodo y datos de tu moto',
                    onTap: () => _navigateTo(context, const SettingsScreen()),
                  ),
                  const SizedBox(height: 20.0),

                  // 6. SECCIÓN 3 — SOLO ROYAL ENFIELD
                  const HomeSectionHeader(
                    title: 'SOLO ROYAL ENFIELD',
                    icon: Icons.bluetooth_connected_rounded,
                    badge: FeatureBadge.royalEnfield(label: 'RE'),
                  ),
                  const SizedBox(height: 10.0),
                  HomeWideCard(
                    icon: Icons.bluetooth_searching_rounded,
                    title: 'Laboratorio Tripper',
                    subtitle: 'Vincular y diagnosticar pod BLE',
                    badge: const FeatureBadge.royalEnfield(),
                    accentColor: reAccent,
                    onTap: () => _navigateTo(
                      context,
                      TripperDiagnosticScreen(
                        bleService: FlutterBluePlusTripperService(),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10.0),
                  HomeWideCard(
                    icon: Icons.notifications_active_outlined,
                    title: 'Modo Compañero',
                    subtitle:
                        'Puente Google Maps y Waze · ${settings.selectedNavigationSource.displayName}',
                    badge: const FeatureBadge.royalEnfield(),
                    accentColor: reAccent,
                    onTap: () =>
                        _navigateTo(context, const BridgeDiagnosticScreen()),
                  ),
                  const SizedBox(height: 20.0),

                  // 7. SECCIÓN 4 — PLAN ESTELA
                  const HomeSectionHeader(
                    title: 'PLAN ESTELA',
                    icon: Icons.workspace_premium_outlined,
                  ),
                  const SizedBox(height: 10.0),
                  HomeWideCard(
                    icon: Icons.workspace_premium_outlined,
                    title: 'Estela Pro',
                    subtitle: 'Auto-reconexión, tramos GPS y analítica',
                    badge: const FeatureBadge.pro(),
                    accentColor: proAccent,
                    highlighted: true,
                    onTap: () =>
                        _navigateTo(context, const EstelaProPaywallScreen()),
                  ),
                  const SizedBox(height: 18.0),
                  const Center(child: AppBuildInfoWidget()),
                  const SizedBox(height: 24.0),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
