import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Tipo visual fiel a los 6 símbolos confirmados en el display redondo del
/// Royal Enfield Tripper Pod (`RE_DISP`, Meteor 350).
enum TripperSignageVisualType {
  routeStartCompass, // 0x41 · Brújula completa (norte + dos lados, sin número)
  accidentWaves, // 0x45 · 4 ondas rojas invertidas sin número
  incomingCallNeedle, // 0x1C · Brújula circular con aguja roja sin número
  messageNeedle, // 0x1C · Brújula circular con aguja roja sin número
  weatherPin, // 0x3E · Ferry/barco rojo sobre olas + 777 M
  policeRadarNumber, // 0x43 · Solo 911 M sin flecha
}

/// Modelo inmutable de cada elemento de la guía visual de señalética Tripper.
class TripperSignageGuideItem {
  final TripperSignageVisualType visualType;
  final String title;
  final String opcodeHex;
  final String codeBadge;
  final String subtitle;
  final String? dialNumber;

  const TripperSignageGuideItem({
    required this.visualType,
    required this.title,
    required this.opcodeHex,
    required this.codeBadge,
    required this.subtitle,
    this.dialNumber,
  });
}

/// Guía visual de alto contraste (estilo dark-tech REstelar) que explica al
/// usuario qué significa cada símbolo fijo mostrado en el Tripper Pod.
class TripperSignageGuideSheet extends StatelessWidget {
  static const String explanationFootnote =
      'El display original del Tripper Pod no tiene íconos de teléfono, lluvia ni policía; '
      'REstelar usa estos códigos visuales fijos para que no se confundan con flechas de giro.';

  static const List<TripperSignageGuideItem> items = [
    TripperSignageGuideItem(
      visualType: TripperSignageVisualType.routeStartCompass,
      title: 'Inicio de ruta',
      opcodeHex: '0x41',
      codeBadge: 'Brújula',
      subtitle: 'Mapa conectado y leyendo rutas',
    ),
    TripperSignageGuideItem(
      visualType: TripperSignageVisualType.accidentWaves,
      title: 'Accidente / Peligro',
      opcodeHex: '0x45',
      codeBadge: '4 ondas',
      subtitle: 'Alerta de peligro o accidente en vía',
    ),
    TripperSignageGuideItem(
      visualType: TripperSignageVisualType.incomingCallNeedle,
      title: 'Llamada',
      opcodeHex: '0x1C',
      codeBadge: 'Aguja roja',
      subtitle: 'Llamada entrante',
    ),
    TripperSignageGuideItem(
      visualType: TripperSignageVisualType.messageNeedle,
      title: 'Mensaje / WhatsApp',
      opcodeHex: '0x1C',
      codeBadge: 'Aguja roja',
      subtitle: 'Mensaje o notificación del celular',
    ),
    TripperSignageGuideItem(
      visualType: TripperSignageVisualType.weatherPin,
      title: 'Lluvia / Clima',
      opcodeHex: '0x3E',
      codeBadge: '777 M',
      subtitle:
          'Representa lluvia o agua en la vía (ícono de ferry/embarcación del Tripper).',
      dialNumber: '777 M',
    ),
    TripperSignageGuideItem(
      visualType: TripperSignageVisualType.policeRadarNumber,
      title: 'Policía / Radar',
      opcodeHex: '0x43',
      codeBadge: '911',
      subtitle: 'Aviso de policía o radar en vía (código 911)',
      dialNumber: '911',
    ),
  ];

  const TripperSignageGuideSheet({super.key});

