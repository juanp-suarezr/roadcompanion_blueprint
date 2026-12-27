import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/widgets/estela_logo.dart';
import 'beta_gate_service.dart';

/// Pantalla de cierre de versión Beta / actualización obligatoria de REstelar.
///
/// Estética dark-tech consistente con REstelar (azul noche `#071827` y acentos
/// cian `#00D2FF`), sin salida hacia el resto de la aplicación mientras esté bloqueada.
class BetaExpiredScreen extends StatelessWidget {
  static const MethodChannel _controlChannel = MethodChannel(
    'es.estela/bridge_controls',
  );

  static const Color _bgColor = Color(0xFF071827);
  static const Color _cardColor = Color(0xFF10283B);
  static const Color _cyanAccent = Color(0xFF00D2FF);
  static const Color _textPrimary = Color(0xFFF3F8FC);
  static const Color _textSecondary = Color(0xFFA7C2D8);

  final BetaGateDecision decision;
  final Future<bool> Function(String url)? urlOpener;

  const BetaExpiredScreen({
    super.key,
    required this.decision,
    this.urlOpener,
  });

  String get _headline {
    if (decision.reason == BetaGateReason.versionObsolete) {
      return 'Actualización requerida';
    }
    return 'Versión Beta finalizada';
  }

  String get _buttonLabel {
    if (decision.reason == BetaGateReason.versionObsolete) {
      return 'Descargar nueva versión';
    }
    return 'Ir a la nueva versión';
  }

  Future<void> _openActionUrl(BuildContext context, String url) async {
    bool opened = false;
    try {
      if (urlOpener != null) {
        opened = await urlOpener!(url);
      } else {
        final res = await _controlChannel.invokeMethod<bool>('launchUrl', {
          'url': url,
        });
        opened = res ?? false;
      }
    } catch (_) {
      opened = false;
    }

    if (!opened && context.mounted) {
      try {
        await Clipboard.setData(ClipboardData(text: url));
      } catch (_) {}
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Enlace copiado al portapapeles: $url'),
          backgroundColor: _cardColor,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final actionUrl = decision.actionUrl?.trim();
    final hasAction = actionUrl != null && actionUrl.isNotEmpty;

    return PopScope(
      canPop: false,
      child: Scaffold(
        backgroundColor: _bgColor,
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(
                horizontal: 24.0,
                vertical: 32.0,
              ),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420.0),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 96.0,
                      height: 96.0,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: _cardColor,
                        border: Border.all(
                          color: _cyanAccent.withValues(alpha: 0.45),
                          width: 2.0,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: _cyanAccent.withValues(alpha: 0.18),
                            blurRadius: 24.0,
                            spreadRadius: 2.0,
                          ),
                        ],
                      ),
                      child: const Center(child: EstelaLogo(size: 56.0)),
                    ),
                    const SizedBox(height: 20.0),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14.0,
                        vertical: 6.0,
                      ),
                      decoration: BoxDecoration(
                        color: _cyanAccent.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(20.0),
                        border: Border.all(
                          color: _cyanAccent.withValues(alpha: 0.4),
                        ),
                      ),
                      child: const Text(
                        'RESTELAR · BETA',
                        style: TextStyle(
                          color: _cyanAccent,
                          fontSize: 12.0,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 1.4,
                        ),
                      ),
                    ),
                    const SizedBox(height: 18.0),
                    Text(
                      _headline,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: _textPrimary,
                        fontSize: 24.0,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.2,
                      ),
                    ),
                    const SizedBox(height: 16.0),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(20.0),
                      decoration: BoxDecoration(
                        color: _cardColor,
                        borderRadius: BorderRadius.circular(18.0),
                        border: Border.all(
                          color: _cyanAccent.withValues(alpha: 0.22),
                        ),
                      ),
                      child: Text(
                        decision.message,
                        key: const Key('beta_expired_message_text'),
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: _textSecondary,
                          fontSize: 15.0,
                          height: 1.45,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                    if (hasAction) ...[
                      const SizedBox(height: 24.0),
                      SizedBox(
                        width: double.infinity,
                        child: ElevatedButton.icon(
                          key: const Key('beta_expired_action_button'),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: _cyanAccent,
                            foregroundColor: _bgColor,
                            minimumSize: const Size.fromHeight(52.0),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14.0),
                            ),
                            textStyle: const TextStyle(
                              fontSize: 16.0,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          onPressed: () => _openActionUrl(context, actionUrl),
                          icon: const Icon(Icons.open_in_new_rounded),
                          label: Text(_buttonLabel),
                        ),
                      ),
                    ],
                    const SizedBox(height: 28.0),
                    Text(
                      'Desarrollado por TAYTECH',
                      style: TextStyle(
                        color: _textSecondary.withValues(alpha: 0.65),
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.4,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
