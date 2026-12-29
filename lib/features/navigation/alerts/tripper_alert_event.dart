/// Tipos de alerta temporal soportados por la capa aditiva del Tripper Pod.
enum TripperAlertType {
  /// Llamada entrante (prioridad más alta entre alertas).
  incomingCall,

  /// Alerta de lluvia fuerte / tormenta en la zona actual.
  severeWeather,

  /// Alerta de accidente, peligro u objeto en la vía (Waze / Google Maps).
  roadHazard,

  /// Mensaje prioritario (WhatsApp / Telegram / SMS, sujeto a cooldown de 2 min).
  priorityMessage;

  /// Prioridad relativa entre alertas (mayor valor = mayor prioridad).
  int get alertPriority {
    switch (this) {
      case TripperAlertType.incomingCall:
        return 3;
      case TripperAlertType.roadHazard:
      case TripperAlertType.severeWeather:
        return 2;
      case TripperAlertType.priorityMessage:
        return 1;
    }
  }

  static TripperAlertType? fromWireName(String? raw) {
    switch (raw?.trim().toLowerCase()) {
      case 'incoming_call':
      case 'incomingcall':
      case 'call':
        return TripperAlertType.incomingCall;
      case 'priority_message':
      case 'prioritymessage':
      case 'message':
        return TripperAlertType.priorityMessage;
      case 'severe_weather':
      case 'severeweather':
      case 'weather':
        return TripperAlertType.severeWeather;
      case 'road_hazard':
      case 'roadhazard':
      case 'hazard':
      case 'accident':
        return TripperAlertType.roadHazard;
      default:
        return null;
    }
  }
}

/// Evento inmutable de alerta temporal recibido desde notificaciones o monitor de clima.
///
/// Por privacidad no almacena cuerpos de mensajes ni números telefónicos.
class TripperAlertEvent {
  final TripperAlertType type;

  /// Identificador único de notificación o evento para correlación de inicio/cierre.
  final String id;

  /// `true` cuando la notificación/llamada finalizó y debe cerrarse la alerta si sigue activa.
  final bool isCleared;

  /// Clave de zona/evento (usada principalmente en clima para mostrar una sola vez por zona).
  final String? zoneKey;

  /// Paquete o fuente emisora (ej. `com.whatsapp`, `open-meteo`).
  final String? source;

  /// Marca temporal del evento.
  final DateTime createdAt;

  TripperAlertEvent({
    required this.type,
    required this.id,
    this.isCleared = false,
    this.zoneKey,
    this.source,
    DateTime? createdAt,
  }) : createdAt = createdAt ?? DateTime.now();
}
