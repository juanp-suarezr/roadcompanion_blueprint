import '../../../../domain/entities/maneuver_type.dart';
import '../entities/bridge_instruction_status.dart';
import '../entities/bridge_navigation_instruction.dart';
import '../entities/bridge_source_type.dart';

/// Analizador sintáctico independiente y determinista para instrucciones
/// de navegación provenientes de fuentes externas en ESTELA Bridge.
///
/// Transforma textos no estructurados (por ejemplo títulos, cuerpos y RemoteViews de
/// notificaciones interceptadas) en modelos inmutables [BridgeNavigationInstruction].
class NavigationInstructionParser {
  const NavigationInstructionParser();

  // Expresiones regulares para extracción de métricas de distancia.
  static final RegExp _kmRegex = RegExp(
    r'(?:en\s+|a\s+|in\s+)?(\d+(?:[.,]\d+)?)\s*(?:km|kil[oó]metros?)\b',
    caseSensitive: false,
  );

  static final RegExp _meterRegex = RegExp(
    r'(?:en\s+|a\s+|in\s+)?(\d+)\s*(?:m|mts?|metros?)\b',
    caseSensitive: false,
  );

  static final RegExp _feetRegex = RegExp(
    r'(?:en\s+|a\s+|in\s+)?(\d+)\s*(?:ft|pies?)\b',
    caseSensitive: false,
  );

  static final RegExp _milesRegex = RegExp(
    r'(?:en\s+|a\s+|in\s+)?(\d+(?:[.,]\d+)?)\s*(?:mi|millas?)\b',
    caseSensitive: false,
  );

  // Expresión para detectar número de salida en rotondas (1 a 8).
  static final RegExp _roundaboutExitRegex = RegExp(
    r'(?:toma|tome|take)?\s*(?:la|the)?\s*([1-8])(?:[ªaºo°]|ra|da|ta|va|\.ª|\.º|st|nd|rd|th)?\s*(?:salida|exit)|\bsalida\s*([1-8])|\btake\s+exit\s+([1-8])|\b([1-8])(?:st|nd|rd|th)\s*exit',
    caseSensitive: false,
  );

  // Expresión para extracción heurística de calle o vía de destino (incluyendo nomenclatura vial de Colombia).
  static final RegExp _streetConnectorRegex = RegExp(
    r'(?:hacia|en|por|onto|towards?|on)\s+([A-Za-z0-9áéíóúÁÉÍÓÚñÑ#°ªº/.\-\s]{3,45})',
    caseSensitive: false,
  );

  static final RegExp _takeExitStreetRegex = RegExp(
    r'\btake\s+the\s+([A-Za-z0-9áéíóúÁÉÍÓÚñÑ#°ªº/.\-\s]{3,45}?)\s+exit\b',
    caseSensitive: false,
  );

  static final RegExp _tomaSalidaStreetRegex = RegExp(
    r'\b(?:toma|tome)\s+la\s+salida\s+(?:hacia\s+|en\s+|por\s+)?([A-Za-z0-9áéíóúÁÉÍÓÚñÑ#°ªº/.\-\s]{3,45})',
    caseSensitive: false,
  );

  static final RegExp _continueOntoStreetRegex = RegExp(
    r'\b(?:continue\s+onto|contin[uú][ae]\s+(?:en|por))\s+([A-Za-z0-9áéíóúÁÉÍÓÚñÑ#°ªº/.\-\s]{3,45})',
    caseSensitive: false,
  );

  static final RegExp _mergeOntoStreetRegex = RegExp(
    r'\b(?:merge\s+onto|incorp[oó]r[aá]te\s+a)\s+([A-Za-z0-9áéíóúÁÉÍÓÚñÑ#°ªº/.\-\s]{3,45})',
    caseSensitive: false,
  );

  // Expresiones para limpiar estampas de tiempo ETA y duraciones antes de buscar distancias
  static final RegExp _etaTimeCleanRegex = RegExp(
    r'\b(?:arrive\s+(?:at\s+)?|llegada\s+(?:a\s+las?\s+)?|eta\s*:?\s*)?\d{1,2}:\d{2}\s*(?:am|pm|a\.m\.|p\.m\.)?\b',
    caseSensitive: false,
  );

  static final RegExp _etaDurationCleanRegex = RegExp(
    r'\b\d+\s*min(?:s|utos?)?\b|\b\d+\s*h(?:r|ras?|ours?)?\b',
    caseSensitive: false,
  );

  static const Set<String> _irrelevantRemoteLabels = {
    'waze',
    'com.waze',
    'google maps',
    'maps',
    'com.google.android.apps.maps',
    'cerrar',
    'salir',
    'detener',
    'cancelar',
    'apagar',
    'silenciar',
    'stop',
    'exit',
    'dismiss',
    'close',
    'mute',
  };

