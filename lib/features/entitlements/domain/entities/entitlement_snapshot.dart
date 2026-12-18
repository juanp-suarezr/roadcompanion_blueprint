import 'package:flutter/foundation.dart';

import 'feature_key.dart';
import 'user_tier.dart';

/// Instantánea inmutable del estado de entitlements y periodo de prueba offline.
class EntitlementSnapshot {
  static const int defaultTrialTripsLimit = 7;

  static const Object _unset = Object();

  final UserTier tier;
  final DateTime? trialStartedAt;
  final DateTime? trialExpiresAt;
  final int trialTripsUsed;
  final int trialTripsLimit;

  /// Mayor marca temporal observada por la app para detectar retrocesos del reloj.
  final DateTime? maxSeenTimestamp;

  /// Última sincronización con facturación (preparado para Google Play Billing).
  final DateTime? lastBillingSyncAt;

  /// Sobrescrituras explícitas de capacidades (feature flags para soporte / Plus).
  final Map<FeatureKey, bool> featureOverrides;

  EntitlementSnapshot({
    this.tier = UserTier.free,
    this.trialStartedAt,
    this.trialExpiresAt,
    this.trialTripsUsed = 0,
    this.trialTripsLimit = defaultTrialTripsLimit,
    this.maxSeenTimestamp,
    this.lastBillingSyncAt,
    Map<FeatureKey, bool> featureOverrides = const {},
  }) : featureOverrides = Map<FeatureKey, bool>.unmodifiable(featureOverrides);

  factory EntitlementSnapshot.initial() => EntitlementSnapshot();

  EntitlementSnapshot copyWith({
    UserTier? tier,
    Object? trialStartedAt = _unset,
    Object? trialExpiresAt = _unset,
    int? trialTripsUsed,
    int? trialTripsLimit,
    Object? maxSeenTimestamp = _unset,
    Object? lastBillingSyncAt = _unset,
    Map<FeatureKey, bool>? featureOverrides,
  }) {
    return EntitlementSnapshot(
      tier: tier ?? this.tier,
      trialStartedAt: identical(trialStartedAt, _unset)
          ? this.trialStartedAt
          : trialStartedAt as DateTime?,
      trialExpiresAt: identical(trialExpiresAt, _unset)
          ? this.trialExpiresAt
          : trialExpiresAt as DateTime?,
      trialTripsUsed: trialTripsUsed ?? this.trialTripsUsed,
      trialTripsLimit: trialTripsLimit ?? this.trialTripsLimit,
      maxSeenTimestamp: identical(maxSeenTimestamp, _unset)
          ? this.maxSeenTimestamp
          : maxSeenTimestamp as DateTime?,
      lastBillingSyncAt: identical(lastBillingSyncAt, _unset)
          ? this.lastBillingSyncAt
          : lastBillingSyncAt as DateTime?,
      featureOverrides: featureOverrides ?? this.featureOverrides,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'tier': tier.name,
      'trialStartedAt': trialStartedAt?.toIso8601String(),
      'trialExpiresAt': trialExpiresAt?.toIso8601String(),
      'trialTripsUsed': trialTripsUsed,
      'trialTripsLimit': trialTripsLimit,
      'maxSeenTimestamp': maxSeenTimestamp?.toIso8601String(),
      'lastBillingSyncAt': lastBillingSyncAt?.toIso8601String(),
      'featureOverrides': {
        for (final entry in featureOverrides.entries)
          entry.key.name: entry.value,
      },
    };
  }

  factory EntitlementSnapshot.fromJson(Map<String, dynamic> json) {
    final overrides = <FeatureKey, bool>{};
    final rawOverrides = json['featureOverrides'];
    if (rawOverrides is Map) {
      for (final entry in rawOverrides.entries) {
        final key = FeatureKey.fromStorageKey(entry.key?.toString());
        final value = entry.value;
        if (key != null && value is bool) {
          overrides[key] = value;
        }
      }
    }

    final rawUsed = json['trialTripsUsed'];
    final rawLimit = json['trialTripsLimit'];

    return EntitlementSnapshot(
      tier: UserTier.fromStorageKey(json['tier'] as String?),
      trialStartedAt: _parseDate(json['trialStartedAt']),
      trialExpiresAt: _parseDate(json['trialExpiresAt']),
      trialTripsUsed: rawUsed is num ? rawUsed.toInt().clamp(0, 100000) : 0,
      trialTripsLimit: rawLimit is num
          ? rawLimit.toInt().clamp(1, 100000)
          : defaultTrialTripsLimit,
      maxSeenTimestamp: _parseDate(json['maxSeenTimestamp']),
      lastBillingSyncAt: _parseDate(json['lastBillingSyncAt']),
      featureOverrides: overrides,
    );
  }

  static DateTime? _parseDate(dynamic raw) {
    if (raw is! String || raw.trim().isEmpty) return null;
    return DateTime.tryParse(raw);
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is EntitlementSnapshot &&
        other.tier == tier &&
        _datesEqual(other.trialStartedAt, trialStartedAt) &&
        _datesEqual(other.trialExpiresAt, trialExpiresAt) &&
        other.trialTripsUsed == trialTripsUsed &&
        other.trialTripsLimit == trialTripsLimit &&
        _datesEqual(other.maxSeenTimestamp, maxSeenTimestamp) &&
        _datesEqual(other.lastBillingSyncAt, lastBillingSyncAt) &&
        mapEquals(other.featureOverrides, featureOverrides);
  }

  @override
  int get hashCode => Object.hash(
    tier,
    trialStartedAt?.millisecondsSinceEpoch,
    trialExpiresAt?.millisecondsSinceEpoch,
    trialTripsUsed,
    trialTripsLimit,
    maxSeenTimestamp?.millisecondsSinceEpoch,
    lastBillingSyncAt?.millisecondsSinceEpoch,
    Object.hashAll(
      featureOverrides.entries.map((e) => Object.hash(e.key, e.value)),
    ),
  );

  static bool _datesEqual(DateTime? a, DateTime? b) {
    if (a == null && b == null) return true;
    if (a == null || b == null) return false;
    return a.isAtSameMomentAs(b);
  }

  @override
  String toString() =>
      'EntitlementSnapshot(tier: ${tier.name}, trialTrips: $trialTripsUsed/$trialTripsLimit, trialExpiresAt: ${trialExpiresAt?.toIso8601String()})';
}
