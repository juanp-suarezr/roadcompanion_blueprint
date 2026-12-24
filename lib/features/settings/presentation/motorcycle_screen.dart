import 'dart:async';
import 'package:flutter/material.dart';

import '../../../app/state/app_settings_state.dart';
import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_adaptive_colors.dart';
import '../../../app/theme/app_typography.dart';
import '../../fuel_tracker/domain/services/fuel_analytics_service.dart';
import '../../fuel_tracker/domain/services/fuel_tracker_service.dart';
import '../../fuel_tracker/presentation/widgets/adjust_odometer_sheet.dart';
import '../../maintenance/domain/entities/moto_profile.dart';
import '../../maintenance/domain/services/maintenance_service.dart';
import '../../navigation/infrastructure/services/tripper_reconnection_coordinator.dart';
import '../domain/services/motorcycle_brands_service.dart';

/// Pantalla centralizada de **Motocicleta**: gestiona el garaje multi-moto,
/// el odómetro actual (`OdometerAnchor`), la ficha completa de la moto activa
/// (Apodo, Marca parametrizable con opción "Otra marca...", Modelo, Color, Año
/// y MAC opcional del Tripper Pod) y los intervalos de mantenimiento (`MotoProfile`).
class MotorcycleScreen extends StatefulWidget {
  final FuelAnalyticsService? analyticsService;
  final MaintenanceService? maintenanceService;
  final MotorcycleBrandsService? brandsService;
  final String? Function()? connectedTripperMacProvider;

  const MotorcycleScreen({
    super.key,
    this.analyticsService,
    this.maintenanceService,
    this.brandsService,
    this.connectedTripperMacProvider,
  });

  @override
  State<MotorcycleScreen> createState() => _MotorcycleScreenState();
}

class _MotorcycleScreenState extends State<MotorcycleScreen> {
  AppAdaptiveColors get _c => AppAdaptiveColors.of(context);
  static const String _otherBrandOption = '__other_brand__';

  late final FuelAnalyticsService _analytics;
  late final MaintenanceService _maintenance;
  late final MotorcycleBrandsService _brandsService;

  // Controladores del perfil e intervalos (MotoProfile)
  late MotoBrandPreset _preset;
  late bool _hasFirstService;
  bool _expandReIntervals = false;
  bool _hasEditedProfile = false;
  late final TextEditingController _profileModelCtrl;
  late final TextEditingController _firstKmCtrl;
  late final TextEditingController _recurringKmCtrl;
  late final TextEditingController _chainKmCtrl;
  String? _profileError;

  // Controladores de la ficha de motocicleta (Apodo, Marca, Modelo, Color, Año)
  final GlobalKey<FormFieldState<String>> _brandFieldKey =
      GlobalKey<FormFieldState<String>>();
  late final TextEditingController _customNameCtrl;
  late final TextEditingController _customBrandCtrl;
  late final TextEditingController _identityModelCtrl;
  late final TextEditingController _colorCtrl;
  late final TextEditingController _yearCtrl;
  late final TextEditingController _plateCtrl;
  late final TextEditingController _tripperMacCtrl;
  String _selectedBrandDropdown = 'Royal Enfield';
  String? _loadedActiveMotoId;
  bool _identityInitialized = false;
  bool _savingIdentity = false;
  String? _identityError;

  @override
  void initState() {
    super.initState();
    _analytics = widget.analyticsService ?? FuelAnalyticsService.instance;
    _maintenance = widget.maintenanceService ?? MaintenanceService.instance;
    _brandsService = widget.brandsService ?? MotorcycleBrandsService.instance;

    _profileModelCtrl = TextEditingController();
    _firstKmCtrl = TextEditingController();
    _recurringKmCtrl = TextEditingController();
    _chainKmCtrl = TextEditingController();

    _customNameCtrl = TextEditingController();
    _customBrandCtrl = TextEditingController();
    _identityModelCtrl = TextEditingController();
    _colorCtrl = TextEditingController();
    _yearCtrl = TextEditingController();
    _plateCtrl = TextEditingController();
    _tripperMacCtrl = TextEditingController();

    _syncFieldsFromProfile(_maintenance.motoProfile);

    _analytics.addListener(_onServiceChanged);
    _maintenance.addListener(_onServiceChanged);
    _brandsService.addListener(_onBrandsChanged);
    unawaited(_bootstrap());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final settings = AppSettingsScope.maybeOf(context);
    final activeId = settings?.activeMotorcycleId;
    if (!_identityInitialized ||
        (activeId != null && activeId != _loadedActiveMotoId)) {
      _loadIdentityFromState(settings);
      _identityInitialized = true;
      _loadedActiveMotoId = activeId;
    }
  }

  void _loadIdentityFromState(AppSettingsState? settings) {
    final profile = settings?.activeMotorcycle ?? _maintenance.motoProfile;

    _customNameCtrl.text = settings?.motorcycleCustomName ?? profile.displayName;
    _identityModelCtrl.text = settings?.motorcycleModel ?? profile.modelName;
    _colorCtrl.text = settings?.motorcycleColor ?? profile.color ?? '';
    final year = settings?.motorcycleYear ?? profile.modelYear;
    _yearCtrl.text = year != null ? year.toString() : '';
    _plateCtrl.text = settings?.motorcyclePlate ?? profile.plate ?? '';
    _tripperMacCtrl.text =
        settings?.motorcycleTripperMac ?? profile.tripperMacAddress ?? '';

    final initialBrand = settings?.motorcycleBrand ?? profile.brand;
    _applyBrandSelection(initialBrand);
    _brandFieldKey.currentState?.didChange(_selectedBrandDropdown);

    if (settings != null && !_hasEditedProfile) {
      _syncFieldsFromProfile(profile);
    }
  }