  /// Procesa los textos disponibles de una notificación o mensaje externo
  /// y construye una [BridgeNavigationInstruction] rigurosamente clasificada.
  BridgeNavigationInstruction parse({
    String? rawTitle,
    String? rawText,
    String? rawSubText,
    required BridgeSourceType source,
    DateTime? receivedAt,
    List<String> availableExtras = const [],
    List<String> remoteViewsTexts = const [],
    String? notificationKey,
    String? notificationCategory,
  }) {
    final effectiveReceivedAt = receivedAt ?? DateTime.now();

    final normalized = _normalizeNotificationContent(
      rawTitle: rawTitle,
      rawText: rawText,
      rawSubText: rawSubText,
      remoteViewsTexts: remoteViewsTexts,
    );

    final title = normalized.title;
    final body = normalized.body;
    final sub = normalized.sub;
    final usefulRemoteTexts = normalized.usefulRemoteTexts;
    final combinedText = normalized.normalizedText;
    final primaryManeuverText = normalized.primaryManeuverText;

    if (combinedText.isEmpty) {
      return BridgeNavigationInstruction(
        source: source,
        maneuverType: ManeuverType.unknown,
        rawText: '',
        rawTitle: rawTitle,
        receivedAt: effectiveReceivedAt,
        status: BridgeInstructionStatus.unrecognized,
        isEmptyNotification: true,
        notificationKey: notificationKey,
        notificationCategory: notificationCategory,
        discardReason:
            'Notificación recibida sin texto extraíble (notification_text_empty)',
        availableExtras: availableExtras,
        remoteViewsTexts: remoteViewsTexts,
      );
    }

    final lowerCombined = combinedText.toLowerCase();

    // 0. Detectar si es únicamente una notificación persistente de "aplicación en ejecución"
    // (ej. "Waze — En ejecución. Toca para abrir." / "Waze — Running. Tap to open.") y NO una instrucción de giro.
    if (_isAppRunningOnlyBanner(lowerCombined)) {
      return BridgeNavigationInstruction(
        source: source,
        maneuverType: ManeuverType.unknown,
        rawText: combinedText,
        rawTitle: title.isNotEmpty ? title : null,
        receivedAt: effectiveReceivedAt,
        status: BridgeInstructionStatus.unrecognized,
        isAppRunningNotification: true,
        isEmptyNotification: false,
        notificationKey: notificationKey,
        notificationCategory: notificationCategory,
        discardReason:
            'Notificación de aplicación activa en segundo plano (sin maniobra de ruta)',
        availableExtras: availableExtras,
        remoteViewsTexts: remoteViewsTexts,
      );
    }

    // 1. Extraer distancia únicamente en título, cuerpo, subText o RemoteViews.
    final distanceResult = _extractDistance(
      primaryManeuverText,
      title,
      body,
      sub,
      usefulRemoteTexts,
    );

    // 2. Detectar alertas viales (radar, accidente/peligro, tráfico intenso)
    // sin perder la detección de maniobras reales cuando vengan combinadas.
    final roadAlertKind = _detectRoadAlertKind(lowerCombined);

    // 3. Extraer maniobra giro a giro real y salida de rotonda (evaluando título/cuerpo antes que avisos secundarios).
    final (maneuverType, exitNumber) = _detectManeuver(
      primaryManeuverText.isNotEmpty ? primaryManeuverText : combinedText,
    );

    // 4. Clasificar explícitamente si es orientación cardinal ("Head north"), rumbo/destino ("Head toward..."),
    // inicio ("Starting navigation"), recálculo ("Rerouting") o aviso de tráfico sin maniobra giro a giro válida.
    final nonManeuverReason = maneuverType == ManeuverType.unknown
        ? _classifyNonManeuverReason(lowerCombined)
        : null;

    final isDestInfo = nonManeuverReason != null &&
        _isDestinationHeadingPrompt(lowerCombined);

    // 5. Extraer calle destino únicamente cuando exista una maniobra real.
    final street =
        (maneuverType == ManeuverType.unknown ||
            _isNonManeuverStatus(lowerCombined))
        ? null
        : _extractStreet(primaryManeuverText, title, body, usefulRemoteTexts);

    final isImmediate =
        lowerCombined.contains('gira ahora') ||
        lowerCombined.contains('gire ahora') ||
        lowerCombined.contains('dobla ahora') ||
        lowerCombined.contains('turn now') ||
        lowerCombined.contains('gira ya') ||
        lowerCombined.contains('dobla ya');

    // Preservar la distancia numérica también en alertas viales de radar/peligro
    // para que el puente conozca la proximidad del radar o incidente.
    final effectiveDistanceMeters =
        (nonManeuverReason != null && roadAlertKind == BridgeRoadAlertKind.none)
        ? null
        : (distanceResult?.meters ??
              (maneuverType == ManeuverType.arrive ||
                      (maneuverType != ManeuverType.unknown && isImmediate)
                  ? 0
                  : null));

    // 5. Determinar estado de validez de forma determinista y segura.
    final status = nonManeuverReason != null
        ? BridgeInstructionStatus.unrecognized
        : _determineStatus(
            combinedText: combinedText,
            maneuverType: maneuverType,
            hasDistance: effectiveDistanceMeters != null,
          );

    final String? discardReason =
        nonManeuverReason ??
        switch (status) {
          BridgeInstructionStatus.recognized =>
            effectiveDistanceMeters == null
                ? 'Maniobra reconocida (${maneuverType.name}) pero sin distancia numérica'
                : null,
          BridgeInstructionStatus.incomplete =>
            'Notificación de navegación parcial (distancia sin verbo de giro reconocible)',
          BridgeInstructionStatus.unrecognized =>
            'Notificación sin maniobra ni distancia vial reconocible',
          BridgeInstructionStatus.stale => 'Instrucción obsoleta o cancelada',
        };

    return BridgeNavigationInstruction(
      source: source,
      maneuverType: maneuverType,
      distanceMeters: effectiveDistanceMeters,
      rawDistanceText: effectiveDistanceMeters != null
          ? distanceResult?.rawText
          : null,
      rawText: combinedText,
      rawTitle: title.isNotEmpty ? title : null,
      destinationStreet: street,
      roundaboutExit: exitNumber,
      receivedAt: effectiveReceivedAt,
      status: status,
      isAppRunningNotification: false,
      isEmptyNotification: false,
      isDestinationInfo: isDestInfo,
      notificationKey: notificationKey,
      notificationCategory: notificationCategory,
      discardReason: discardReason,
      availableExtras: availableExtras,
      remoteViewsTexts: remoteViewsTexts,
      roadAlertKind: roadAlertKind,
    );
  }

