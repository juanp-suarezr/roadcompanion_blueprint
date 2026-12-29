import 'package:flutter/material.dart';

import '../../../app/state/app_settings_state.dart';
import '../../../app/theme/app_colors.dart';
import '../../../core/widgets/app_build_info_widget.dart';
import '../../../core/widgets/road_header.dart';
import '../../bridge/presentation/screens/bridge_diagnostic_screen.dart';
import '../../entitlements/domain/services/cockpit_usage_quota_service.dart';
import '../../entitlements/presentation/screens/estela_pro_paywall_screen.dart';
import '../../fuel_tracker/presentation/screens/fuel_tracker_screen.dart';
import '../../fuel_tracker/presentation/screens/solo_cockpit_screen.dart';
import '../../itinerary/presentation/screens/quick_navigation_screen.dart';
import '../../itinerary/presentation/screens/trip_planner_screen.dart';
import '../../maintenance/presentation/screens/maintenance_screen.dart';
import '../../navigation/infrastructure/services/flutter_blue_plus_tripper_service.dart';
import '../../navigation/infrastructure/services/tripper_reconnection_coordinator.dart';
import '../../navigation/presentation/navigation_screen.dart';
import '../../navigation/presentation/screens/tripper_diagnostic_screen.dart';
import '../../navigation/presentation/widgets/tripper_connected_badge.dart';
import '../../navigation/presentation/widgets/tripper_quick_reconnect_card.dart';
import '../../places/presentation/screens/places_directory_screen.dart';
import '../../settings/presentation/motorcycle_screen.dart';
import '../../settings/presentation/settings_screen.dart';
import '../../trips/presentation/screens/my_trips_screen.dart';
import 'widgets/external_display_banner.dart';
import 'widgets/feature_badge.dart';
import 'widgets/home_grid_card.dart';
import 'widgets/home_section_header.dart';
import 'widgets/ready_to_ride_card.dart';

/// Pantalla principal de REstelar simplificada y unificada sin tarjetas duplicadas.
class HomeScreen extends StatelessWidget {
  final TripperReconnectionCoordinator? reconnectionCoordinator;
  final CockpitUsageQuotaService? cockpitQuotaService;

  const HomeScreen({
    super.key,
    this.reconnectionCoordinator,
    this.cockpitQuotaService,
  });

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

