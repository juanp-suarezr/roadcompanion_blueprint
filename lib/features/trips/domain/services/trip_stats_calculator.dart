import '../../../fuel_tracker/domain/entities/trip_session.dart';

/// Nivel local de progreso del motociclista (base para gamificación y rankings v2).
class RiderLevel {
  final int tierIndex;
  final String name;
  final double minKm;
  final double? nextLevelKm;

  const RiderLevel({
    required this.tierIndex,
    required this.name,
    required this.minKm,
    this.nextLevelKm,
  });
}

/// Insignia local desbloqueable a partir de los viajes GPS reales del usuario.
class TripAchievement {
  final String id;
  final String title;
  final String subtitle;
  final bool unlocked;
  final String progressLabel;

  const TripAchievement({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.unlocked,
    required this.progressLabel,
  });
}

/// Métricas agregadas del historial de viajes (incluyendo viajes GPS y ajustes
/// manuales de odómetro para reflejar todos los km recorridos).
class TripHistoryStats {
  final int totalTrips;
  final double totalDistanceKm;
  final int totalDurationSeconds;
  final TripSession? longestTrip;
  final double longestTripKm;
  final double averageTripDistanceKm;
  final double averageSpeedKmh;
  final double thisMonthDistanceKm;
  final int thisMonthTrips;
  final int activeDaysCount;
  final int soloTripperTrips;
  final int guidedTrips;
  final RiderLevel currentLevel;
  final RiderLevel? nextLevel;
  final double progressToNextLevel;
  final double kmToNextLevel;
  final List<TripAchievement> achievements;

  const TripHistoryStats({
    required this.totalTrips,
    required this.totalDistanceKm,
    required this.totalDurationSeconds,
    required this.longestTrip,
    required this.longestTripKm,
    required this.averageTripDistanceKm,
    required this.averageSpeedKmh,
    required this.thisMonthDistanceKm,
    required this.thisMonthTrips,
    required this.activeDaysCount,
    required this.soloTripperTrips,
    required this.guidedTrips,
    required this.currentLevel,
    required this.nextLevel,
    required this.progressToNextLevel,
    required this.kmToNextLevel,
    required this.achievements,
  });

  int get unlockedAchievementsCount =>
      achievements.where((a) => a.unlocked).length;
}

/// Filtro temporal para la bitácora de Mis viajes.
enum TripHistoryPeriodFilter {
  all,
  thisMonth,
  last7Days;

  String get label {
    switch (this) {
      case TripHistoryPeriodFilter.all:
        return 'Todos';
      case TripHistoryPeriodFilter.thisMonth:
        return 'Este mes';
      case TripHistoryPeriodFilter.last7Days:
        return 'Últimos 7 días';
    }
  }
}

/// Ordenamiento de la bitácora de Mis viajes (anticipa rankings por viaje/km).
enum TripHistorySortOrder {
  recent,
  longestDistance,
  longestDuration;

  String get label {
    switch (this) {
      case TripHistorySortOrder.recent:
        return 'Recientes';
      case TripHistorySortOrder.longestDistance:
        return 'Más km';
      case TripHistorySortOrder.longestDuration:
        return 'Más tiempo';
    }
  }
}

/// Calculadora pura de estadísticas, niveles e insignias para **Mis viajes**.
class TripStatsCalculator {
  static const List<RiderLevel> levels = [
    RiderLevel(
      tierIndex: 1,
      name: 'Novato en Ruta',
      minKm: 0,
      nextLevelKm: 50,
    ),
    RiderLevel(
      tierIndex: 2,
      name: 'Explorador Urbano',
      minKm: 50,
      nextLevelKm: 250,
    ),
    RiderLevel(
      tierIndex: 3,
      name: 'Viajero de Carretera',
      minKm: 250,
      nextLevelKm: 1000,
    ),
    RiderLevel(
      tierIndex: 4,
      name: 'Rutero REstelar',
      minKm: 1000,
      nextLevelKm: 2500,
    ),
    RiderLevel(
      tierIndex: 5,
      name: 'Leyenda de Asfalto',
      minKm: 2500,
      nextLevelKm: 5000,
    ),
    RiderLevel(
      tierIndex: 6,
      name: 'Embajador REstelar',
      minKm: 5000,
      nextLevelKm: null,
    ),
  ];