  /// Descompone, normaliza y deduplica de forma estricta los campos de entrada de la notificación
  /// eliminando repeticiones de instrucciones, distancias o información de llegada.
  _NormalizedContent _normalizeNotificationContent({
    String? rawTitle,
    String? rawText,
    String? rawSubText,
    List<String> remoteViewsTexts = const [],
  }) {
    var title = (rawTitle ?? '').trim();
    var body = (rawText ?? '').trim();
    final sub = (rawSubText ?? '').trim();

    final usefulRemoteTexts = remoteViewsTexts
        .map((t) => t.trim())
        .where(
          (t) =>
              t.isNotEmpty &&
              !_irrelevantRemoteLabels.contains(t.toLowerCase()),
        )
        .toList(growable: false);

    if (usefulRemoteTexts.isNotEmpty) {
      if (title.isEmpty ||
          _irrelevantRemoteLabels.contains(title.toLowerCase())) {
        title = usefulRemoteTexts.first;
      }
      if (body.isEmpty || _isAppRunningOnlyBanner(body.toLowerCase())) {
        body = usefulRemoteTexts.length > 1
            ? usefulRemoteTexts.sublist(1).join(' — ')
            : (title != usefulRemoteTexts.first ? usefulRemoteTexts.first : '');
      }
    }

    // Recolectar fragmentos potenciales evitando duplicaciones entre campos
    final rawPieces = <String>[];
    for (final sourceStr in [title, body, sub, ...usefulRemoteTexts]) {
      if (sourceStr.isEmpty) continue;
      // Descomponer si el texto ya contenía separadores ' — ' o ' – '
      final parts = sourceStr
          .split(RegExp(r'\s+[—–]\s+'))
          .map((p) => p.trim())
          .where((p) => p.isNotEmpty);
      rawPieces.addAll(parts);
    }

    // Deduplicación ordenada preservando la información más completa
    final uniqueCandidates = <String>[];
    for (final piece in rawPieces) {
      final lowerPiece = piece.toLowerCase();

      // Si ya está cubierto por un candidato existente
      final alreadyCovered = uniqueCandidates.any((c) {
        final lowerC = c.toLowerCase();
        return lowerC == lowerPiece || lowerC.contains(lowerPiece);
      });
      if (alreadyCovered) continue;

      // Si piece contiene a un candidato existente más corto, reemplazarlo
      final idxToReplace = uniqueCandidates.indexWhere((c) {
        final lowerC = c.toLowerCase();
        return lowerPiece.contains(lowerC);
      });
      if (idxToReplace != -1) {
        uniqueCandidates[idxToReplace] = piece;
      } else {
        uniqueCandidates.add(piece);
      }
    }

    final normalizedText = uniqueCandidates.join(' — ');

    // Separar fragmentos informativos puros de llegada/ETA del texto primario de maniobra
    final maneuverPieces = uniqueCandidates.where((c) {
      final lower = c.toLowerCase();
      final isPureEta = RegExp(
        r'^(?:arrive(?:\s+at)?\s+\d{1,2}:\d{2}\s*(?:am|pm|a\.m\.|p\.m\.)?|llegada(?:\s+a(?:\s+las?)?)?\s+\d{1,2}:\d{2}|eta\s*:?\s*\d{1,2}:\d{2}|\d+\s*min(?:s)?|\d+\s*h(?:ours?)?)$',
        caseSensitive: false,
      ).hasMatch(lower);
      return !isPureEta;
    }).toList(growable: false);

    final primaryManeuverText = maneuverPieces.isNotEmpty
        ? maneuverPieces.join(' — ')
        : normalizedText;

    return _NormalizedContent(
      title: title,
      body: body,
      sub: sub,
      normalizedText: normalizedText,
      primaryManeuverText: primaryManeuverText,
      usefulRemoteTexts: usefulRemoteTexts,
    );
  }

  /// Perfil de parseo específico para notificaciones de Waze (`com.waze`).
  BridgeNavigationInstruction parseWaze({
    String? rawTitle,
    String? rawText,
    String? rawSubText,
    DateTime? receivedAt,
    List<String> availableExtras = const [],
    List<String> remoteViewsTexts = const [],
    String? notificationKey,
    String? notificationCategory,
  }) {
    return parse(
      rawTitle: rawTitle,
      rawText: rawText,
      rawSubText: rawSubText,
      source: BridgeSourceType.waze,
      receivedAt: receivedAt,
      availableExtras: availableExtras,
      remoteViewsTexts: remoteViewsTexts,
      notificationKey: notificationKey,
      notificationCategory: notificationCategory,
    );
  }

  /// Perfil de parseo específico para notificaciones de Google Maps (`com.google.android.apps.maps`).
  BridgeNavigationInstruction parseGoogleMaps({
    String? rawTitle,
    String? rawText,
    String? rawSubText,
    DateTime? receivedAt,
    List<String> availableExtras = const [],
    List<String> remoteViewsTexts = const [],
    String? notificationKey,
    String? notificationCategory,
  }) {
    return parse(
      rawTitle: rawTitle,
      rawText: rawText,
      rawSubText: rawSubText,
      source: BridgeSourceType.googleMaps,
      receivedAt: receivedAt,
      availableExtras: availableExtras,
      remoteViewsTexts: remoteViewsTexts,
      notificationKey: notificationKey,
      notificationCategory: notificationCategory,
    );
  }

