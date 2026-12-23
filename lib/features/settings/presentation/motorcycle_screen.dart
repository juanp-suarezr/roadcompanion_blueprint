import 'dart:async';
import 'package:flutter/material.dart';

import '../../../app/state/app_settings_state.dart';
import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_typography.dart';
import '../../fuel_tracker/domain/services/fuel_analytics_service.dart';
import '../../fuel_tracker/presentation/widgets/adjust_odometer_sheet.dart';
import '../../maintenance/domain/entities/moto_profile.dart';
import '../../maintenance/domain/services/maintenance_service.dart';

/// Pantalla centralizada de **Motocicleta**: gestiona el odómetro actual
/// (`OdometerAnchor`), el perfil e intervalos de mantenimiento (`MotoProfile`)
/// y la identidad (apodo, marca y modelo) de la moto.
class MotorcycleScreen extends StatefulWidget {
  final FuelAnalyticsService? analyticsService;
  final MaintenanceService? maintenanceService;

  const MotorcycleScreen({
    super.key,
    this.analyticsService,
    this.maintenanceService,
  });

  @override
  State<MotorcycleScreen> createState() => _MotorcycleScreenState();
}

class _MotorcycleScreenState extends State<MotorcycleScreen> {
  late final FuelAnalyticsService _analytics;
  late final MaintenanceService _maintenance;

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

  // Controladores de identidad de la moto (AppSettingsState)
  TextEditingController? _customNameCtrl;
  TextEditingController? _brandCtrl;
  TextEditingController? _identityModelCtrl;
  bool _identityInitialized = false;

  @override
  void initState() {
    super.initState();
    _analytics = widget.analyticsService ?? FuelAnalyticsService.instance;
    _maintenance = widget.maintenanceService ?? MaintenanceService.instance;

    _profileModelCtrl = TextEditingController();
    _firstKmCtrl = TextEditingController();
    _recurringKmCtrl = TextEditingController();
    _chainKmCtrl = TextEditingController();
    _syncFieldsFromProfile(_maintenance.motoProfile);

    _analytics.addListener(_onServiceChanged);
    _maintenance.addListener(_onServiceChanged);
    unawaited(_bootstrap());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_identityInitialized) {
      final settings = AppSettingsScope.maybeOf(context);
      if (settings != null) {
        _customNameCtrl = TextEditingController(
          text: settings.motorcycleCustomName,
        );
        _brandCtrl = TextEditingController(text: settings.motorcycleBrand);
        _identityModelCtrl = TextEditingController(
          text: settings.motorcycleModel,
        );
      }
      _identityInitialized = true;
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
      if (mounted && !_hasEditedProfile) {
        setState(() {
          _syncFieldsFromProfile(_maintenance.motoProfile);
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

  @override
  void dispose() {
    _analytics.removeListener(_onServiceChanged);
    _maintenance.removeListener(_onServiceChanged);
    _profileModelCtrl.dispose();
    _firstKmCtrl.dispose();
    _recurringKmCtrl.dispose();
    _chainKmCtrl.dispose();
    _customNameCtrl?.dispose();
    _brandCtrl?.dispose();
    _identityModelCtrl?.dispose();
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

    final updated = MotoProfile(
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

  void _saveIdentity() {
    final settings = AppSettingsScope.maybeOf(context);
    if (settings == null) return;
    settings.updateMotorcycleProfile(
      brand: _brandCtrl?.text,
      model: _identityModelCtrl?.text,
      customName: _customNameCtrl?.text,
    );
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Identidad de motocicleta actualizada.'),
        backgroundColor: AppColors.deepBlue,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final odoKm = _analytics.estimatedOdometerKm;
    final extraTripsKm = _analytics.tripsDistanceSinceLastFuelKm;
    final showIntervalFields =
        _preset == MotoBrandPreset.other || _expandReIntervals;
    final hasSettings = _customNameCtrl != null;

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
            _buildMotoProfileCard(showIntervalFields: showIntervalFields),
            if (hasSettings) ...[
              const SizedBox(height: 16),
              _buildIdentityCard(),
            ],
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
          ElevatedButton.icon(
            key: const Key('motorcycle_save_profile_button'),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.cyanLuminous,
              foregroundColor: AppColors.nightBlue,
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

  Widget _buildIdentityCard() {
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
            'IDENTIDAD DE TU MOTO',
            style: AppTypography.badgeLabel.copyWith(
              color: AppColors.silver,
              letterSpacing: 1.1,
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _customNameCtrl,
            style: const TextStyle(color: AppColors.whiteSurface),
            decoration: _inputDecoration(
              'Nombre / Apodo de la moto',
              hint: 'Ej. StormBlue',
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _brandCtrl,
            style: const TextStyle(color: AppColors.whiteSurface),
            decoration: _inputDecoration(
              'Marca',
              hint: 'Ej. Royal Enfield, Yamaha, Honda...',
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _identityModelCtrl,
            style: const TextStyle(color: AppColors.whiteSurface),
            decoration: _inputDecoration(
              'Modelo',
              hint: 'Ej. Meteor 350, Himalayan, MT-03...',
            ),
          ),
          const SizedBox(height: 14),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              foregroundColor: AppColors.cyanLuminous,
              side: BorderSide(
                color: AppColors.cyanLuminous.withValues(alpha: 0.55),
              ),
              padding: const EdgeInsets.symmetric(vertical: 12),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            icon: const Icon(Icons.badge_outlined, size: 18),
            label: const Text(
              'Guardar identidad',
              style: TextStyle(fontWeight: FontWeight.w800),
            ),
            onPressed: _saveIdentity,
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