  /// Devuelve los viajes completados que cuentan para estadísticas (incluye
  /// rodadas GPS y registros `manualAdjustment` cuando el piloto ajustó su
  /// odómetro manualmente; excluye únicamente un tramo aún grabándose).
  static List<TripSession> completedRealTrips(
    List<TripSession> sessions, {
    String? excludeActiveTripId,
  }) {
    return sessions
        .where(
          (s) => excludeActiveTripId == null || s.id != excludeActiveTripId,
        )
        .toList(growable: false);
  }

  /// Devuelve todas las entradas visibles en el historial visual de Mis viajes,
  /// conservando los registros de `manualAdjustment` (ajustes manuales de odómetro)
  /// y excluyendo únicamente un tramo que todavía esté grabándose.
  static List<TripSession> historyEntries(
    List<TripSession> sessions, {
    String? excludeActiveTripId,
  }) {
    return sessions
        .where(
          (s) => excludeActiveTripId == null || s.id != excludeActiveTripId,
        )
        .toList(growable: false);
  }

  /// Aplica filtro de periodo y ordenamiento a la lista de viajes.
  static List<TripSession> filterAndSort(
    List<TripSession> realTrips, {
    required TripHistoryPeriodFilter period,
    required TripHistorySortOrder sortOrder,
    DateTime? now,
  }) {
    final ref = now ?? DateTime.now();
    final filtered = realTrips.where((trip) {
      switch (period) {
        case TripHistoryPeriodFilter.all:
          return true;
        case TripHistoryPeriodFilter.thisMonth:
          return trip.startedAt.year == ref.year &&
              trip.startedAt.month == ref.month;
        case TripHistoryPeriodFilter.last7Days:
          final cutoff = ref.subtract(const Duration(days: 7));
          return !trip.startedAt.isBefore(cutoff);
      }
    }).toList();

    switch (sortOrder) {
      case TripHistorySortOrder.recent:
        filtered.sort((a, b) => b.startedAt.compareTo(a.startedAt));
        break;
      case TripHistorySortOrder.longestDistance:
        filtered.sort((a, b) {
          final cmp = b.distanceKm.compareTo(a.distanceKm);
          return cmp != 0 ? cmp : b.startedAt.compareTo(a.startedAt);
        });
        break;
      case TripHistorySortOrder.longestDuration:
        filtered.sort((a, b) {
          final cmp = b.durationSeconds.compareTo(a.durationSeconds);
          return cmp != 0 ? cmp : b.startedAt.compareTo(a.startedAt);
        });
        break;
    }

    return List<TripSession>.unmodifiable(filtered);
  }