  /// Extrae la distancia en metros a partir de patrones estándar en español e inglés.
  /// No infiere ni inventa distancias si no existe concordancia explícita.
  _DistanceResult? _extractDistance(
    String primaryText,
    String title,
    String body,
    String sub, [
    List<String> remoteTexts = const [],
  ]) {
    // Buscar prioritariamente en el texto primario de maniobra, luego en título, cuerpo y RemoteViews.
    final candidateTexts = [
      primaryText,
      title,
      body,
      ...remoteTexts,
      sub,
    ].where((t) => t.isNotEmpty);

    for (final text in candidateTexts) {
      // Limpiar estampas horarias ETA (ej. "Arrive 1:54 PM") y duraciones para no confundir dígitos
      final cleanText = text
          .replaceAll(_etaTimeCleanRegex, ' ')
          .replaceAll(_etaDurationCleanRegex, ' ');

      // Kilómetros (ej. "1,2 km", "1.2 km", "en 500 km", "for 2 km")
      final kmMatch = _kmRegex.firstMatch(cleanText);
      if (kmMatch != null) {
        final rawNum = kmMatch.group(1)!.replaceAll(',', '.');
        final value = double.tryParse(rawNum);
        if (value != null && value >= 0 && value.isFinite) {
          return _DistanceResult(
            meters: (value * 1000).round(),
            rawText: kmMatch.group(0)!.trim(),
          );
        }
      }

      // Metros (ej. "400 m", "50 metros", "en 100 m", "300 mts", "in 300 m", "700 m")
      final meterMatch = _meterRegex.firstMatch(cleanText);
      if (meterMatch != null) {
        final value = int.tryParse(meterMatch.group(1)!);
        if (value != null && value >= 0) {
          return _DistanceResult(
            meters: value,
            rawText: meterMatch.group(0)!.trim(),
          );
        }
      }

      // Millas (ej. "1.5 mi")
      final milesMatch = _milesRegex.firstMatch(cleanText);
      if (milesMatch != null) {
        final rawNum = milesMatch.group(1)!.replaceAll(',', '.');
        final value = double.tryParse(rawNum);
        if (value != null && value >= 0 && value.isFinite) {
          return _DistanceResult(
            meters: (value * 1609.34).round(),
            rawText: milesMatch.group(0)!.trim(),
          );
        }
      }

      // Pies (ej. "500 ft", "1000 pies")
      final feetMatch = _feetRegex.firstMatch(cleanText);
      if (feetMatch != null) {
        final value = int.tryParse(feetMatch.group(1)!);
        if (value != null && value >= 0) {
          return _DistanceResult(
            meters: (value * 0.3048).round(),
            rawText: feetMatch.group(0)!.trim(),
          );
        }
      }
    }

    return null;
  }

  /// Identifica la maniobra y posibles atributos secundarios (número de salida en rotonda).
  (ManeuverType, int?) _detectManeuver(String text) {
    final lower = text.toLowerCase();

    // Textos informativos de estado, banners o rumbo sin maniobra (salvo cuando
    // una notificación combina un verbo de giro real con un aviso de radar/peligro).
    if (_isNonManeuverStatus(lower) && !_hasTurnOrManeuverKeyword(lower)) {
      return (ManeuverType.unknown, null);
    }

    // 1. Llegada / Destino (Verdadera llegada, NO estampas de tiempo ETA como "Arrive 1:54 PM")
    if (_isArrivalManeuver(lower)) {
      return (ManeuverType.arrive, null);
    }

    // 2. Retorno / Cambio de sentido
    if (_isUTurnManeuver(lower)) {
      return (ManeuverType.uTurn, null);
    }

    // 3. Rotonda / Glorieta (MANDATORIO antes de salidas de autopista)
    // Para que "At the roundabout, take the second exit" sea rotonda y no salida de autopista.
    if (_isRoundaboutManeuver(lower)) {
      final exitNumber = _extractRoundaboutExitNumber(text, lower);
      return (ManeuverType.roundabout, exitNumber);
    }

    // 4. Giros pronunciados (Sharp left / Sharp right)
    if (_isSharpLeftManeuver(lower)) {
      return (ManeuverType.sharpLeft, null);
    }
    if (_isSharpRightManeuver(lower)) {
      return (ManeuverType.sharpRight, null);
    }

    // 5. Salidas o incorporaciones explícitas hacia la izquierda (Slight Left / Keep Left / Exit Left / Merge Left)
    if (_isSlightLeftManeuver(lower)) {
      return (ManeuverType.slightLeft, null);
    }

    // 6. Giros normales a la izquierda (Turn left / Turn left onto)
    if (_isLeftManeuver(lower)) {
      return (ManeuverType.left, null);
    }

    // 7. Salidas o incorporaciones explícitas hacia la derecha (Slight Right / Keep Right / Exit Right / Merge Right)
    if (_isSlightRightManeuver(lower)) {
      return (ManeuverType.slightRight, null);
    }

    // 8. Giros normales a la derecha (Turn right / Turn right onto)
    if (_isRightManeuver(lower)) {
      return (ManeuverType.right, null);
    }

    // 9. Instrucciones de salida de autopista / rampa genérica (Take the ... exit, Take exit ..., Exit ..., Toma la salida ...)
    if (_isHighwayExitManeuver(lower)) {
      if (lower.contains('left') || lower.contains('izq')) {
        return (ManeuverType.slightLeft, null);
      }
      return (ManeuverType.slightRight, null);
    }

    // 10. Incorporación a vía / autopista (Merge onto ..., Incorpórate a ...)
    if (_isMergeManeuver(lower)) {
      if (lower.contains('left') || lower.contains('izq')) {
        return (ManeuverType.slightLeft, null);
      }
      return (ManeuverType.slightRight, null);
    }

    // 11. Continuar recto / Seguir derecho (Continue onto ..., Continue straight, Sigue derecho, Continúa por ...)
    if (_isStraightManeuver(lower)) {
      return (ManeuverType.straight, null);
    }

    return (ManeuverType.unknown, null);
  }

  bool _isArrivalManeuver(String lower) {
    if (RegExp(r'\barrive\s+(?:at\s+)?\d{1,2}:\d{2}').hasMatch(lower) &&
        !lower.contains('you have arrived') &&
        !lower.contains('arrived at destination')) {
      return false;
    }
    return lower.contains('has llegado') ||
        lower.contains('ha llegado') ||
        lower.contains('llegaste a tu destino') ||
        lower.contains('llegaste al destino') ||
        lower.contains('llegó a su destino') ||
        lower.contains('llegarás a tu destino') ||
        lower.contains('llegaras a tu destino') ||
        lower.contains('llegará a su destino') ||
        lower.contains('llegara a su destino') ||
        lower.contains('destino alcanzado') ||
        lower.contains('you have arrived') ||
        lower.contains('arrived at destination') ||
        lower.contains('destination on the right') ||
        lower.contains('destination on the left') ||
        lower.contains('destino a la derecha') ||
        lower.contains('destino a la izquierda');
  }