  String? _resolveConnectedTripperMac() {
    if (widget.connectedTripperMacProvider != null) {
      return MotoProfile.normalizeMac(widget.connectedTripperMacProvider!());
    }
    try {
      final coordinator = TripperReconnectionCoordinator.instance;
      final mac =
          coordinator.bleService.connectedDevice?.id ??
          coordinator.primaryDevice?.deviceId;
      return MotoProfile.normalizeMac(mac);
    } catch (_) {
      return null;
    }
  }

  void _applyBrandSelection(String? rawBrand) {
    final clean = rawBrand?.trim() ?? '';
    if (clean.isEmpty) {
      _selectedBrandDropdown = 'Royal Enfield';
      _customBrandCtrl.clear();
      return;
    }
    final matched = _brandsService.matchExistingBrandName(clean);
    if (matched != null) {
      _selectedBrandDropdown = matched;
      _customBrandCtrl.clear();
    } else if (clean.toLowerCase() == 'otra moto') {
      _selectedBrandDropdown = _otherBrandOption;
      _customBrandCtrl.clear();
    } else {
      _selectedBrandDropdown = _otherBrandOption;
      _customBrandCtrl.text = clean;
    }
  }

  Future<void> _bootstrap() async {
    try {
      if (!_analytics.isInitialized) {
        await _analytics.initialize();
      }
      if (!_maintenance.isInitialized) {
        await _maintenance.initialize();
      }
      if (!_brandsService.isInitialized) {
        await _brandsService.initialize();
      }
      if (mounted && !_hasEditedProfile) {
        final settings = AppSettingsScope.maybeRead(context);
        final activeProfile =
            settings?.activeMotorcycle ?? _maintenance.motoProfile;
        if (settings != null &&
            activeProfile.odometerKm != null &&
            _analytics.odometerAnchor == null) {
          await _analytics.seedOdometerFromMotoIfEmpty(
            activeProfile.odometerKm,
          );
        }
        if (!mounted) return;
        setState(() {
          _syncFieldsFromProfile(activeProfile);
          if (_selectedBrandDropdown == _otherBrandOption &&
              _customBrandCtrl.text.trim().isNotEmpty) {
            final matched = _brandsService.matchExistingBrandName(
              _customBrandCtrl.text,
            );
            if (matched != null) {
              _selectedBrandDropdown = matched;
              _customBrandCtrl.clear();
            }
          }
        });
      }
    } catch (_) {
      // Tolerar entornos de prueba sin almacenamiento nativo
    }
  }

  void _syncFieldsFromProfile(MotoProfile profile) {
    _preset = profile.brandPreset;
    _hasFirstService = profile.hasFirstService;
    _profileModelCtrl.text = profile.modelName;
    _firstKmCtrl.text = profile.firstServiceKm.toStringAsFixed(0);
    _recurringKmCtrl.text = profile.recurringServiceIntervalKm.toStringAsFixed(
      0,
    );
    _chainKmCtrl.text = profile.chainIntervalKm.toStringAsFixed(0);
  }

  void _onServiceChanged() {
    if (mounted) setState(() {});
  }

  void _onBrandsChanged() {
    if (!mounted) return;
    if (_selectedBrandDropdown != _otherBrandOption) {
      final matched = _brandsService.matchExistingBrandName(
        _selectedBrandDropdown,
      );
      if (matched != null) {
        _selectedBrandDropdown = matched;
      }
    }
    setState(() {});
  }

  @override
  void dispose() {
    _analytics.removeListener(_onServiceChanged);
    _maintenance.removeListener(_onServiceChanged);
    _brandsService.removeListener(_onBrandsChanged);
    _profileModelCtrl.dispose();
    _firstKmCtrl.dispose();
    _recurringKmCtrl.dispose();
    _chainKmCtrl.dispose();
    _customNameCtrl.dispose();
    _customBrandCtrl.dispose();
    _identityModelCtrl.dispose();
    _colorCtrl.dispose();
    _yearCtrl.dispose();
    _plateCtrl.dispose();
    _tripperMacCtrl.dispose();
    super.dispose();
  }