  Future<void> _showPlannerAndMapSelector(BuildContext context) async {
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) => _HomeSelectorSheet(
        title: 'Planificador y mapa',
        subtitle: 'Elige cómo deseas preparar o seguir tu recorrido.',
        options: [
          _SelectorOption(
            icon: Icons.alt_route_rounded,
            title: 'Planificador de viaje',
            subtitle: 'Rutas con varias paradas y envío a Maps o Waze',
            onTap: () {
              Navigator.of(sheetCtx).pop();
              _navigateTo(context, const TripPlannerScreen());
            },
          ),
          _SelectorOption(
            icon: Icons.navigation_outlined,
            title: 'Navegación interna',
            subtitle: 'Mapa local, rutas GPX y guía asistida sin datos',
            onTap: () {
              Navigator.of(sheetCtx).pop();
              _navigateTo(context, const NavigationScreen());
            },
          ),
        ],
      ),
    );
  }

  Future<void> _showTripperPodSelector(
    BuildContext context,
    String sourceDisplayName,
  ) async {
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) => _HomeSelectorSheet(
        title: 'Tripper Pod · Royal Enfield',
        subtitle: 'Gestiona la vinculación BLE o el puente con Maps y Waze.',
        options: [
          _SelectorOption(
            icon: Icons.bluetooth_searching_rounded,
            title: 'Laboratorio Tripper',
            subtitle: 'Vincular, reconectar y diagnosticar tu pod BLE',
            onTap: () {
              Navigator.of(sheetCtx).pop();
              _navigateTo(
                context,
                TripperDiagnosticScreen(
                  bleService: FlutterBluePlusTripperService(),
                ),
              );
            },
          ),
          _SelectorOption(
            icon: Icons.notifications_active_outlined,
            title: 'Modo Compañero',
            subtitle: 'Puente Google Maps y Waze · $sourceDisplayName',
            onTap: () {
              Navigator.of(sheetCtx).pop();
              _navigateTo(context, const BridgeDiagnosticScreen());
            },
          ),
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
            // 1. Encabezado principal con identidad de marca, estado sutil Tripper y Ajustes
            RoadHeader(
              onSettingsTap: () => _navigateTo(context, const SettingsScreen()),
              statusBadge: TripperConnectedStatusPill(
                coordinator: reconnectionCoordinator,
                onTap: () => _navigateTo(
                  context,
                  TripperDiagnosticScreen(
                    bleService: FlutterBluePlusTripperService(),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 6.0),

            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // 2. Hero compacto: acción protagonista única "Ir ahora" (sin duplicar en grid)
                  ReadyToRideCard(
                    primaryButtonLabel: 'Ir ahora',
                    primaryButtonIcon: Icons.near_me_rounded,
                    activeMotoName: settings.motorcycleCustomName,
                    onExploreNavigation: () =>
                        _navigateTo(context, const QuickNavigationScreen()),
                  ),
                  const SizedBox(height: 12.0),

                  // 3. Estado BLE único: reconexión rápida 1-toque o banner de pantalla externa
                  HomeTripperQuickReconnectSection(
                    coordinator: reconnectionCoordinator,
                    fallbackBanner: ExternalDisplayBanner(
                      onTap: () => _navigateTo(
                        context,
                        TripperDiagnosticScreen(
                          bleService: FlutterBluePlusTripperService(),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 20.0),

                  // 4. SECCIÓN 1 — NAVEGACIÓN Y RUTA (sin duplicar "Ir ahora" ni tarjeta extra)
                  const HomeSectionHeader(
                    title: 'NAVEGACIÓN Y RUTA',
                    icon: Icons.explore_outlined,
                  ),
                  const SizedBox(height: 10.0),
                  _buildTwoColumnRow(
                    ListenableBuilder(
                      listenable:
                          cockpitQuotaService ??
                          CockpitUsageQuotaService.instance,
                      builder: (context, _) {
                        final quota =
                            cockpitQuotaService ??
                            CockpitUsageQuotaService.instance;
                        return HomeGridCard(
                          icon: Icons.speed_rounded,
                          title: 'Cockpit',
                          subtitle: 'Tablero en vivo sin mapa',
                          badge: quota.isUnlimited
                              ? const FeatureBadge.pro()
                              : FeatureBadge.freeQuota(
                                  label: quota.homeBadgeLabel,
                                ),
                          onTap: () => _navigateTo(
                            context,
                            SoloCockpitScreen(
                              cockpitQuotaService: cockpitQuotaService,
                            ),
                          ),
                        );
                      },
                    ),
                    HomeGridCard(
                      icon: Icons.alt_route_rounded,
                      title: 'Planificador y mapa',
                      subtitle: 'Paradas, GPX y mapa local',
                      onTap: () => _showPlannerAndMapSelector(context),
                    ),
                  ),
                  const SizedBox(height: 10.0),
                  HomeWideCard(
                    icon: Icons.map_outlined,
                    title: 'Mis viajes',
                    subtitle: 'Historial, logros y bitácora de rutas',
                    onTap: () =>
                        _navigateTo(context, const MyTripsScreen()),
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
                      subtitle: 'Tanqueadas y consumo',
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
                    subtitle: 'Odómetro, perfil e intervalos de revisión',
                    onTap: () =>
                        _navigateTo(context, const MotorcycleScreen()),
                  ),
                  const SizedBox(height: 10.0),
                  HomeWideCard(
                    icon: Icons.storefront_outlined,
                    title: 'Directorio Motero',
                    subtitle: 'Talleres, hoteles y aliados recomendados',
                    onTap: () =>
                        _navigateTo(context, const PlacesDirectoryScreen()),
                  ),
                  const SizedBox(height: 20.0),

                  // 6. SECCIÓN 3 — SOLO ROYAL ENFIELD (tarjeta unificada Tripper Pod)
                  const HomeSectionHeader(
                    title: 'SOLO ROYAL ENFIELD',
                    icon: Icons.bluetooth_connected_rounded,
                    badge: FeatureBadge.royalEnfield(label: 'RE'),
                  ),
                  const SizedBox(height: 10.0),
                  HomeWideCard(
                    icon: Icons.bluetooth_searching_rounded,
                    title: 'Tripper Pod',
                    subtitle: 'Vincular pod BLE y puente Maps/Waze',
                    badge: const FeatureBadge.royalEnfield(),
                    accentColor: reAccent,
                    onTap: () {
                      if (settings.developerModeEnabled) {
                        _showTripperPodSelector(
                          context,
                          settings.selectedNavigationSource.displayName,
                        );
                      } else {
                        _navigateTo(
                          context,
                          TripperDiagnosticScreen(
                            bleService: FlutterBluePlusTripperService(),
                          ),
                        );
                      }
                    },
                  ),
                  const SizedBox(height: 20.0),

                  // 7. SECCIÓN 4 — PLAN RESTELAR
                  const HomeSectionHeader(
                    title: 'PLAN RESTELAR',
                    icon: Icons.workspace_premium_outlined,
                  ),
                  const SizedBox(height: 10.0),
                  HomeWideCard(
                    icon: Icons.workspace_premium_outlined,
                    title: 'REstelar Pro',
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

class _SelectorOption {
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  const _SelectorOption({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });
}

class _HomeSelectorSheet extends StatelessWidget {
  final String title;
  final String subtitle;
  final List<_SelectorOption> options;

  const _HomeSelectorSheet({
    required this.title,
    required this.subtitle,
    required this.options,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Container(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 24),
      decoration: BoxDecoration(
        color: isDark ? AppColors.stormNavy : Colors.white,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
        border: Border(
          top: BorderSide(
            color: isDark ? const Color(0xFF2B4B68) : const Color(0xFFD7DFE8),
          ),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              title,
              style: TextStyle(
                color: isDark
                    ? AppColors.whiteSurface
                    : AppColors.primaryTextLight,
                fontSize: 17,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              subtitle,
              style: TextStyle(
                color: isDark
                    ? AppColors.silver
                    : AppColors.secondaryTextLight,
                fontSize: 12.5,
              ),
            ),
            const SizedBox(height: 14),
            for (int i = 0; i < options.length; i++) ...[
              if (i > 0) const SizedBox(height: 10),
              HomeWideCard(
                icon: options[i].icon,
                title: options[i].title,
                subtitle: options[i].subtitle,
                onTap: options[i].onTap,
              ),
            ],
          ],
        ),
      ),
    );
  }
}