  /// Abre la guía visual en un modal oscuro de alto contraste.
  static Future<void> show(BuildContext context) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => const TripperSignageGuideSheet(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final maxHeight = MediaQuery.of(context).size.height * 0.88;

    return SafeArea(
      top: false,
      child: Container(
        key: const Key('tripper_signage_guide_sheet'),
        constraints: BoxConstraints(maxHeight: maxHeight),
        decoration: const BoxDecoration(
          color: Color(0xFF070C16),
          borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
          border: Border(
            top: BorderSide(color: Color(0xFF1E3A5F), width: 1.2),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 10),
            Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: const Color(0xFF284366),
                borderRadius: BorderRadius.circular(999),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 14, 10, 8),
              child: Row(
                children: [
                  Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      color: const Color(0xFF00D4FF).withValues(alpha: 0.14),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: const Color(0xFF00D4FF).withValues(alpha: 0.5),
                      ),
                    ),
                    child: const Icon(
                      Icons.explore_outlined,
                      color: Color(0xFF00D4FF),
                      size: 18,
                    ),
                  ),
                  const SizedBox(width: 12),
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '¿Qué significa cada símbolo en mi Tripper?',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 15.5,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 0.1,
                          ),
                        ),
                        SizedBox(height: 2),
                        Text(
                          'Guía visual de señales fijas REstelar · Tripper Pod',
                          style: TextStyle(
                            color: Color(0xFF8FA7C7),
                            fontSize: 11.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    key: const Key('tripper_signage_guide_close_btn'),
                    icon: const Icon(
                      Icons.close_rounded,
                      color: Color(0xFF9FB4D1),
                    ),
                    tooltip: 'Cerrar',
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            const Divider(color: Color(0xFF142238), height: 1),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final item in items) ...[
                      _TripperSignageRow(item: item),
                      const SizedBox(height: 10),
                    ],
                    const SizedBox(height: 4),
                    Container(
                      key: const Key('tripper_signage_guide_footnote'),
                      padding: const EdgeInsets.all(13),
                      decoration: BoxDecoration(
                        color: const Color(0xFF0D1729),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: const Color(0xFF00D4FF).withValues(alpha: 0.28),
                        ),
                      ),
                      child: const Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Padding(
                            padding: EdgeInsets.only(top: 1),
                            child: Icon(
                              Icons.info_outline_rounded,
                              color: Color(0xFF00D4FF),
                              size: 17,
                            ),
                          ),
                          SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              explanationFootnote,
                              style: TextStyle(
                                color: Color(0xFFB7C9E2),
                                fontSize: 12,
                                height: 1.4,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TripperSignageRow extends StatelessWidget {
  final TripperSignageGuideItem item;

  const _TripperSignageRow({required this.item});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
      decoration: BoxDecoration(
        color: const Color(0xFF0C1524),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFF1A2C47)),
      ),
      child: Row(
        children: [
          TripperPodMiniDial(
            visualType: item.visualType,
            dialNumber: item.dialNumber,
            size: 62,
          ),
          const SizedBox(width: 13),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        item.title,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 14,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFF00D4FF).withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: const Color(0xFF00D4FF).withValues(alpha: 0.42),
                        ),
                      ),
                      child: Text(
                        item.codeBadge,
                        style: const TextStyle(
                          color: Color(0xFF38BDF8),
                          fontSize: 11,
                          fontWeight: FontWeight.w800,
                          fontFamily: 'monospace',
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  item.subtitle,
                  style: const TextStyle(
                    color: Color(0xFFB6C7DF),
                    fontSize: 12.5,
                    height: 1.3,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Representación vectorial circular fiel al display redondo del Tripper Pod.
class TripperPodMiniDial extends StatelessWidget {
  final TripperSignageVisualType visualType;
  final String? dialNumber;
  final double size;

  const TripperPodMiniDial({
    super.key,
    required this.visualType,
    this.dialNumber,
    this.size = 62,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _TripperPodMiniDialPainter(
          visualType: visualType,
          dialNumber: dialNumber,
        ),
      ),
    );
  }
}

class _TripperPodMiniDialPainter extends CustomPainter {
  final TripperSignageVisualType visualType;
  final String? dialNumber;

  const _TripperPodMiniDialPainter({
    required this.visualType,
    this.dialNumber,
  });

  static const Color _podBlack = Color(0xFF020408);
  static const Color _bezelRing = Color(0xFF2B3D57);
  static const Color _redAccent = Color(0xFFEF4444);
  static const Color _cyanAccent = Color(0xFF38BDF8);

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = size.width / 2;

    // Fondo circular negro del Tripper Pod + bisel metálico discreto
    canvas.drawCircle(center, radius - 1, Paint()..color = _podBlack);
    canvas.drawCircle(
      center,
      radius - 1.5,
      Paint()
        ..color = _bezelRing
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.0,
    );

    switch (visualType) {
      case TripperSignageVisualType.routeStartCompass:
        _paintFullCompass(canvas, center, radius);
      case TripperSignageVisualType.accidentWaves:
        _paintInvertedRedWaves(canvas, center, radius);
      case TripperSignageVisualType.incomingCallNeedle:
        _paintRedNeedleCompass(canvas, center, radius, highIntensity: true);
      case TripperSignageVisualType.messageNeedle:
        _paintRedNeedleCompass(canvas, center, radius, highIntensity: false);
      case TripperSignageVisualType.weatherPin:
        _paintRedFerryOnWaves(canvas, center, radius);
        _paintBottomNumber(canvas, center, radius, dialNumber ?? '777 M');
      case TripperSignageVisualType.policeRadarNumber:
        _paintSoloNumber(canvas, center, radius, dialNumber ?? '911');
    }
  }

  /// 0x41: Brújula completa con Norte arriba + marcas laterales (O / E).
  void _paintFullCompass(Canvas canvas, Offset center, double r) {
    final ringPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.72)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6;
    canvas.drawCircle(center, r * 0.62, ringPaint);

    // Marcas laterales izquierda y derecha (dos lados)
    final sideTick = Paint()
      ..color = _cyanAccent
      ..strokeWidth = 2.2
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(
      Offset(center.dx - r * 0.74, center.dy),
      Offset(center.dx - r * 0.50, center.dy),
      sideTick,
    );
    canvas.drawLine(
      Offset(center.dx + r * 0.50, center.dy),
      Offset(center.dx + r * 0.74, center.dy),
      sideTick,
    );

    // Triángulo Norte apuntando hacia arriba
    final northArrow = Path()
      ..moveTo(center.dx, center.dy - r * 0.42)
      ..lineTo(center.dx - r * 0.16, center.dy + r * 0.06)
      ..lineTo(center.dx, center.dy - r * 0.04)
      ..lineTo(center.dx + r * 0.16, center.dy + r * 0.06)
      ..close();
    canvas.drawPath(northArrow, Paint()..color = _redAccent);

    // Letra N arriba
    _drawCenteredText(
      canvas,
      'N',
      Offset(center.dx, center.dy - r * 0.72),
      fontSize: r * 0.28,
      color: Colors.white,
      weight: FontWeight.w900,
    );

    // Cola inferior blanca de la aguja
    final southArrow = Path()
      ..moveTo(center.dx, center.dy + r * 0.36)
      ..lineTo(center.dx - r * 0.13, center.dy + r * 0.05)
      ..lineTo(center.dx + r * 0.13, center.dy + r * 0.05)
      ..close();
    canvas.drawPath(
      southArrow,
      Paint()..color = Colors.white.withValues(alpha: 0.78),
    );
  }

  /// 0x45: 4 ondas rojas invertidas centradas sin número (fiel a la foto real del Pod).
  void _paintInvertedRedWaves(Canvas canvas, Offset center, double r) {
    final origin = Offset(center.dx, center.dy - r * 0.42);
    for (final factor in [0.22, 0.40, 0.58, 0.76]) {
      final rect = Rect.fromCircle(center: origin, radius: r * factor);
      canvas.drawArc(
        rect,
        math.pi * 0.22,
        math.pi * 0.56,
        false,
        Paint()
          ..color = _redAccent.withValues(alpha: factor > 0.65 ? 0.72 : 0.96)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.2
          ..strokeCap = StrokeCap.round,
      );
    }
  }

  /// 0x1C: Brújula circular con aguja roja centrada sin número (Llamada / Mensaje).
  void _paintRedNeedleCompass(
    Canvas canvas,
    Offset center,
    double r, {
    required bool highIntensity,
  }) {
    final ringRadius = r * 0.54;

    canvas.drawCircle(
      center,
      ringRadius,
      Paint()
        ..color = Colors.white.withValues(alpha: highIntensity ? 0.92 : 0.72)
        ..style = PaintingStyle.stroke
        ..strokeWidth = highIntensity ? 2.2 : 1.7,
    );

    // Aguja roja inclinada en diagonal superior derecha
    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.rotate(math.pi / 5);

    final redTip = Path()
      ..moveTo(0, -ringRadius * 0.80)
      ..lineTo(-ringRadius * 0.26, 0)
      ..lineTo(ringRadius * 0.26, 0)
      ..close();
    canvas.drawPath(redTip, Paint()..color = _redAccent);

    final tail = Path()
      ..moveTo(0, ringRadius * 0.72)
      ..lineTo(-ringRadius * 0.22, 0)
      ..lineTo(ringRadius * 0.22, 0)
      ..close();
    canvas.drawPath(
      tail,
      Paint()..color = Colors.white.withValues(alpha: 0.55),
    );
    canvas.restore();
  }

  /// 0x3E: Ícono rojo de ferry/barco sobre olas + 777 M debajo (fiel a la foto real).
  void _paintRedFerryOnWaves(Canvas canvas, Offset center, double r) {
    final redFill = Paint()..color = _redAccent;
    final redStroke = Paint()
      ..color = _redAccent
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0
      ..strokeCap = StrokeCap.round;

    // Chimenea y cabina superior del ferry
    canvas.drawRect(
      Rect.fromCenter(
        center: Offset(center.dx, center.dy - r * 0.44),
        width: r * 0.16,
        height: r * 0.13,
      ),
      redFill,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: Offset(center.dx, center.dy - r * 0.28),
          width: r * 0.42,
          height: r * 0.22,
        ),
        Radius.circular(r * 0.05),
      ),
      redFill,
    );
    // Ventanas oscuras discretas en la cabina
    final winPaint = Paint()..color = _podBlack;
    for (final wx in [-0.10, 0.10]) {
      canvas.drawRect(
        Rect.fromCenter(
          center: Offset(center.dx + r * wx, center.dy - r * 0.28),
          width: r * 0.10,
          height: r * 0.09,
        ),
        winPaint,
      );
    }