  Future<void> _openAdjustOdometerSheet() async {
    if (!_analytics.isInitialized) {
      await _analytics.initialize();
    }
    if (!mounted) return;
    final anchor = await showAdjustOdometerSheet(
      context,
      analyticsService: _analytics,
    );
    if (anchor != null && mounted) {
      final settings = AppSettingsScope.maybeRead(context);
      if (settings != null) {
        await settings.updateMotorcycleProfile(odometerKm: anchor.odometerKm);
        await _maintenance.updateMotoProfile(settings.activeMotorcycle);
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Odómetro actualizado a ${anchor.odometerKm.toStringAsFixed(1)} km.',
          ),
          backgroundColor: AppColors.deepBlue,
        ),
      );
    }
  }

  void _applyPreset(MotoBrandPreset preset) {
    final defaults = preset == MotoBrandPreset.royalEnfield
        ? MotoProfile.royalEnfieldDefault()
        : MotoProfile.generalDefault();
    setState(() {
      _hasEditedProfile = true;
      _preset = preset;
      _hasFirstService = defaults.hasFirstService;
      _profileModelCtrl.text = defaults.modelName;
      _firstKmCtrl.text = defaults.firstServiceKm.toStringAsFixed(0);
      _recurringKmCtrl.text = defaults.recurringServiceIntervalKm
          .toStringAsFixed(0);
      _chainKmCtrl.text = defaults.chainIntervalKm.toStringAsFixed(0);
      if (preset == MotoBrandPreset.royalEnfield) {
        _expandReIntervals = false;
      }
      _profileError = null;
    });
  }

  Future<void> _saveMotoProfile() async {
    final model = _profileModelCtrl.text.trim();
    final firstKm = double.tryParse(
      _firstKmCtrl.text.trim().replaceAll(',', '.'),
    );
    final recurringKm = double.tryParse(
      _recurringKmCtrl.text.trim().replaceAll(',', '.'),
    );
    final chainKm = double.tryParse(
      _chainKmCtrl.text.trim().replaceAll(',', '.'),
    );

    if (model.isEmpty) {
      setState(() => _profileError = 'Ingresa el nombre o modelo de la moto.');
      return;
    }
    if (_hasFirstService && (firstKm == null || firstKm <= 0)) {
      setState(
        () => _profileError = 'Ingresa un kilometraje válido para 1.ª revisión.',
      );
      return;
    }
    if (recurringKm == null || recurringKm <= 0) {
      setState(
        () => _profileError = 'Ingresa un intervalo válido para revisiones.',
      );
      return;
    }
    if (chainKm == null || chainKm <= 0) {
      setState(
        () => _profileError = 'Ingresa un intervalo válido para cadena.',
      );
      return;
    }

    final settings = AppSettingsScope.maybeRead(context);
    if (settings != null) {
      await settings.updateMotorcycleProfile(
        model: model,
        brandPreset: _preset,
        hasFirstService: _hasFirstService,
        firstServiceKm: firstKm ?? 500.0,
        recurringServiceIntervalKm: recurringKm,
        chainIntervalKm: chainKm,
      );
      await _maintenance.updateMotoProfile(settings.activeMotorcycle);
    } else {
      final current = _maintenance.motoProfile;
      final updated = current.copyWith(
        brandPreset: _preset,
        modelName: model,
        hasFirstService: _hasFirstService,
        firstServiceKm: firstKm ?? 500.0,
        recurringServiceIntervalKm: recurringKm,
        chainIntervalKm: chainKm,
      );
      await _maintenance.updateMotoProfile(updated);
    }
    if (!mounted) return;
    final updatedProfile =
        settings?.activeMotorcycle ?? _maintenance.motoProfile;
    setState(() {
      _profileError = null;
      _hasEditedProfile = false;
      _identityModelCtrl.text = model;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Perfil de moto guardado (${updatedProfile.brandPreset.displayLabel} · ${updatedProfile.modelName}).',
        ),
        backgroundColor: AppColors.deepBlue,
      ),
    );
  }

  Future<void> _saveIdentity() async {
    final isCustomBrand = _selectedBrandDropdown == _otherBrandOption;
    final rawBrand = isCustomBrand
        ? _customBrandCtrl.text.trim()
        : _selectedBrandDropdown.trim();
    final model = _identityModelCtrl.text.trim();
    final colorText = _colorCtrl.text.trim();
    final yearRaw = _yearCtrl.text.trim();
    final plateNormalized = MotoProfile.normalizePlate(_plateCtrl.text);
    final macNormalized = MotoProfile.normalizeMac(_tripperMacCtrl.text);

    if (rawBrand.length < 2) {
      setState(
        () => _identityError =
            'Selecciona una marca o escribe una nueva (mín. 2 caracteres).',
      );
      return;
    }
    if (model.isEmpty) {
      setState(() => _identityError = 'Ingresa el modelo de tu motocicleta.');
      return;
    }

    int? parsedYear;
    if (yearRaw.isNotEmpty) {
      parsedYear = int.tryParse(yearRaw);
      if (parsedYear == null || parsedYear < 1950 || parsedYear > 2100) {
        setState(
          () => _identityError = 'Ingresa un año válido (ej. 2027).',
        );
        return;
      }
    }

    if (plateNormalized != null && !MotoProfile.isValidPlate(plateNormalized)) {
      setState(
        () => _identityError =
            'Formato de placa inválido (usa ABC12D o ABC123).',
      );
      return;
    }

    setState(() {
      _savingIdentity = true;
      _identityError = null;
    });

    try {
      String finalBrand = rawBrand;
      if (isCustomBrand) {
        finalBrand = await _brandsService.registerCustomBrand(rawBrand);
      }

      if (!mounted) return;

      // Sincronizar y persistir en disco la moto activa del garaje (AppSettingsState)
      final settings = AppSettingsScope.maybeRead(context);
      if (settings != null) {
        await settings.updateMotorcycleProfile(
          brand: finalBrand,
          model: model,
          customName: _customNameCtrl.text,
          color: colorText,
          modelYear: parsedYear,
          clearModelYear: yearRaw.isEmpty,
          plate: plateNormalized,
          clearPlate: plateNormalized == null,
          tripperMacAddress: macNormalized,
          clearTripperMac: macNormalized == null,
        );
        await _maintenance.updateMotoProfile(settings.activeMotorcycle);
      } else {
        final currentProfile = _maintenance.motoProfile;
        final updatedProfile = currentProfile.copyWith(
          nickname: _customNameCtrl.text.trim(),
          brand: finalBrand,
          modelName: model,
          color: colorText.isEmpty ? null : colorText,
          modelYear: yearRaw.isEmpty ? null : parsedYear,
          plate: plateNormalized,
          tripperMacAddress: macNormalized,
        );
        await _maintenance.updateMotoProfile(updatedProfile);
      }

      if (!mounted) return;
      setState(() {
        _savingIdentity = false;
        _profileModelCtrl.text = model;
        final matched = _brandsService.matchExistingBrandName(finalBrand);
        if (matched != null) {
          _selectedBrandDropdown = matched;
          _customBrandCtrl.clear();
          _brandFieldKey.currentState?.didChange(matched);
        }
      });

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Ficha actualizada: $finalBrand $model.'),
          backgroundColor: AppColors.deepBlue,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _savingIdentity = false;
        _identityError = 'No se pudo guardar la ficha: $e';
      });
    }
  }

  Future<void> _activateMoto(
    AppSettingsState settings,
    MotoProfile moto,
  ) async {
    await settings.setActiveMotorcycle(moto.id);
    await _maintenance.updateMotoProfile(moto);
    FuelTrackerService.instance.setActiveMotorcycleId(moto.id);
    if (!mounted) return;
    setState(() {
      _hasEditedProfile = false;
      _loadedActiveMotoId = moto.id;
      _loadIdentityFromState(settings);
      _syncFieldsFromProfile(moto);
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Moto activa: ${moto.shortLabel}.'),
        backgroundColor: AppColors.deepBlue,
      ),
    );
  }

  Future<void> _confirmDeleteMoto(
    AppSettingsState settings,
    MotoProfile moto,
  ) async {
    if (settings.garage.length <= 1) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _c.cardBg,
        title: Text(
          'Eliminar motocicleta',
          style: TextStyle(
            color: _c.textPrimary,
            fontSize: 16,
            fontWeight: FontWeight.w800,
          ),
        ),
        content: Text(
          '¿Deseas quitar "${moto.shortLabel}" de tu garaje? Los viajes ya guardados no se borrarán.',
          style: TextStyle(color: _c.textSecondary, fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancelar'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: _c.dangerMuted,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Eliminar'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final removed = await settings.removeMotorcycle(moto.id);
    if (!removed || !mounted) return;
    final nextActive = settings.activeMotorcycle;
    await _maintenance.updateMotoProfile(nextActive);
    FuelTrackerService.instance.setActiveMotorcycleId(nextActive.id);
    if (!mounted) return;
    setState(() {
      _hasEditedProfile = false;
      _loadedActiveMotoId = nextActive.id;
      _loadIdentityFromState(settings);
      _syncFieldsFromProfile(nextActive);
    });
  }

  Future<void> _openAddMotorcycleSheet(AppSettingsState settings) async {
    final result = await showModalBottomSheet<({MotoProfile moto, bool activate})>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _AddMotorcycleSheet(
        brandsService: _brandsService,
        connectedMacResolver: _resolveConnectedTripperMac,
      ),
    );
    if (result == null || !mounted) return;

    final added = await settings.addMotorcycle(
      result.moto,
      setActive: result.activate,
    );
    if (result.activate) {
      await _maintenance.updateMotoProfile(added);
      FuelTrackerService.instance.setActiveMotorcycleId(added.id);
    }
    if (!mounted) return;
    setState(() {
      if (result.activate) {
        _hasEditedProfile = false;
        _loadedActiveMotoId = added.id;
        _loadIdentityFromState(settings);
        _syncFieldsFromProfile(added);
      }
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Motocicleta agregada: ${added.shortLabel}.'),
        backgroundColor: AppColors.deepBlue,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final settings = AppSettingsScope.maybeOf(context);
    final odoKm = _analytics.estimatedOdometerKm;
    final extraTripsKm = _analytics.tripsDistanceSinceLastFuelKm;
    final showIntervalFields =
        _preset == MotoBrandPreset.other || _expandReIntervals;

    return Scaffold(
      backgroundColor: _c.pageBg,
      appBar: AppBar(
        backgroundColor: _c.appBarBg,
        foregroundColor: _c.appBarFg,
        elevation: 0,
        title: const Text(
          'Motocicleta',
          style: TextStyle(fontWeight: FontWeight.w800),
        ),
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
          children: [
            if (settings != null) ...[
              _buildGarageSection(settings),
              const SizedBox(height: 16),
            ],
            _buildOdometerCard(odoKm: odoKm, extraTripsKm: extraTripsKm),
            const SizedBox(height: 16),
            _buildIdentityCard(),
            const SizedBox(height: 16),
            _buildMotoProfileCard(showIntervalFields: showIntervalFields),
          ],
        ),
      ),
    );
  }

  Widget _buildGarageSection(AppSettingsState settings) {
    final garage = settings.garage;
    final activeId = settings.activeMotorcycleId;

    return Container(
      key: const Key('motorcycle_garage_section'),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: _c.cardBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: _c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'TU GARAJE (${garage.length})',
                  style: AppTypography.badgeLabel.copyWith(
                    color: _c.accent,
                    letterSpacing: 1.1,
                  ),
                ),
              ),
              OutlinedButton.icon(
                key: const Key('garage_add_moto_button'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: _c.accent,
                  side: BorderSide(
                    color: _c.accent.withValues(alpha: 0.55),
                  ),
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                icon: const Icon(Icons.add_rounded, size: 16),
                label: const Text(
                  'Agregar moto',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
                ),
                onPressed: () => unawaited(_openAddMotorcycleSheet(settings)),
              ),
            ],
          ),
          const SizedBox(height: 10),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (int idx = 0; idx < garage.length; idx++) ...[
                    if (idx > 0) const SizedBox(width: 10),
                    Builder(
                      builder: (_) {
                        final moto = garage[idx];
                        final isActive = moto.id == activeId;
                        final yearPart = moto.modelYear != null
                            ? ' · ${moto.modelYear}'
                            : '';
                        final showFooterRow = !isActive || garage.length > 1;
                        return InkWell(
                          key: ValueKey('garage_moto_card_${moto.id}'),
                          onTap: isActive
                              ? null
                              : () => unawaited(_activateMoto(settings, moto)),
                          borderRadius: BorderRadius.circular(14),
                          child: Container(
                            width: 230,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 10,
                            ),
                            decoration: BoxDecoration(
                              color: isActive
                                  ? _c.border
                                  : _c.cardBg,
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(
                                color: isActive
                                    ? _c.accent
                                    : _c.border,
                                width: isActive ? 1.5 : 1.0,
                              ),
                            ),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        moto.displayName,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: _c.textPrimary,
                                          fontSize: 14,
                                          fontWeight: FontWeight.w800,
                                        ),
                                      ),
                                    ),
                                    if (isActive) ...[
                                      const SizedBox(width: 6),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 7,
                                          vertical: 2,
                                        ),
                                        decoration: BoxDecoration(
                                          color: _c.accent,
                                          borderRadius: BorderRadius.circular(
                                            6,
                                          ),
                                        ),
                                        child: const Text(
                                          'Activa',
                                          style: TextStyle(
                                            color: Color(0xFF0B1220),
                                            fontSize: 10,
                                            fontWeight: FontWeight.w800,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  '${moto.brand} ${moto.modelName}$yearPart',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: _c.textSecondary,
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                if (moto.hasTripperMac) ...[
                                  const SizedBox(height: 4),
                                  Row(
                                    children: [
                                      Icon(
                                        Icons.bluetooth_connected_rounded,
                                        size: 12,
                                        color: _c.gold,
                                      ),
                                      const SizedBox(width: 4),
                                      Expanded(
                                        child: Text(
                                          moto.tripperMacAddress!,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            color: _c.gold,
                                            fontSize: 10.5,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                                if (showFooterRow) ...[
                                  const SizedBox(height: 6),
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Align(
                                          alignment: Alignment.centerLeft,
                                          child: !isActive
                                              ? TextButton(
                                                  key: ValueKey(
                                                    'garage_activate_${moto.id}',
                                                  ),
                                                  style: TextButton.styleFrom(
                                                    foregroundColor:
                                                        _c.accent,
                                                    visualDensity:
                                                        VisualDensity.compact,
                                                    tapTargetSize:
                                                        MaterialTapTargetSize
                                                            .shrinkWrap,
                                                    padding: EdgeInsets.zero,
                                                    minimumSize: const Size(
                                                      0,
                                                      26,
                                                    ),
                                                  ),
                                                  onPressed: () => unawaited(
                                                    _activateMoto(
                                                      settings,
                                                      moto,
                                                    ),
                                                  ),
                                                  child: const Text(
                                                    'Usar esta moto',
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: TextStyle(
                                                      fontSize: 11.5,
                                                      fontWeight:
                                                          FontWeight.w800,
                                                    ),
                                                  ),
                                                )
                                              : const SizedBox.shrink(),
                                        ),
                                      ),
                                      if (garage.length > 1)
                                        IconButton(
                                          key: ValueKey(
                                            'garage_delete_${moto.id}',
                                          ),
                                          tooltip: 'Eliminar moto',
                                          visualDensity: VisualDensity.compact,
                                          padding: EdgeInsets.zero,
                                          constraints: const BoxConstraints(
                                            minWidth: 26,
                                            minHeight: 26,
                                          ),
                                          icon: Icon(
                                            Icons.delete_outline_rounded,
                                            size: 17,
                                            color: _c.textMuted,
                                          ),
                                          onPressed: () => unawaited(
                                            _confirmDeleteMoto(settings, moto),
                                          ),
                                        ),
                                    ],
                                  ),
                                ],
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildOdometerCard({
    required double odoKm,
    required double extraTripsKm,
  }) {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: _c.headerGradient,
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: _c.accent.withValues(alpha: 0.45),
          width: 1.2,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  'ODÓMETRO ACTUAL',
                  style: AppTypography.badgeLabel.copyWith(
                    color: _c.accent,
                    letterSpacing: 1.1,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                key: const Key('motorcycle_edit_odometer_button'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: _c.accent,
                  side: BorderSide(
                    color: _c.accent.withValues(alpha: 0.55),
                  ),
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                icon: const Icon(Icons.edit_rounded, size: 15),
                label: const Text(
                  'Editar',
                  style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12),
                ),
                onPressed: _openAdjustOdometerSheet,
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '${odoKm.toStringAsFixed(1)} km',
            style: TextStyle(
              color: _c.textPrimary,
              fontSize: 30,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            extraTripsKm > 0
                ? 'Incluye +${extraTripsKm.toStringAsFixed(1)} km en tramos registrados. Ajusta aquí el kilometraje real de tu tablero sin alterar tu promedio de consumo.'
                : 'Sincroniza aquí el kilometraje real del tablero. Se refleja automáticamente en Combustible, Mantenimiento y Cockpit.',
            style: TextStyle(
              color: _c.textSecondary,
              fontSize: 12,
              height: 1.35,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildIdentityCard() {
    final brandOptions = _brandsService.brandNames;
    final dropdownValue =
        (_selectedBrandDropdown == _otherBrandOption ||
            brandOptions.contains(_selectedBrandDropdown))
        ? _selectedBrandDropdown
        : (brandOptions.isNotEmpty ? brandOptions.first : _otherBrandOption);

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: _c.cardBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: _c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'FICHA DE TU MOTOCICLETA',
            style: AppTypography.badgeLabel.copyWith(
              color: _c.accent,
              letterSpacing: 1.1,
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            key: const Key('motorcycle_nickname_field'),
            controller: _customNameCtrl,
            style: TextStyle(color: _c.textPrimary),
            decoration: _inputDecoration(
              'Apodo / Nombre de la moto',
              hint: 'Ej. StormBlue',
            ),
          ),
          const SizedBox(height: 10),
          KeyedSubtree(
            key: const Key('motorcycle_brand_dropdown'),
            child: DropdownButtonFormField<String>(
              key: _brandFieldKey,
              initialValue: dropdownValue,
              dropdownColor: _c.sheetBg,
              style: TextStyle(
                color: _c.textPrimary,
                fontSize: 15,
              ),
              decoration: _inputDecoration('Marca'),
              items: [
                for (final brand in brandOptions)
                  DropdownMenuItem<String>(value: brand, child: Text(brand)),
                DropdownMenuItem<String>(
                  value: _otherBrandOption,
                  child: Text(
                    'Otra marca...',
                    style: TextStyle(
                      color: _c.accent,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
              onChanged: (value) {
                if (value == null) return;
                setState(() {
                  _selectedBrandDropdown = value;
                  _identityError = null;
                });
              },
            ),
          ),
          if (dropdownValue == _otherBrandOption) ...[
            const SizedBox(height: 10),
            TextField(
              key: const Key('motorcycle_custom_brand_field'),
              controller: _customBrandCtrl,
              style: TextStyle(color: _c.textPrimary),
              onChanged: (_) {
                if (_identityError != null) {
                  setState(() => _identityError = null);
                }
              },
              decoration: _inputDecoration(
                'Escribe la nueva marca',
                hint: 'Ej. Zontes, Voge, Moto Morini',
              ),
            ),
          ],
          const SizedBox(height: 10),
          TextField(
            key: const Key('motorcycle_model_field'),
            controller: _identityModelCtrl,
            style: TextStyle(color: _c.textPrimary),
            decoration: _inputDecoration('Modelo', hint: 'Ej. Meteor 350'),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                flex: 3,
                child: TextField(
                  key: const Key('motorcycle_color_field'),
                  controller: _colorCtrl,
                  style: TextStyle(color: _c.textPrimary),
                  decoration: _inputDecoration(
                    'Color',
                    hint: 'Ej. Stellar Blue',
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                flex: 2,
                child: TextField(
                  key: const Key('motorcycle_year_field'),
                  controller: _yearCtrl,
                  keyboardType: TextInputType.number,
                  style: TextStyle(color: _c.textPrimary),
                  decoration: _inputDecoration('Año', hint: 'Ej. 2027'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          TextField(
            key: const Key('motorcycle_plate_field'),
            controller: _plateCtrl,
            textCapitalization: TextCapitalization.characters,
            style: TextStyle(color: _c.textPrimary),
            onChanged: (_) {
              if (_identityError != null) {
                setState(() => _identityError = null);
              }
            },
            decoration: _inputDecoration(
              'Placa (opcional)',
              hint: 'Ej. ABC12D o ABC123',
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: TextField(
                  key: const Key('motorcycle_tripper_mac_field'),
                  controller: _tripperMacCtrl,
                  textCapitalization: TextCapitalization.characters,
                  style: TextStyle(color: _c.textPrimary),
                  decoration: _inputDecoration(
                    'MAC Tripper (opcional)',
                    hint: 'Ej. 00:60:37:C8:F3:AD',
                  ),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                key: const Key('motorcycle_capture_mac_button'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: _c.gold,
                  side: BorderSide(
                    color: _c.gold.withValues(alpha: 0.55),
                  ),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 14,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                icon: const Icon(Icons.bluetooth_searching_rounded, size: 16),
                label: const Text(
                  'Capturar',
                  style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800),
                ),
                onPressed: () {
                  final mac = _resolveConnectedTripperMac();
                  if (mac != null) {
                    setState(() => _tripperMacCtrl.text = mac);
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text('MAC capturada: $mac'),
                        backgroundColor: AppColors.deepBlue,
                      ),
                    );
                  } else {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text(
                          'No hay un Tripper Pod conectado o emparejado para capturar.',
                        ),
                        backgroundColor: AppColors.deepBlue,
                      ),
                    );
                  }
                },
              ),
            ],
          ),
          if (_identityError != null) ...[
            const SizedBox(height: 10),
            Text(
              _identityError!,
              style: TextStyle(color: _c.danger, fontSize: 12),
            ),
          ],
          const SizedBox(height: 14),
          ElevatedButton.icon(
            key: const Key('motorcycle_save_identity_button'),
            style: ElevatedButton.styleFrom(
              backgroundColor: _c.accent,
              foregroundColor: _c.onAccent,
              padding: const EdgeInsets.symmetric(vertical: 13),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            icon: Icon(
              _savingIdentity
                  ? Icons.hourglass_top_rounded
                  : Icons.badge_outlined,
              size: 18,
            ),
            label: Text(
              _savingIdentity ? 'Guardando...' : 'Guardar ficha de motocicleta',
              style: const TextStyle(fontWeight: FontWeight.w800),
            ),
            onPressed: _savingIdentity ? null : _saveIdentity,
          ),
        ],
      ),
    );
  }

  Widget _buildMotoProfileCard({required bool showIntervalFields}) {
    final firstText = _firstKmCtrl.text.trim().isEmpty
        ? '500'
        : _firstKmCtrl.text.trim();
    final recurringText = _recurringKmCtrl.text.trim().isEmpty
        ? '5000'
        : _recurringKmCtrl.text.trim();
    final chainText = _chainKmCtrl.text.trim().isEmpty
        ? '500'
        : _chainKmCtrl.text.trim();

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: _c.cardBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: _c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'PERFIL E INTERVALOS DE REVISIÓN',
            style: AppTypography.badgeLabel.copyWith(
              color: _c.accent,
              letterSpacing: 1.1,
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ChoiceChip(
                key: const Key('preset_royal_enfield'),
                label: const Text('Royal Enfield Meteor'),
                selected: _preset == MotoBrandPreset.royalEnfield,
                onSelected: (_) => _applyPreset(MotoBrandPreset.royalEnfield),
              ),
              ChoiceChip(
                key: const Key('preset_other_moto'),
                label: const Text('Otra moto'),
                selected: _preset == MotoBrandPreset.other,
                onSelected: (_) => _applyPreset(MotoBrandPreset.other),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (_preset == MotoBrandPreset.royalEnfield) ...[
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: _c.surfaceInset,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: _c.accent.withValues(alpha: 0.3),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _hasFirstService
                        ? '1.ª revisión: $firstText km → cada $recurringText km · Cadena: $chainText km'
                        : 'Revisiones cada $recurringText km · Cadena: $chainText km',
                    style: TextStyle(
                      color: _c.textPrimary,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      key: const Key('motorcycle_toggle_intervals_button'),
                      style: TextButton.styleFrom(
                        foregroundColor: _c.accent,
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                      ),
                      icon: Icon(
                        _expandReIntervals
                            ? Icons.expand_less_rounded
                            : Icons.tune_rounded,
                        size: 16,
                      ),
                      label: Text(
                        _expandReIntervals
                            ? 'Ocultar campos de intervalos'
                            : 'Personalizar intervalos',
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      onPressed: () {
                        setState(() {
                          _expandReIntervals = !_expandReIntervals;
                        });
                      },
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (showIntervalFields) ...[
            const SizedBox(height: 12),
            TextField(
              key: const Key('moto_profile_model_field'),
              controller: _profileModelCtrl,
              style: TextStyle(color: _c.textPrimary),
              onChanged: (_) => _hasEditedProfile = true,
              decoration: _inputDecoration(
                'Modelo de referencia',
                hint: 'Ej. Meteor 350, Himalayan, MT-03',
              ),
            ),
            const SizedBox(height: 6),
            Material(
              type: MaterialType.transparency,
              child: SwitchListTile(
                contentPadding: EdgeInsets.zero,
                activeThumbColor: _c.accent,
                title: Text(
                  'Incluir 1.ª revisión inicial',
                  style: TextStyle(color: _c.textPrimary, fontSize: 13.5),
                ),
                value: _hasFirstService,
                onChanged: (v) => setState(() {
                  _hasEditedProfile = true;
                  _hasFirstService = v;
                }),
              ),
            ),
            if (_hasFirstService) ...[
              TextField(
                key: const Key('moto_profile_first_service_field'),
                controller: _firstKmCtrl,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                style: TextStyle(color: _c.textPrimary),
                onChanged: (_) => _hasEditedProfile = true,
                decoration: _inputDecoration('1.ª revisión (km)', suffix: 'km'),
              ),
              const SizedBox(height: 10),
            ],
            TextField(
              key: const Key('moto_profile_recurring_field'),
              controller: _recurringKmCtrl,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              style: TextStyle(color: _c.textPrimary),
              onChanged: (_) => _hasEditedProfile = true,
              decoration: _inputDecoration(
                'Intervalo de revisiones',
                suffix: 'km',
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              key: const Key('moto_profile_chain_field'),
              controller: _chainKmCtrl,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              style: TextStyle(color: _c.textPrimary),
              onChanged: (_) => _hasEditedProfile = true,
              decoration: _inputDecoration(
                'Intervalo de cadena',
                suffix: 'km',
              ),
            ),
          ],
          if (_profileError != null) ...[
            const SizedBox(height: 10),
            Text(
              _profileError!,
              style: TextStyle(color: _c.danger, fontSize: 12),
            ),
          ],
          const SizedBox(height: 14),
          OutlinedButton.icon(
            key: const Key('motorcycle_save_profile_button'),
            style: OutlinedButton.styleFrom(
              foregroundColor: _c.accent,
              side: BorderSide(
                color: _c.accent.withValues(alpha: 0.55),
              ),
              padding: const EdgeInsets.symmetric(vertical: 13),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            icon: const Icon(Icons.save_outlined, size: 19),
            label: const Text(
              'Guardar perfil e intervalos',
              style: TextStyle(fontWeight: FontWeight.w800),
            ),
            onPressed: _saveMotoProfile,
          ),
        ],
      ),
    );
  }

  InputDecoration _inputDecoration(
    String label, {
    String? hint,
    String? suffix,
  }) {
    return InputDecoration(
      labelText: label,
      hintText: hint,
      suffixText: suffix,
      labelStyle: TextStyle(color: _c.textSecondary),
      hintStyle: TextStyle(color: _c.textMuted),
      filled: true,
      fillColor: _c.fieldBg,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: _c.borderStrong),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: _c.borderStrong),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: _c.accent),
      ),
    );
  }
}

/// Hoja modal para agregar una nueva motocicleta al garaje multi-moto.
class _AddMotorcycleSheet extends StatefulWidget {
  final MotorcycleBrandsService brandsService;
  final String? Function() connectedMacResolver;

  const _AddMotorcycleSheet({
    required this.brandsService,
    required this.connectedMacResolver,
  });

  @override
  State<_AddMotorcycleSheet> createState() => _AddMotorcycleSheetState();
}

class _AddMotorcycleSheetState extends State<_AddMotorcycleSheet> {
  AppAdaptiveColors get _c => AppAdaptiveColors.of(context);
  static const String _otherBrandOption = '__other_brand__';

  late final TextEditingController _nickCtrl;
  late final TextEditingController _customBrandCtrl;
  late final TextEditingController _modelCtrl;
  late final TextEditingController _colorCtrl;
  late final TextEditingController _yearCtrl;
  late final TextEditingController _macCtrl;

  String _selectedBrand = 'Royal Enfield';
  bool _activateOnSave = true;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _nickCtrl = TextEditingController();
    _customBrandCtrl = TextEditingController();
    _modelCtrl = TextEditingController();
    _colorCtrl = TextEditingController();
    _yearCtrl = TextEditingController();
    _macCtrl = TextEditingController();
  }

  @override
  void dispose() {
    _nickCtrl.dispose();
    _customBrandCtrl.dispose();
    _modelCtrl.dispose();
    _colorCtrl.dispose();
    _yearCtrl.dispose();
    _macCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final isCustom = _selectedBrand == _otherBrandOption;
    final rawBrand = isCustom
        ? _customBrandCtrl.text.trim()
        : _selectedBrand.trim();
    final model = _modelCtrl.text.trim();
    final nick = _nickCtrl.text.trim();
    final color = _colorCtrl.text.trim();
    final yearRaw = _yearCtrl.text.trim();
    final mac = MotoProfile.normalizeMac(_macCtrl.text);

    if (rawBrand.length < 2) {
      setState(
        () => _error = 'Selecciona una marca o escribe una nueva (mín. 2 caracteres).',
      );
      return;
    }
    if (model.isEmpty) {
      setState(() => _error = 'Ingresa el modelo de la motocicleta.');
      return;
    }
    int? parsedYear;
    if (yearRaw.isNotEmpty) {
      parsedYear = int.tryParse(yearRaw);
      if (parsedYear == null || parsedYear < 1950 || parsedYear > 2100) {
        setState(() => _error = 'Ingresa un año válido (ej. 2027).');
        return;
      }
    }

    setState(() {
      _saving = true;
      _error = null;
    });

    try {
      final finalBrand = isCustom
          ? await widget.brandsService.registerCustomBrand(rawBrand)
          : rawBrand;
      if (!mounted) return;

      final isRe = finalBrand.toLowerCase().contains('royal enfield');
      final moto = isRe
          ? MotoProfile.royalEnfieldDefault(
              id: '',
              nickname: nick.isNotEmpty ? nick : null,
              modelName: model,
              color: color.isNotEmpty ? color : null,
              modelYear: parsedYear,
              tripperMacAddress: mac,
            ).copyWith(brand: finalBrand)
          : MotoProfile.generalDefault(
              id: '',
              nickname: nick.isNotEmpty ? nick : null,
              brand: finalBrand,
              modelName: model,
              color: color.isNotEmpty ? color : null,
              modelYear: parsedYear,
              tripperMacAddress: mac,
            );

      Navigator.of(context).pop((moto: moto, activate: _activateOnSave));
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = 'No se pudo registrar la moto: $e';
      });
    }
  }

  InputDecoration _dec(String label, {String? hint}) => InputDecoration(
    labelText: label,
    hintText: hint,
    labelStyle: TextStyle(color: _c.textSecondary),
    hintStyle: TextStyle(color: _c.textMuted),
    filled: true,
    fillColor: _c.fieldBg,
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(10),
      borderSide: BorderSide(color: _c.borderStrong),
    ),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(10),
      borderSide: BorderSide(color: _c.borderStrong),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final brandOptions = widget.brandsService.brandNames;
    final dropdownValue =
        (_selectedBrand == _otherBrandOption ||
            brandOptions.contains(_selectedBrand))
        ? _selectedBrand
        : (brandOptions.isNotEmpty ? brandOptions.first : _otherBrandOption);
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;

    return Container(
      padding: EdgeInsets.fromLTRB(20, 18, 20, 20 + bottomInset),
      decoration: BoxDecoration(
        color: _c.cardBg,
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
        border: Border(top: BorderSide(color: _c.borderStrong)),
      ),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Agregar motocicleta al garaje',
                style: TextStyle(
                  color: _c.textPrimary,
                  fontSize: 16.5,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const Key('add_moto_nickname_field'),
                controller: _nickCtrl,
                style: TextStyle(color: _c.textPrimary),
                decoration: _dec('Apodo (opcional)', hint: 'Ej. La Negra'),
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                key: const Key('add_moto_brand_dropdown'),
                initialValue: dropdownValue,
                dropdownColor: _c.sheetBg,
                style: TextStyle(
                  color: _c.textPrimary,
                  fontSize: 15,
                ),
                decoration: _dec('Marca'),
                items: [
                  for (final brand in brandOptions)
                    DropdownMenuItem<String>(value: brand, child: Text(brand)),
                  DropdownMenuItem<String>(
                    value: _otherBrandOption,
                    child: Text(
                      'Otra marca...',
                      style: TextStyle(
                        color: _c.accent,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
                onChanged: (v) {
                  if (v == null) return;
                  setState(() => _selectedBrand = v);
                },
              ),
              if (dropdownValue == _otherBrandOption) ...[
                const SizedBox(height: 10),
                TextField(
                  key: const Key('add_moto_custom_brand_field'),
                  controller: _customBrandCtrl,
                  style: TextStyle(color: _c.textPrimary),
                  decoration: _dec(
                    'Escribe la nueva marca',
                    hint: 'Ej. Voge, Zontes',
                  ),
                ),
              ],
              const SizedBox(height: 10),
              TextField(
                key: const Key('add_moto_model_field'),
                controller: _modelCtrl,
                style: TextStyle(color: _c.textPrimary),
                decoration: _dec('Modelo', hint: 'Ej. Himalayan 450, MT-03'),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    flex: 3,
                    child: TextField(
                      key: const Key('add_moto_color_field'),
                      controller: _colorCtrl,
                      style: TextStyle(color: _c.textPrimary),
                      decoration: _dec('Color', hint: 'Ej. Negro mate'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    flex: 2,
                    child: TextField(
                      key: const Key('add_moto_year_field'),
                      controller: _yearCtrl,
                      keyboardType: TextInputType.number,
                      style: TextStyle(color: _c.textPrimary),
                      decoration: _dec('Año', hint: '2026'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const Key('add_moto_mac_field'),
                      controller: _macCtrl,
                      textCapitalization: TextCapitalization.characters,
                      style: TextStyle(color: _c.textPrimary),
                      decoration: _dec(
                        'MAC Tripper (opcional)',
                        hint: '00:60:37:C8:F3:AD',
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton(
                    key: const Key('add_moto_capture_mac_btn'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: _c.gold,
                      side: BorderSide(
                        color: _c.gold.withValues(alpha: 0.55),
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 14,
                      ),
                    ),
                    onPressed: () {
                      final mac = widget.connectedMacResolver();
                      if (mac != null) {
                        setState(() => _macCtrl.text = mac);
                      }
                    },
                    child: const Text(
                      'Capturar',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Material(
                type: MaterialType.transparency,
                child: SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  activeThumbColor: _c.accent,
                  title: Text(
                    'Seleccionar como moto activa',
                    style: TextStyle(
                      color: _c.textPrimary,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  value: _activateOnSave,
                  onChanged: (v) => setState(() => _activateOnSave = v),
                ),
              ),
              if (_error != null) ...[
                Text(
                  _error!,
                  style: TextStyle(
                    color: _c.danger,
                    fontSize: 12,
                  ),
                ),
                const SizedBox(height: 8),
              ],
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: _c.textSecondary,
                        side: BorderSide(color: _c.borderStrong),
                        padding: const EdgeInsets.symmetric(vertical: 12),
                      ),
                      onPressed: () => Navigator.of(context).pop(),
                      child: const Text('Cancelar'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: ElevatedButton(
                      key: const Key('add_moto_submit_button'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _c.accent,
                        foregroundColor: _c.onAccent,
                        padding: const EdgeInsets.symmetric(vertical: 12),
                      ),
                      onPressed: _saving ? null : _submit,
                      child: Text(
                        _saving ? 'Guardando...' : 'Agregar al garaje',
                        style: const TextStyle(fontWeight: FontWeight.w800),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