  bool _isUTurnManeuver(String lower) {
    return lower.contains('cambio de sentido') ||
        lower.contains('vuelta en u') ||
        lower.contains('giro en u') ||
        lower.contains('gira en u') ||
        lower.contains('gire en u') ||
        lower.contains('dobla en u') ||
        lower.contains('doble en u') ||
        lower.contains('retorno') ||
        lower.contains('u-turn') ||
        lower.contains('uturn') ||
        lower.contains('make a u-turn');
  }

  bool _isRoundaboutManeuver(String lower) {
    return lower.contains('rotonda') ||
        lower.contains('glorieta') ||
        lower.contains('roundabout') ||
        lower.contains('rotary');
  }

  int? _extractRoundaboutExitNumber(String text, String lower) {
    final exitMatch = _roundaboutExitRegex.firstMatch(text);
    if (exitMatch != null) {
      for (int i = 1; i <= exitMatch.groupCount; i++) {
        final g = exitMatch.group(i);
        if (g != null) {
          final parsed = int.tryParse(g);
          if (parsed != null) return parsed;
        }
      }
    }
    return _extractWordRoundaboutExit(lower);
  }

  bool _isSharpLeftManeuver(String lower) {
    return lower.contains('pronunciado a la izquierda') ||
        lower.contains('cerrado a la izquierda') ||
        lower.contains('brusco a la izquierda') ||
        lower.contains('fuerte a la izquierda') ||
        lower.contains('sharp left');
  }

  bool _isSharpRightManeuver(String lower) {
    return lower.contains('pronunciado a la derecha') ||
        lower.contains('cerrado a la derecha') ||
        lower.contains('brusco a la derecha') ||
        lower.contains('fuerte a la derecha') ||
        lower.contains('sharp right');
  }

  bool _isSlightLeftManeuver(String lower) {
    return lower.contains('suave a la izquierda') ||
        lower.contains('leve a la izquierda') ||
        lower.contains('levemente a la izquierda') ||
        lower.contains('ligeramente a la izquierda') ||
        lower.contains('mantente a la izquierda') ||
        lower.contains('manten a la izquierda') ||
        lower.contains('manténgase a la izquierda') ||
        lower.contains('mantengase a la izquierda') ||
        lower.contains('mantén la izquierda') ||
        lower.contains('manten la izquierda') ||
        lower.contains('mantenga la izquierda') ||
        lower.contains('sigue por la izquierda') ||
        lower.contains('siga por la izquierda') ||
        lower.contains('mantente a la izq') ||
        lower.contains('usa el carril izquierdo') ||
        lower.contains('use el carril izquierdo') ||
        lower.contains('sal a la izquierda') ||
        lower.contains('sal por la izquierda') ||
        lower.contains('salga a la izquierda') ||
        lower.contains('salida a la izquierda') ||
        lower.contains('toma la salida a la izquierda') ||
        lower.contains('tome la salida a la izquierda') ||
        lower.contains('take the left exit') ||
        lower.contains('slight left') ||
        lower.contains('keep left') ||
        lower.contains('exit left') ||
        lower.contains('merge left') ||
        lower.contains('bifurcacion a la izquierda') ||
        lower.contains('bifurcación a la izquierda');
  }

  bool _isLeftManeuver(String lower) {
    return lower.contains('turn left onto') ||
        lower.contains('turn left') ||
        lower.contains('a la izquierda') ||
        lower.contains('hacia la izquierda') ||
        lower.contains('dobla a la izquierda') ||
        lower.contains('doble a la izquierda') ||
        lower.contains('voltea a la izquierda') ||
        lower.contains('voltee a la izquierda') ||
        lower.contains('vira a la izquierda') ||
        lower.contains('vire a la izquierda') ||
        lower.contains('toma a la izquierda') ||
        lower.contains('tome a la izquierda') ||
        lower.contains('gira a la izq') ||
        lower.contains('gire a la izq') ||
        lower.contains('gira a la izquierda') ||
        lower.contains('gire a la izquierda') ||
        lower.contains('izquierda en ') ||
        lower.contains('izquierda hacia ') ||
        lower.contains('izquierda por ');
  }

  bool _isSlightRightManeuver(String lower) {
    return lower.contains('suave a la derecha') ||
        lower.contains('leve a la derecha') ||
        lower.contains('levemente a la derecha') ||
        lower.contains('ligeramente a la derecha') ||
        lower.contains('mantente a la derecha') ||
        lower.contains('manten a la derecha') ||
        lower.contains('manténgase a la derecha') ||
        lower.contains('mantengase a la derecha') ||
        lower.contains('mantén la derecha') ||
        lower.contains('manten la derecha') ||
        lower.contains('mantenga la derecha') ||
        lower.contains('sigue por la derecha') ||
        lower.contains('siga por la derecha') ||
        lower.contains('mantente a la der') ||
        lower.contains('usa el carril derecho') ||
        lower.contains('use el carril derecho') ||
        lower.contains('sal a la derecha') ||
        lower.contains('sal por la derecha') ||
        lower.contains('salga a la derecha') ||
        lower.contains('salida a la derecha') ||
        lower.contains('toma la salida a la derecha') ||
        lower.contains('tome la salida a la derecha') ||
        lower.contains('take the right exit') ||
        lower.contains('slight right') ||
        lower.contains('keep right') ||
        lower.contains('exit right') ||
        lower.contains('merge right') ||
        lower.contains('bifurcacion a la derecha') ||
        lower.contains('bifurcación a la derecha');
  }

