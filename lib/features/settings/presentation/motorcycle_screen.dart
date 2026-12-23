import 'dart:async';
import 'package:flutter/material.dart';

import '../../../app/state/app_settings_state.dart';
import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_typography.dart';
import '../../fuel_tracker/domain/services/fuel_analytics_service.dart';
import '../../fuel_tracker/presentation/widgets/adjust_odometer_sheet.dart';
import '../../maintenance/domain/entities/moto_profile.dart';
import '../../maintenance/domain/services/maintenance_service.dart';
import '../domain/services/motorcycle_brands_service.dart';

/// Pantalla centralizada de **Motocicleta**: gestiona el odómetro actual
/// (`OdometerAnchor`), la ficha completa de la moto (Apodo, Marca parametrizable
/// con opción "Otra marca...", Modelo, Color y Año) y el perfil de intervalos
/// de mantenimiento (`MotoProfile`).
class MotorcycleScreen extends StatefulWidget {
  final FuelAnalyticsService? analyticsService;
  final MaintenanceService? maintenanceService;
  final MotorcycleBrandsService? brandsService;

  const MotorcycleScreen({
    super.key,
    this.analyticsService,
    this.maintenanceService,
    this.brandsService,
  });

  @override
  State<MotorcycleScreen> createState() => _MotorcycleScreenState();
}

class _MotorcycleScreenState extends State<MotorcycleScreen> {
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
  String _selectedBrandDropdown = 'Royal Enfield';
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

    _syncFieldsFromProfile(_maintenance.motoProfile);