    // Casco trapezoidal del barco
    final hull = Path()
      ..moveTo(center.dx - r * 0.34, center.dy - r * 0.14)
      ..lineTo(center.dx + r * 0.34, center.dy - r * 0.14)
      ..lineTo(center.dx + r * 0.24, center.dy + r * 0.06)
      ..lineTo(center.dx - r * 0.24, center.dy + r * 0.06)
      ..close();
    canvas.drawPath(hull, redFill);

    // Olas bajo el barco
    final waveY = center.dy + r * 0.17;
    final waves = Path()
      ..moveTo(center.dx - r * 0.42, waveY)
      ..quadraticBezierTo(
        center.dx - r * 0.28,
        waveY - r * 0.08,
        center.dx - r * 0.14,
        waveY,
      )
      ..quadraticBezierTo(
        center.dx,
        waveY + r * 0.08,
        center.dx + r * 0.14,
        waveY,
      )
      ..quadraticBezierTo(
        center.dx + r * 0.28,
        waveY - r * 0.08,
        center.dx + r * 0.42,
        waveY,
      );
    canvas.drawPath(waves, redStroke);
  }

  /// 0x43: Solo número grande "911 M" centrado sin flecha de giro.
  void _paintSoloNumber(Canvas canvas, Offset center, double r, String text) {
    // Arco sutil de barras de estado (4 barras sólidas 0x40) en el borde inferior
    final arcRect = Rect.fromCircle(center: center, radius: r * 0.80);
    canvas.drawArc(
      arcRect,
      math.pi * 0.22,
      math.pi * 0.56,
      false,
      Paint()
        ..color = _cyanAccent.withValues(alpha: 0.78)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.4
        ..strokeCap = StrokeCap.round,
    );

    _drawCenteredText(
      canvas,
      text,
      Offset(center.dx, center.dy - r * 0.08),
      fontSize: r * 0.52,
      color: Colors.white,
      weight: FontWeight.w900,
    );
    _drawCenteredText(
      canvas,
      'M',
      Offset(center.dx, center.dy + r * 0.36),
      fontSize: r * 0.25,
      color: const Color(0xFF94A3B8),
      weight: FontWeight.w800,
    );
  }

  void _paintBottomNumber(Canvas canvas, Offset center, double r, String text) {
    _drawCenteredText(
      canvas,
      text,
      Offset(center.dx, center.dy + r * 0.46),
      fontSize: r * 0.29,
      color: Colors.white,
      weight: FontWeight.w800,
    );
  }

  void _drawCenteredText(
    Canvas canvas,
    String text,
    Offset center, {
    required double fontSize,
    required Color color,
    required FontWeight weight,
  }) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          color: color,
          fontSize: fontSize,
          fontWeight: weight,
          height: 1.0,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, Offset(center.dx - tp.width / 2, center.dy - tp.height / 2));
  }

  @override
  bool shouldRepaint(covariant _TripperPodMiniDialPainter oldDelegate) =>
      oldDelegate.visualType != visualType ||
      oldDelegate.dialNumber != dialNumber;
}
