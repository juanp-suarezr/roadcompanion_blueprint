import 'dart:async';

import 'package:flutter/material.dart';

import '../navigation/infrastructure/services/flutter_blue_plus_tripper_service.dart';
import '../navigation/infrastructure/services/internal_navigation_session_manager.dart';
import 'beta_expired_screen.dart';
import 'beta_gate_service.dart';

/// Envoltorio aditivo y no invasivo para aplicar el control de expiración Beta
/// sobre la pantalla raíz (`HomeScreen`) sin alterar BLE ni la navegación activa.
///
/// - Solo evalúa el estado al iniciar y al reanudar la app (`AppLifecycleState.resumed`).
/// - Nunca interrumpe una navegación activa ni desconecta el Tripper Pod en ruta.
class BetaGateWrapper extends StatefulWidget {
  final Widget child;
  final BetaGateService? service;
  final bool Function()? isActiveRideProvider;

  const BetaGateWrapper({
    super.key,
    required this.child,
    this.service,
    this.isActiveRideProvider,
  });

  @override
  State<BetaGateWrapper> createState() => _BetaGateWrapperState();
}

class _BetaGateWrapperState extends State<BetaGateWrapper>
    with WidgetsBindingObserver {
  late final BetaGateService _service;
  late BetaGateDecision _decision;
  bool _isChecking = false;

  @override
  void initState() {
    super.initState();
    _service = widget.service ?? BetaGateService.instance;
    _decision = _service.evaluateLocalQuickCheck();
    if (_service.isBetaBuild) {
      WidgetsBinding.instance.addObserver(this);
      unawaited(_runForegroundCheck());
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _service.isBetaBuild) {
      unawaited(_runForegroundCheck());
    }
  }

  bool _isActiveRideInProgress() {
    if (widget.isActiveRideProvider != null) {
      return widget.isActiveRideProvider!();
    }
    try {
      if (InternalNavigationSessionManager.instance.isNavigating) {
        return true;
      }
      if (FlutterBluePlusTripperService().isNavScreenActive) {
        return true;
      }
    } catch (_) {}
    return false;
  }

  Future<void> _runForegroundCheck() async {
    if (_isChecking || !_service.isBetaBuild) return;
    _isChecking = true;
    try {
      final result = await _service.checkAccess();
      if (!mounted) return;

      // Seguridad en moto: si el usuario ya estaba rodando con navegación activa
      // en el mapa interno o en el Tripper Pod, no interrumpir la ruta en curso.
      if (!result.isAllowed &&
          _decision.isAllowed &&
          _isActiveRideInProgress()) {
        return;
      }

      if (result.isAllowed != _decision.isAllowed ||
          result.reason != _decision.reason ||
          result.message != _decision.message ||
          result.actionUrl != _decision.actionUrl) {
        setState(() {
          _decision = result;
        });
      }
    } catch (_) {
      // Fail-open silencioso ante cualquier error inesperado
    } finally {
      _isChecking = false;
    }
  }

  @override
  void dispose() {
    if (_service.isBetaBuild) {
      WidgetsBinding.instance.removeObserver(this);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_service.isBetaBuild || _decision.isAllowed) {
      return widget.child;
    }
    return BetaExpiredScreen(decision: _decision);
  }
}
