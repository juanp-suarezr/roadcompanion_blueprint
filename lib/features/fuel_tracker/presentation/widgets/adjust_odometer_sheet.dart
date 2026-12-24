import 'package:flutter/material.dart';

import '../../../../app/theme/app_adaptive_colors.dart';
import '../../domain/entities/odometer_anchor.dart';
import '../../domain/services/fuel_analytics_service.dart';

/// Abre la hoja modal para ingresar el kilometraje real del tablero y actualizar [OdometerAnchor].
Future<OdometerAnchor?> showAdjustOdometerSheet(
  BuildContext context, {
  required FuelAnalyticsService analyticsService,
}) {
  return showModalBottomSheet<OdometerAnchor>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => _AdjustOdometerSheet(analyticsService: analyticsService),
  );
}

class _AdjustOdometerSheet extends StatefulWidget {
  final FuelAnalyticsService analyticsService;

  const _AdjustOdometerSheet({required this.analyticsService});

  @override
  State<_AdjustOdometerSheet> createState() => _AdjustOdometerSheetState();
}

class _AdjustOdometerSheetState extends State<_AdjustOdometerSheet> {
  AppAdaptiveColors get _c => AppAdaptiveColors.of(context);
  late final TextEditingController _odoCtrl;
  bool _saving = false;
  String? _error;
  OdometerDecreaseConfirmationRequiredException? _pendingDecrease;

  double get _currentEstimated => widget.analyticsService.estimatedOdometerKm;

  double? get _parsedInput =>
      double.tryParse(_odoCtrl.text.trim().replaceAll(',', '.'));

  @override
  void initState() {
    super.initState();
    _odoCtrl = TextEditingController(
      text: _currentEstimated > 0 ? _currentEstimated.toStringAsFixed(1) : '',
    );
  }

  @override
  void dispose() {
    _odoCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit({bool allowDecrease = false}) async {
    final value = _parsedInput;
    if (value == null || !value.isFinite || value < 0) {
      setState(() {
        _error = 'Ingresa un kilometraje válido mayor o igual a 0.';
      });
      return;
    }

    setState(() {
      _saving = true;
      _error = null;
    });

    try {
      final anchor = await widget.analyticsService.adjustOdometer(
        value,
        allowDecrease: allowDecrease,
      );
      if (mounted) Navigator.of(context).pop(anchor);
    } on OdometerDecreaseConfirmationRequiredException catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _pendingDecrease = e;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = 'No se pudo ajustar el odómetro: $e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    final parsed = _parsedInput;
    final double? delta = parsed != null ? parsed - _currentEstimated : null;

    return Container(
      padding: EdgeInsets.fromLTRB(20, 18, 20, 20 + bottomInset),
      decoration: BoxDecoration(
        color: _c.cardBg,
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Ajustar odómetro real',
                style: TextStyle(
                  color: _c.textPrimary,
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Odómetro estimado actual: ${_currentEstimated.toStringAsFixed(1)} km',
                style: TextStyle(color: _c.textSecondary, fontSize: 12.5),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _odoCtrl,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                style: TextStyle(color: _c.textPrimary),
                onChanged: (_) => setState(() {
                  _error = null;
                  _pendingDecrease = null;
                }),
                decoration: InputDecoration(
                  labelText: 'Kilometraje real del tablero',
                  labelStyle: TextStyle(color: _c.textSecondary),
                  suffixText: 'km',
                ),
              ),
              if (delta != null) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: _c.surfaceInset,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: (delta >= 0
                              ? _c.accent
                              : _c.gold)
                          .withValues(alpha: 0.45),
                    ),
                  ),
                  child: Text(
                    'Diferencia: ${delta >= 0 ? "+" : ""}${delta.toStringAsFixed(1)} km (sin alterar tu promedio de consumo)',
                    style: TextStyle(
                      color: delta >= 0
                          ? _c.accent
                          : _c.gold,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
              if (_pendingDecrease != null) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: _c.gold.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: _c.gold.withValues(alpha: 0.6),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        _pendingDecrease!.message,
                        style: TextStyle(
                          color: _c.textPrimary,
                          fontSize: 12,
                          height: 1.35,
                        ),
                      ),
                      const SizedBox(height: 10),
                      OutlinedButton(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: _c.gold,
                          side: BorderSide(color: _c.gold),
                        ),
                        onPressed: _saving
                            ? null
                            : () => _submit(allowDecrease: true),
                        child: const Text(
                          'Confirmar reducción de odómetro',
                          style: TextStyle(fontWeight: FontWeight.w800),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(
                  _error!,
                  style: TextStyle(
                    color: _c.danger,
                    fontSize: 12,
                  ),
                ),
              ],
              const SizedBox(height: 16),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: _c.accent,
                  foregroundColor: _c.onAccent,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
                onPressed: _saving ? null : () => _submit(),
                child: const Text(
                  'Guardar odómetro',
                  style: TextStyle(fontWeight: FontWeight.w800),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