  /// Calcula el resumen global del piloto (totales, récord, mes actual, nivel e insignias).
  static TripHistoryStats calculate(
    List<TripSession> sessions, {
    String? excludeActiveTripId,
    DateTime? now,
  }) {
    final ref = now ?? DateTime.now();
    final realTrips = completedRealTrips(
      sessions,
      excludeActiveTripId: excludeActiveTripId,
    );

    double totalDistanceKm = 0.0;
    double timedDistanceKm = 0.0;
    int totalDurationSeconds = 0;
    TripSession? longestTrip;
    double thisMonthDistanceKm = 0.0;
    int thisMonthTrips = 0;
    int soloTripperTrips = 0;
    int guidedTrips = 0;
    final activeDays = <String>{};

    for (final trip in realTrips) {
      totalDistanceKm += trip.distanceKm;
      if (trip.durationSeconds > 0) {
        timedDistanceKm += trip.distanceKm;
        totalDurationSeconds += trip.durationSeconds;
      }

      if (longestTrip == null || trip.distanceKm > longestTrip.distanceKm) {
        longestTrip = trip;
      }

      if (trip.startedAt.year == ref.year &&
          trip.startedAt.month == ref.month) {
        thisMonthDistanceKm += trip.distanceKm;
        thisMonthTrips += 1;
      }

      if (trip.mode == TripRecordingMode.freeRide) {
        soloTripperTrips += 1;
      } else if (trip.mode == TripRecordingMode.guidedBridge ||
          trip.mode == TripRecordingMode.internalNav) {
        guidedTrips += 1;
      }

      final dayKey =
          '${trip.startedAt.year}-${trip.startedAt.month}-${trip.startedAt.day}';
      activeDays.add(dayKey);
    }

    final totalTrips = realTrips.length;
    final longestTripKm = longestTrip?.distanceKm ?? 0.0;
    final averageTripDistanceKm = totalTrips > 0
        ? totalDistanceKm / totalTrips
        : 0.0;
    final averageSpeedKmh = totalDurationSeconds > 0
        ? timedDistanceKm / (totalDurationSeconds / 3600.0)
        : 0.0;

    // Resolver nivel actual y progreso
    var currentIdx = 0;
    for (int i = 0; i < levels.length; i++) {
      if (totalDistanceKm >= levels[i].minKm) {
        currentIdx = i;
      }
    }
    final currentLevel = levels[currentIdx];
    final nextLevel = (currentIdx + 1 < levels.length)
        ? levels[currentIdx + 1]
        : null;

    double progressToNextLevel = 1.0;
    double kmToNextLevel = 0.0;
    if (nextLevel != null) {
      final span = nextLevel.minKm - currentLevel.minKm;
      final gained = totalDistanceKm - currentLevel.minKm;
      progressToNextLevel = span > 0 ? (gained / span).clamp(0.0, 1.0) : 1.0;
      kmToNextLevel = (nextLevel.minKm - totalDistanceKm).clamp(
        0.0,
        double.infinity,
      );
    }

    final achievements = <TripAchievement>[
      TripAchievement(
        id: 'first_ride',
        title: 'Primer viaje',
        subtitle: 'Completa tu primer recorrido GPS',
        unlocked: totalTrips >= 1,
        progressLabel: totalTrips >= 1 ? 'Completado' : '0/1',
      ),
      TripAchievement(
        id: 'five_rides',
        title: 'Constancia',
        subtitle: 'Acumula 5 viajes registrados',
        unlocked: totalTrips >= 5,
        progressLabel: '${totalTrips.clamp(0, 5)}/5',
      ),
      TripAchievement(
        id: 'route_50km',
        title: 'Escapada 50 km',
        subtitle: 'Un viaje de al menos 50 km',
        unlocked: longestTripKm >= 50.0,
        progressLabel: '${longestTripKm.clamp(0, 50).toStringAsFixed(0)}/50 km',
      ),
      TripAchievement(
        id: 'route_100km',
        title: 'Centenario en ruta',
        subtitle: 'Un solo viaje de 100 km o más',
        unlocked: longestTripKm >= 100.0,
        progressLabel:
            '${longestTripKm.clamp(0, 100).toStringAsFixed(0)}/100 km',
      ),
      TripAchievement(
        id: 'total_500km',
        title: 'Medio millar',
        subtitle: 'Suma 500 km GPS totales',
        unlocked: totalDistanceKm >= 500.0,
        progressLabel:
            '${totalDistanceKm.clamp(0, 500).toStringAsFixed(0)}/500 km',
      ),
      TripAchievement(
        id: 'total_1000km',
        title: 'Club 1.000 km',
        subtitle: 'Alcanza 1.000 km acumulados',
        unlocked: totalDistanceKm >= 1000.0,
        progressLabel:
            '${totalDistanceKm.clamp(0, 1000).toStringAsFixed(0)}/1000 km',
      ),
    ];

    return TripHistoryStats(
      totalTrips: totalTrips,
      totalDistanceKm: totalDistanceKm,
      totalDurationSeconds: totalDurationSeconds,
      longestTrip: longestTrip,
      longestTripKm: longestTripKm,
      averageTripDistanceKm: averageTripDistanceKm,
      averageSpeedKmh: averageSpeedKmh,
      thisMonthDistanceKm: thisMonthDistanceKm,
      thisMonthTrips: thisMonthTrips,
      activeDaysCount: activeDays.length,
      soloTripperTrips: soloTripperTrips,
      guidedTrips: guidedTrips,
      currentLevel: currentLevel,
      nextLevel: nextLevel,
      progressToNextLevel: progressToNextLevel,
      kmToNextLevel: kmToNextLevel,
      achievements: List<TripAchievement>.unmodifiable(achievements),
    );
  }
}