    _analytics.addListener(_onServiceChanged);
    _maintenance.addListener(_onServiceChanged);
    _brandsService.addListener(_onBrandsChanged);
    unawaited(_bootstrap());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_identityInitialized) {
      final settings = AppSettingsScope.maybeOf(context);
      final profile = _maintenance.motoProfile;

      _customNameCtrl.text = settings?.motorcycleCustomName ?? 'StormBlue';
      _identityModelCtrl.text = settings?.motorcycleModel ?? profile.modelName;
      _colorCtrl.text = settings?.motorcycleColor ?? profile.color ?? '';
      final year = settings?.motorcycleYear ?? profile.modelYear;
      _yearCtrl.text = year != null ? year.toString() : '';

      final initialBrand = settings?.motorcycleBrand ?? profile.brand;
      _applyBrandSelection(initialBrand);

      _identityInitialized = true;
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
        setState(() {
          _syncFieldsFromProfile(_maintenance.motoProfile);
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
    if (!mounted) return;
    setState(() {
      _profileError = null;
      _hasEditedProfile = false;
      _identityModelCtrl.text = model;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Perfil de moto guardado (${updated.brandPreset.displayLabel} · ${updated.modelName}).',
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

      // Sincronizar con AppSettingsState si está disponible en el árbol
      final settings = AppSettingsScope.maybeOf(context);
      settings?.updateMotorcycleProfile(
        brand: finalBrand,
        model: model,
        customName: _customNameCtrl.text,
        color: colorText,
        modelYear: parsedYear,
      );

      // Sincronizar también en MotoProfile persistido (conservando intervalos)
      final currentProfile = _maintenance.motoProfile;
      final updatedProfile = currentProfile.copyWith(
        brand: finalBrand,
        modelName: model,
        color: colorText.isEmpty ? null : colorText,
        modelYear: parsedYear,
      );
      await _maintenance.updateMotoProfile(updatedProfile);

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

  @override
  Widget build(BuildContext context) {
    final odoKm = _analytics.estimatedOdometerKm;
    final extraTripsKm = _analytics.tripsDistanceSinceLastFuelKm;
    final showIntervalFields =
        _preset == MotoBrandPreset.other || _expandReIntervals;

    return Scaffold(
      backgroundColor: AppColors.nightBlue,
      appBar: AppBar(
        backgroundColor: AppColors.stormNavy,
        foregroundColor: AppColors.whiteSurface,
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

  Widget _buildOdometerCard({
    required double odoKm,
    required double extraTripsKm,
  }) {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            AppColors.stormNavy,
            AppColors.cardNavy.withValues(alpha: 0.95),
          ],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: AppColors.cyanLuminous.withValues(alpha: 0.45),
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
                    color: AppColors.cyanLuminous,
                    letterSpacing: 1.1,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                key: const Key('motorcycle_edit_odometer_button'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppColors.cyanLuminous,
                  side: BorderSide(
                    color: AppColors.cyanLuminous.withValues(alpha: 0.55),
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
            style: const TextStyle(
              color: AppColors.whiteSurface,
              fontSize: 30,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            extraTripsKm > 0
                ? 'Incluye +${extraTripsKm.toStringAsFixed(1)} km en tramos registrados. Ajusta aquí el kilometraje real de tu tablero sin alterar tu promedio de consumo.'
                : 'Sincroniza aquí el kilometraje real del tablero. Se refleja automáticamente en Combustible, Mantenimiento y Cockpit.',
            style: const TextStyle(
              color: AppColors.silver,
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
        color: AppColors.stormNavy,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFF223C54)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'FICHA DE TU MOTOCICLETA',
            style: AppTypography.badgeLabel.copyWith(
              color: AppColors.cyanLuminous,
              letterSpacing: 1.1,
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            key: const Key('motorcycle_nickname_field'),
            controller: _customNameCtrl,
            style: const TextStyle(color: AppColors.whiteSurface),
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
              dropdownColor: AppColors.stormNavy,
              style: const TextStyle(
                color: AppColors.whiteSurface,
                fontSize: 15,
              ),
              decoration: _inputDecoration('Marca'),
              items: [
                for (final brand in brandOptions)
                  DropdownMenuItem<String>(value: brand, child: Text(brand)),
                const DropdownMenuItem<String>(
                  value: _otherBrandOption,
                  child: Text(
                    'Otra marca...',
                    style: TextStyle(
                      color: AppColors.cyanLuminous,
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
              style: const TextStyle(color: AppColors.whiteSurface),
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
            style: const TextStyle(color: AppColors.whiteSurface),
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
                  style: const TextStyle(color: AppColors.whiteSurface),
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
                  style: const TextStyle(color: AppColors.whiteSurface),
                  decoration: _inputDecoration('Año', hint: 'Ej. 2027'),
                ),
              ),
            ],
          ),
          if (_identityError != null) ...[
            const SizedBox(height: 10),
            Text(
              _identityError!,
              style: const TextStyle(color: Color(0xFFFF6B6B), fontSize: 12),
            ),
          ],
          const SizedBox(height: 14),
          ElevatedButton.icon(
            key: const Key('motorcycle_save_identity_button'),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.cyanLuminous,
              foregroundColor: AppColors.nightBlue,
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
        color: AppColors.stormNavy,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFF223C54)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'PERFIL E INTERVALOS DE REVISIÓN',
            style: AppTypography.badgeLabel.copyWith(
              color: AppColors.cyanLuminous,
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
                color: AppColors.nightBlue.withValues(alpha: 0.65),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: AppColors.cyanLuminous.withValues(alpha: 0.3),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _hasFirstService
                        ? '1.ª revisión: $firstText km → cada $recurringText km · Cadena: $chainText km'
                        : 'Revisiones cada $recurringText km · Cadena: $chainText km',
                    style: const TextStyle(
                      color: AppColors.whiteSurface,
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
                        foregroundColor: AppColors.cyanLuminous,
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
              style: const TextStyle(color: AppColors.whiteSurface),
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
                activeThumbColor: AppColors.cyanLuminous,
                title: const Text(
                  'Incluir 1.ª revisión inicial',
                  style: TextStyle(color: AppColors.whiteSurface, fontSize: 13.5),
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
                style: const TextStyle(color: AppColors.whiteSurface),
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
              style: const TextStyle(color: AppColors.whiteSurface),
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
              style: const TextStyle(color: AppColors.whiteSurface),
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
              style: const TextStyle(color: Color(0xFFFF6B6B), fontSize: 12),
            ),
          ],
          const SizedBox(height: 14),
          OutlinedButton.icon(
            key: const Key('motorcycle_save_profile_button'),
            style: OutlinedButton.styleFrom(
              foregroundColor: AppColors.cyanLuminous,
              side: BorderSide(
                color: AppColors.cyanLuminous.withValues(alpha: 0.55),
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
      labelStyle: const TextStyle(color: AppColors.silver),
      hintStyle: const TextStyle(color: AppColors.secondaryTextDark),
      filled: true,
      fillColor: AppColors.nightBlue.withValues(alpha: 0.65),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: Color(0xFF2B4B68)),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: Color(0xFF2B4B68)),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: AppColors.cyanLuminous),
      ),
    );
  }
}