  bool _isRightManeuver(String lower) {
    return lower.contains('turn right onto') ||
        lower.contains('turn right') ||
        lower.contains('a la derecha') ||
        lower.contains('hacia la derecha') ||
        lower.contains('dobla a la derecha') ||
        lower.contains('doble a la derecha') ||
        lower.contains('voltea a la derecha') ||
        lower.contains('voltee a la derecha') ||
        lower.contains('vira a la derecha') ||
        lower.contains('vire a la derecha') ||
        lower.contains('toma a la derecha') ||
        lower.contains('tome a la derecha') ||
        lower.contains('gira a la der') ||
        lower.contains('gire a la der') ||
        lower.contains('gira a la derecha') ||
        lower.contains('gire a la derecha') ||
        lower.contains('derecha en ') ||
        lower.contains('derecha hacia ') ||
        lower.contains('derecha por ');
  }

  bool _isHighwayExitManeuver(String lower) {
    return RegExp(r'\btake\s+the\s+.*?\s*exit\b').hasMatch(lower) ||
        RegExp(r'\btake\s+exit(?:\s+[A-Za-z0-9]+)?\b').hasMatch(lower) ||
        RegExp(r'\btake\s+the\s+exit\b').hasMatch(lower) ||
        RegExp(r'\bexit\s+(?:onto|\d+[a-z]?)\b').hasMatch(lower) ||
        lower.contains('toma la salida') ||
        lower.contains('tome la salida') ||
        lower.contains('toma salida') ||
        lower.contains('tome salida') ||
        lower.contains('salida hacia') ||
        lower.contains('salida por');
  }

  bool _isMergeManeuver(String lower) {
    return RegExp(r'\bmerge\s+onto\b').hasMatch(lower) ||
        lower.contains('incorpórate a') ||
        lower.contains('incorporate a') ||
        lower.contains('incorpórese a') ||
        lower.contains('incorporese a');
  }

  bool _isStraightManeuver(String lower) {
    return RegExp(r'\bcontinue\s+onto\b').hasMatch(lower) ||
        RegExp(r'\bcontinue\s+straight\b').hasMatch(lower) ||
        lower.contains('continúa recto') ||
        lower.contains('continua recto') ||
        lower.contains('continúe recto') ||
        lower.contains('continue recto') ||
        lower.contains('sigue recto') ||
        lower.contains('siga recto') ||
        lower.contains('sigue derecho') ||
        lower.contains('siga derecho') ||
        lower.contains('sigue directo') ||
        lower.contains('continúa derecho') ||
        lower.contains('continua derecho') ||
        lower.contains('continúe derecho') ||
        lower.contains('continúa por') ||
        lower.contains('continua por') ||
        lower.contains('continúe por') ||
        lower.contains('continúa en') ||
        lower.contains('continua en') ||
        lower.contains('continúe en') ||
        lower.contains('sigue por') ||
        lower.contains('siga por') ||
        lower.contains('head straight') ||
        lower.contains('continue on') ||
        lower.contains('straight ahead');
  }

  /// Determina el estado de validez de la instrucción.
  BridgeInstructionStatus _determineStatus({
    required String combinedText,
    required ManeuverType maneuverType,
    required bool hasDistance,
  }) {
    if (maneuverType != ManeuverType.unknown) {
      return BridgeInstructionStatus.recognized;
    }

    // Si no hay maniobra pero hay distancia confirmada, es una indicación parcial/incompleta.
    if (hasDistance) {
      return BridgeInstructionStatus.incomplete;
    }

    return BridgeInstructionStatus.unrecognized;
  }

  int? _extractWordRoundaboutExit(String lower) {
    if (lower.contains('primera salida') || lower.contains('first exit')) return 1;
    if (lower.contains('segunda salida') || lower.contains('second exit')) return 2;
    if (lower.contains('tercera salida') || lower.contains('third exit')) return 3;
    if (lower.contains('cuarta salida') || lower.contains('fourth exit')) return 4;
    if (lower.contains('quinta salida') || lower.contains('fifth exit')) return 5;
    if (lower.contains('sexta salida') || lower.contains('sixth exit')) return 6;
    return null;
  }

  /// Identifica notificaciones persistentes de aplicación activa en segundo plano
  /// (ej. "Waze — En ejecución. Toca para abrir." / "Waze — Running. Tap to open.")
  /// que no contienen instrucciones de ruta.
  bool _isAppRunningOnlyBanner(String lower) {
    if (lower.contains('en ejecución') ||
        lower.contains('en ejecucion') ||
        lower.contains('toca para abrir') ||
        lower.contains('toque para abrir') ||
        lower.contains('tap to open') ||
        lower.contains('touch to open') ||
        lower.contains('running.') ||
        lower.contains('running in background') ||
        lower.contains('return to waze') ||
        lower.contains('volver a waze') ||
        lower.contains('en segundo plano')) {
      return true;
    }
    if (RegExp(r'\bwaze\s*[—\-:]\s*running\b').hasMatch(lower) ||
        lower.trim() == 'running') {
      return true;
    }
    // Detección de notificaciones que únicamente contienen el nombre de la app o su paquete
    final cleaned = lower.replaceAll(RegExp(r'[\s\-—–:]+'), ' ').trim();
    if (cleaned == 'waze' ||
        cleaned == 'com.waze' ||
        cleaned == 'waze com.waze' ||
        cleaned == 'google maps' ||
        cleaned == 'maps' ||
        cleaned == 'com.google.android.apps.maps' ||
        cleaned == 'google maps com.google.android.apps.maps') {
      return true;
    }
    return false;
  }

  bool _isDestinationHeadingPrompt(String lower) {
    // Si contiene verbos de maniobra, NO es una simple notificación de destino
    if (_hasTurnOrManeuverKeyword(lower)) {
      return false;
    }
    return RegExp(r'\bhead\s+(?:toward|towards)\b').hasMatch(lower) ||
        lower.contains('dirígete hacia') ||
        lower.contains('dirigete hacia') ||
        lower.contains('diríjase hacia') ||
        lower.contains('dirijase hacia');
  }

  bool _hasTurnOrManeuverKeyword(String lower) {
    return lower.contains('turn') ||
        lower.contains('gira') ||
        lower.contains('gire') ||
        lower.contains('dobla') ||
        lower.contains('doble') ||
        lower.contains('exit') ||
        lower.contains('salida') ||
        lower.contains('roundabout') ||
        lower.contains('rotonda') ||
        lower.contains('glorieta') ||
        lower.contains('u-turn') ||
        lower.contains('uturn') ||
        lower.contains('retorno') ||
        lower.contains('keep left') ||
        lower.contains('keep right') ||
        lower.contains('mantente') ||
        lower.contains('manténgase') ||
        lower.contains('mantén la') ||
        lower.contains('manten la') ||
        lower.contains('sigue por la derecha') ||
        lower.contains('sigue por la izquierda') ||
        lower.contains('merge') ||
        lower.contains('incorpórate') ||
        lower.contains('continue straight') ||
        lower.contains('continúa recto') ||
        lower.contains('sigue recto');
  }

  bool _isCardinalHeadingPrompt(String lower) {
    return RegExp(
          r'\bhead\s+(?:north|south|east|west|northeast|northwest|southeast|southwest)\b',
        ).hasMatch(lower) ||
        lower.contains('dirígete al ') ||
        lower.contains('dirigete al ') ||
        lower.contains('diríjase al ') ||
        lower.contains('dirijase al ');
  }

  /// Detecta alertas viales útiles en notificaciones de Waze o Google Maps:
  /// - Radar (`radar fijo`, `radar móvil`, `cámara`, `fotomulta`, `speed camera`)
  /// - Accidente / Peligro (`accidente`, `crash`, `peligro`, `objeto en la vía`, `hazard`)
  /// - Tráfico intenso (`tráfico intenso`, `tráfico pesado`, `heavy traffic`, `congestión`)
  BridgeRoadAlertKind _detectRoadAlertKind(String lower) {
    if (lower.contains('radar fijo') ||
        lower.contains('radar móvil') ||
        lower.contains('radar movil') ||
        lower.contains('speed camera') ||
        lower.contains('cámara') ||
        lower.contains('camara') ||
        lower.contains('fotomulta') ||
        RegExp(r'\bradar\b').hasMatch(lower)) {
      return BridgeRoadAlertKind.radar;
    }

    if (lower.contains('accidente') ||
        lower.contains('crash') ||
        lower.contains('peligro') ||
        lower.contains('objeto en la vía') ||
        lower.contains('objeto en la via') ||
        lower.contains('hazard') ||
        lower.contains('vehículo detenido') ||
        lower.contains('vehiculo detenido') ||
        lower.contains('animal en la vía') ||
        lower.contains('animal en la via')) {
      return BridgeRoadAlertKind.hazardOrAccident;
    }

    if (lower.contains('tráfico intenso') ||
        lower.contains('trafico intenso') ||
        lower.contains('tráfico pesado') ||
        lower.contains('trafico pesado') ||
        lower.contains('heavy traffic') ||
        lower.contains('congestión') ||
        lower.contains('congestion') ||
        lower.contains('trancón') ||
        lower.contains('trancon')) {
      return BridgeRoadAlertKind.heavyTraffic;
    }

    return BridgeRoadAlertKind.none;
  }

  String? _classifyNonManeuverReason(String lower) {
    if (_isCardinalHeadingPrompt(lower)) {
      return 'Orientación cardinal inicial (ej. "Head north" / brújula): descartada para no inventar flecha recta en el Tripper';
    }
    if (_isDestinationHeadingPrompt(lower)) {
      return 'Información de rumbo o destino ("Head toward...") sin maniobra vial concreta (destination_info_no_maneuver)';
    }
    if (lower.contains('starting navigation') ||
        lower.contains('iniciando navegación') ||
        lower.contains('iniciando navegacion') ||
        lower.contains('inicia el viaje')) {
      return 'Evento de inicio de navegación ("Starting navigation"): esperando primera maniobra giro a giro';
    }
    if (lower.contains('rerouting') ||
        lower.contains('recalculating') ||
        lower.contains('recalculando') ||
        lower.contains('calculando ruta')) {
      return 'Evento de recálculo de ruta ("Rerouting"): descartado para no enviar maniobra ficticia';
    }
    if (lower.contains('buscando gps') ||
        lower.contains('buscando señal') ||
        lower.contains('buscando senal') ||
        lower.contains('searching for gps') ||
        lower.contains('waiting for location')) {
      return 'Estado de búsqueda de señal GPS (sin maniobra)';
    }
    if (lower.contains('tráfico') ||
        lower.contains('trafico') ||
        lower.contains('traffic') ||
        lower.contains('faster route') ||
        lower.contains('ruta más rápida') ||
        lower.contains('ruta mas rapida') ||
        lower.contains('precaución') ||
        lower.contains('precaucion') ||
        lower.contains('radar fijo') ||
        lower.contains('radar móvil') ||
        lower.contains('radar movil') ||
        lower.contains('cámara') ||
        lower.contains('camara') ||
        lower.contains('fotomulta') ||
        lower.contains('peligro') ||
        lower.contains('objeto en la vía') ||
        lower.contains('objeto en la via') ||
        lower.contains('hazard') ||
        lower.contains('accidente') ||
        lower.contains('crash') ||
        lower.contains('delay') ||
        lower.contains('demora')) {
      return 'Aviso informativo de tráfico o estado vial (no es maniobra giro a giro)';
    }
    return null;
  }

  /// Filtra textos habituales en notificaciones de mapas que NO son maniobras.
  bool _isNonManeuverStatus(String lower) {
    return _isAppRunningOnlyBanner(lower) ||
        _classifyNonManeuverReason(lower) != null ||
        lower.contains('bienvenido a waze') ||
        lower.contains('sesión iniciada') ||
        lower.contains('sesion iniciada');
  }

  static const List<String> _nonStreetTokens = [
    'ejecución',
    'ejecucion',
    'toca para abrir',
    'toque para abrir',
    'segundo plano',
    'la izquierda',
    'la derecha',
    'la rotonda',
    'la glorieta',
    'tu destino',
    'su destino',
  ];

  /// Extracción heurística del nombre de la vía de destino.
  String? _extractStreet(
    String primaryText,
    String title,
    String body, [
    List<String> remoteTexts = const [],
  ]) {
    // Comprobar en el texto primario de maniobra, cuerpo, título y RemoteViews
    for (final text in [primaryText, body, title, ...remoteTexts]) {
      if (_isNonManeuverStatus(text.toLowerCase())) continue;

      // 1. Patrón de salida específico: "Take the Av. Circunvalar exit"
      final takeExitMatch = _takeExitStreetRegex.firstMatch(text);
      if (takeExitMatch != null) {
        final candidate = takeExitMatch.group(1)!.trim();
        final lowerCandidate = candidate.toLowerCase();
        if (!_nonStreetTokens.any((tok) => lowerCandidate.contains(tok)) &&
            candidate.length >= 3) {
          return candidate.replaceAll(RegExp(r'[,.\-]+$'), '').trim();
        }
      }

      // 2. Patrón de salida en español: "Toma la salida Av. Circunvalar"
      final tomaSalidaMatch = _tomaSalidaStreetRegex.firstMatch(text);
      if (tomaSalidaMatch != null) {
        final candidate = tomaSalidaMatch.group(1)!.trim();
        final lowerCandidate = candidate.toLowerCase();
        if (!_nonStreetTokens.any((tok) => lowerCandidate.contains(tok)) &&
            candidate.length >= 3) {
          return candidate.replaceAll(RegExp(r'[,.\-]+$'), '').trim();
        }
      }

      // 3. Patrón de continuación: "Continue onto Av. Caracas"
      final continueMatch = _continueOntoStreetRegex.firstMatch(text);
      if (continueMatch != null) {
        final candidate = continueMatch.group(1)!.trim();
        final lowerCandidate = candidate.toLowerCase();
        if (!_nonStreetTokens.any((tok) => lowerCandidate.contains(tok)) &&
            candidate.length >= 3) {
          return candidate.replaceAll(RegExp(r'[,.\-]+$'), '').trim();
        }
      }

      // 4. Patrón de incorporación: "Merge onto Autopista Norte"
      final mergeMatch = _mergeOntoStreetRegex.firstMatch(text);
      if (mergeMatch != null) {
        final candidate = mergeMatch.group(1)!.trim();
        final lowerCandidate = candidate.toLowerCase();
        if (!_nonStreetTokens.any((tok) => lowerCandidate.contains(tok)) &&
            candidate.length >= 3) {
          return candidate.replaceAll(RegExp(r'[,.\-]+$'), '').trim();
        }
      }

      // 5. Conectores viales generales: "hacia", "en", "por", "onto", "on"
      final matches = _streetConnectorRegex.allMatches(text);
      for (final match in matches) {
        final candidate = match.group(1)!.trim();
        final lowerCandidate = candidate.toLowerCase();
        if (_nonStreetTokens.any((tok) => lowerCandidate.contains(tok))) {
          continue;
        }

        // Si el fragmento termina con distancia (ej. "Calle 72 in 200 m" o "Av. Caracas en 500 m")
        final cleanedOfDistance = candidate.replaceAll(
          RegExp(
            r'\s+(?:in|en|a|for|durante)\s+\d+(?:[.,]\d+)?\s*(?:m|km|ft|mi|metros?|kil[oó]metros?)\b.*$',
            caseSensitive: false,
          ),
          '',
        ).trim();
        if (cleanedOfDistance.isNotEmpty &&
            cleanedOfDistance != candidate &&
            !_meterRegex.hasMatch(cleanedOfDistance) &&
            !_kmRegex.hasMatch(cleanedOfDistance) &&
            !_nonStreetTokens.any(
              (tok) => cleanedOfDistance.toLowerCase().contains(tok),
            )) {
          return cleanedOfDistance.replaceAll(RegExp(r'[,.\-]+$'), '').trim();
        }

        // Si el fragmento comienza con distancia (ej. "400 m hacia Carrera 7")
        if (_meterRegex.hasMatch(candidate) || _kmRegex.hasMatch(candidate)) {
          final innerMatches = _streetConnectorRegex.allMatches(candidate);
          for (final inner in innerMatches) {
            final innerStreet = inner.group(1)!.trim();
            final lowerInner = innerStreet.toLowerCase();
            if (!_meterRegex.hasMatch(innerStreet) &&
                !_kmRegex.hasMatch(innerStreet) &&
                !_nonStreetTokens.any((tok) => lowerInner.contains(tok))) {
              return innerStreet.replaceAll(RegExp(r'[,.\-]+$'), '').trim();
            }
          }
          continue;
        }
        return candidate.replaceAll(RegExp(r'[,.\-]+$'), '').trim();
      }
    }
    return null;
  }
}

class _NormalizedContent {
  final String title;
  final String body;
  final String sub;
  final String normalizedText;
  final String primaryManeuverText;
  final List<String> usefulRemoteTexts;

  const _NormalizedContent({
    required this.title,
    required this.body,
    required this.sub,
    required this.normalizedText,
    required this.primaryManeuverText,
    required this.usefulRemoteTexts,
  });
}

class _DistanceResult {
  final int meters;
  final String rawText;

  const _DistanceResult({required this.meters, required this.rawText});
}
