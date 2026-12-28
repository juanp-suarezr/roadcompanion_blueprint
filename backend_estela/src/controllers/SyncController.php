<?php
declare(strict_types=1);

final class SyncController
{
    public static function push(): never
    {
        $claims = estela_require_auth_claims();
        $userId = (int) $claims['uid'];
        $deviceId = (isset($claims['did']) && (int) $claims['did'] > 0) ? (int) $claims['did'] : null;

        $body = estela_read_json_body();
        $pdo = estela_db();

        $counts = [
            'motorcycles' => 0,
            'odometer_anchors' => 0,
            'fuel_logs' => 0,
            'trip_sessions' => 0,
            'maintenance_reminders' => 0,
            'subscription' => 0,
        ];
        $warnings = [];
        $currentStep = 'init';

        $pdo->beginTransaction();
        try {
            // 1. Upsert motorcycles (primero para resolver motorcycle_local_uuid)
            $currentStep = 'motorcycles';
            if (isset($body['motorcycles']) && is_array($body['motorcycles'])) {
                $stmt = $pdo->prepare(
                    'INSERT INTO motorcycles (
                        local_uuid, user_id, device_id, custom_name, brand, brand_preset, model_name,
                        color, model_year, plate_number, odometer_km, tank_capacity_liters, has_first_service,
                        first_service_km, recurring_service_interval_km, chain_interval_km,
                        paired_tripper_mac, paired_tripper_name, is_primary, deleted_at, client_updated_at
                     ) VALUES (
                        :local_uuid, :user_id, :device_id, :custom_name, :brand, :brand_preset, :model_name,
                        :color, :model_year, :plate_number, :odometer_km, :tank_capacity_liters, :has_first_service,
                        :first_service_km, :recurring_service_interval_km, :chain_interval_km,
                        :paired_tripper_mac, :paired_tripper_name, :is_primary, :deleted_at, :client_updated_at
                     )
                     ON DUPLICATE KEY UPDATE
                        user_id = COALESCE(user_id, VALUES(user_id)),
                        device_id = COALESCE(VALUES(device_id), device_id),
                        custom_name = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND VALUES(client_updated_at) >= client_updated_at, VALUES(custom_name), custom_name),
                        brand = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND VALUES(client_updated_at) >= client_updated_at, VALUES(brand), brand),
                        brand_preset = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND VALUES(client_updated_at) >= client_updated_at, VALUES(brand_preset), brand_preset),
                        model_name = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND VALUES(client_updated_at) >= client_updated_at, VALUES(model_name), model_name),
                        color = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND (VALUES(client_updated_at) >= client_updated_at OR color IS NULL), COALESCE(VALUES(color), color), color),
                        model_year = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND (VALUES(client_updated_at) >= client_updated_at OR model_year IS NULL), COALESCE(VALUES(model_year), model_year), model_year),
                        plate_number = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND (VALUES(client_updated_at) >= client_updated_at OR plate_number IS NULL), COALESCE(VALUES(plate_number), plate_number), plate_number),
                        odometer_km = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND (VALUES(client_updated_at) >= client_updated_at OR odometer_km IS NULL), COALESCE(VALUES(odometer_km), odometer_km), odometer_km),
                        tank_capacity_liters = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND VALUES(client_updated_at) >= client_updated_at, VALUES(tank_capacity_liters), tank_capacity_liters),
                        has_first_service = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND VALUES(client_updated_at) >= client_updated_at, VALUES(has_first_service), has_first_service),
                        first_service_km = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND VALUES(client_updated_at) >= client_updated_at, VALUES(first_service_km), first_service_km),
                        recurring_service_interval_km = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND VALUES(client_updated_at) >= client_updated_at, VALUES(recurring_service_interval_km), recurring_service_interval_km),
                        chain_interval_km = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND VALUES(client_updated_at) >= client_updated_at, VALUES(chain_interval_km), chain_interval_km),
                        paired_tripper_mac = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND (VALUES(client_updated_at) >= client_updated_at OR paired_tripper_mac IS NULL), COALESCE(VALUES(paired_tripper_mac), paired_tripper_mac), paired_tripper_mac),
                        paired_tripper_name = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND (VALUES(client_updated_at) >= client_updated_at OR paired_tripper_name IS NULL), COALESCE(VALUES(paired_tripper_name), paired_tripper_name), paired_tripper_name),
                        is_primary = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND VALUES(client_updated_at) >= client_updated_at, VALUES(is_primary), is_primary),
                        deleted_at = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND VALUES(client_updated_at) >= client_updated_at, VALUES(deleted_at), deleted_at),
                        client_updated_at = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND VALUES(client_updated_at) >= client_updated_at, VALUES(client_updated_at), client_updated_at)'
                );

                foreach ($body['motorcycles'] as $item) {
                    if (!is_array($item) || empty($item['local_uuid'])) {
                        continue;
                    }
                    $mac = isset($item['paired_tripper_mac']) && trim((string) $item['paired_tripper_mac']) !== ''
                        ? strtoupper(trim((string) $item['paired_tripper_mac']))
                        : null;
                    $preset = ($item['brand_preset'] ?? 'royal_enfield') === 'other' ? 'other' : 'royal_enfield';
                    $color = isset($item['color']) && trim((string) $item['color']) !== ''
                        ? substr(trim((string) $item['color']), 0, 60)
                        : null;
                    $rawYear = $item['model_year'] ?? null;
                    $modelYear = (is_numeric($rawYear) && (int) $rawYear >= 1950 && (int) $rawYear <= 2100)
                        ? (int) $rawYear
                        : null;
                    $rawPlate = $item['plate_number'] ?? ($item['plate'] ?? null);
                    $plateNumber = (is_string($rawPlate) && trim($rawPlate) !== '')
                        ? strtoupper(substr(preg_replace('/[\s-]+/', '', trim($rawPlate)) ?? '', 0, 24))
                        : null;
                    $rawOdo = $item['odometer_km'] ?? null;
                    $odometerKm = (is_numeric($rawOdo) && (float) $rawOdo >= 0)
                        ? (float) $rawOdo
                        : null;

                    $rawMotoUuid = substr(trim((string) $item['local_uuid']), 0, 64);
                    $scopedMotoUuid = self::resolveScopedLocalUuid($pdo, 'motorcycles', $userId, $rawMotoUuid);

                    $stmt->execute([
                        ':local_uuid' => $scopedMotoUuid,
                        ':user_id' => $userId,
                        ':device_id' => $deviceId,
                        ':custom_name' => substr(trim((string) ($item['custom_name'] ?? 'Mi Moto')), 0, 100),
                        ':brand' => substr(trim((string) ($item['brand'] ?? 'Royal Enfield')), 0, 80),
                        ':brand_preset' => $preset,
                        ':model_name' => substr(trim((string) ($item['model_name'] ?? 'Meteor 350')), 0, 100),
                        ':color' => $color,
                        ':model_year' => $modelYear,
                        ':plate_number' => $plateNumber,
                        ':odometer_km' => $odometerKm,
                        ':tank_capacity_liters' => (float) ($item['tank_capacity_liters'] ?? 15.0),
                        ':has_first_service' => !empty($item['has_first_service']) ? 1 : 0,
                        ':first_service_km' => (float) ($item['first_service_km'] ?? 500.0),
                        ':recurring_service_interval_km' => (float) ($item['recurring_service_interval_km'] ?? 5000.0),
                        ':chain_interval_km' => (float) ($item['chain_interval_km'] ?? 500.0),
                        ':paired_tripper_mac' => $mac,
                        ':paired_tripper_name' => isset($item['paired_tripper_name']) ? substr(trim((string) $item['paired_tripper_name']), 0, 64) : null,
                        ':is_primary' => !empty($item['is_primary']) ? 1 : 0,
                        ':deleted_at' => estela_parse_iso_to_mysql($item['deleted_at'] ?? null),
                        ':client_updated_at' => estela_parse_iso_to_mysql($item['client_updated_at'] ?? null) ?? gmdate('Y-m-d H:i:s'),
                    ]);
                    $counts['motorcycles']++;
                }
            }

            // Mapa local_uuid -> id para las motos del usuario (incluye alias sin prefijo u{uid}::)
            $motoMap = self::loadUserMotorcycleMap($pdo, $userId);
            $fallbackMotoId = $motoMap !== [] ? (int) reset($motoMap) : null;

            // Si llegaron viajes/tanqueadas/alertas y el usuario aún no tiene moto en BD,
            // garantizar una moto base para que jamás se descarte un viaje silenciosamente.
            $hasDependentRecords =
                (!empty($body['trip_sessions']) && is_array($body['trip_sessions'])) ||
                (!empty($body['fuel_logs']) && is_array($body['fuel_logs'])) ||
                (!empty($body['maintenance_reminders']) && is_array($body['maintenance_reminders']));
            if ($fallbackMotoId === null && $hasDependentRecords) {
                $fallbackUuid = self::resolveScopedLocalUuid($pdo, 'motorcycles', $userId, 'moto_primary');
                $insDefaultMoto = $pdo->prepare(
                    'INSERT INTO motorcycles (
                        local_uuid, user_id, device_id, custom_name, brand, brand_preset, model_name,
                        is_primary, client_updated_at
                     ) VALUES (
                        :local_uuid, :user_id, :device_id, :custom_name, :brand, :brand_preset, :model_name,
                        1, :client_updated_at
                     )
                     ON DUPLICATE KEY UPDATE user_id = COALESCE(user_id, VALUES(user_id))'
                );
                $insDefaultMoto->execute([
                    ':local_uuid' => $fallbackUuid,
                    ':user_id' => $userId,
                    ':device_id' => $deviceId,
                    ':custom_name' => 'Mi Moto',
                    ':brand' => 'Royal Enfield',
                    ':brand_preset' => 'royal_enfield',
                    ':model_name' => 'Motocicleta',
                    ':client_updated_at' => gmdate('Y-m-d H:i:s'),
                ]);
                $motoMap = self::loadUserMotorcycleMap($pdo, $userId);
                $fallbackMotoId = $motoMap !== [] ? (int) reset($motoMap) : null;
            }

            // 2. Upsert odometer_anchors
            $currentStep = 'odometer_anchors';
            if (isset($body['odometer_anchors']) && is_array($body['odometer_anchors'])) {
                $stmt = $pdo->prepare(
                    'INSERT INTO odometer_anchors (
                        local_uuid, user_id, motorcycle_id, odometer_km, source,
                        previous_estimated_km, delta_km, recorded_at, deleted_at, client_updated_at
                     ) VALUES (
                        :local_uuid, :user_id, :motorcycle_id, :odometer_km, :source,
                        :previous_estimated_km, :delta_km, :recorded_at, :deleted_at, :client_updated_at
                     )
                     ON DUPLICATE KEY UPDATE
                        odometer_km = IF(user_id = VALUES(user_id) AND VALUES(client_updated_at) >= client_updated_at, VALUES(odometer_km), odometer_km),
                        source = IF(user_id = VALUES(user_id) AND VALUES(client_updated_at) >= client_updated_at, VALUES(source), source),
                        previous_estimated_km = IF(user_id = VALUES(user_id) AND VALUES(client_updated_at) >= client_updated_at, VALUES(previous_estimated_km), previous_estimated_km),
                        delta_km = IF(user_id = VALUES(user_id) AND VALUES(client_updated_at) >= client_updated_at, VALUES(delta_km), delta_km),
                        recorded_at = IF(user_id = VALUES(user_id) AND VALUES(client_updated_at) >= client_updated_at, VALUES(recorded_at), recorded_at),
                        deleted_at = IF(user_id = VALUES(user_id) AND VALUES(client_updated_at) >= client_updated_at, VALUES(deleted_at), deleted_at),
                        client_updated_at = IF(user_id = VALUES(user_id) AND VALUES(client_updated_at) >= client_updated_at, VALUES(client_updated_at), client_updated_at)'
                );

                foreach ($body['odometer_anchors'] as $item) {
                    if (!is_array($item) || empty($item['local_uuid'])) {
                        continue;
                    }
                    $motoId = self::resolveMotoId($motoMap, $item['motorcycle_local_uuid'] ?? null);
                    if ($motoId === null) {
                        $warnings[] = 'odometer_anchor omitido por motorcycle_local_uuid inexistente: ' . $item['local_uuid'];
                        continue;
                    }
                    $source = in_array($item['source'] ?? '', ['initial', 'manual_adjust', 'fuel_log'], true)
                        ? (string) $item['source']
                        : 'initial';

                    $rawAnchorUuid = substr(trim((string) $item['local_uuid']), 0, 64);
                    $stmt->execute([
                        ':local_uuid' => self::resolveScopedLocalUuid($pdo, 'odometer_anchors', $userId, $rawAnchorUuid),
                        ':user_id' => $userId,
                        ':motorcycle_id' => $motoId,
                        ':odometer_km' => (float) ($item['odometer_km'] ?? 0),
                        ':source' => $source,
                        ':previous_estimated_km' => isset($item['previous_estimated_km']) ? (float) $item['previous_estimated_km'] : null,
                        ':delta_km' => isset($item['delta_km']) ? (float) $item['delta_km'] : null,
                        ':recorded_at' => estela_parse_iso_to_mysql($item['recorded_at'] ?? null) ?? gmdate('Y-m-d H:i:s'),
                        ':deleted_at' => estela_parse_iso_to_mysql($item['deleted_at'] ?? null),
                        ':client_updated_at' => estela_parse_iso_to_mysql($item['client_updated_at'] ?? null) ?? gmdate('Y-m-d H:i:s'),
                    ]);
                    $counts['odometer_anchors']++;
                }
            }

            // 3. Upsert fuel_logs
            $currentStep = 'fuel_logs';
            if (isset($body['fuel_logs']) && is_array($body['fuel_logs'])) {
                $stmt = $pdo->prepare(
                    'INSERT INTO fuel_logs (
                        local_uuid, user_id, motorcycle_id, logged_at, odometer_km,
                        volume_amount, volume_unit, total_cost, currency, is_full_tank,
                        station_name, notes, deleted_at, client_updated_at
                     ) VALUES (
                        :local_uuid, :user_id, :motorcycle_id, :logged_at, :odometer_km,
                        :volume_amount, :volume_unit, :total_cost, :currency, :is_full_tank,
                        :station_name, :notes, :deleted_at, :client_updated_at
                     )
                     ON DUPLICATE KEY UPDATE
                        logged_at = IF(user_id = VALUES(user_id) AND VALUES(client_updated_at) >= client_updated_at, VALUES(logged_at), logged_at),
                        odometer_km = IF(user_id = VALUES(user_id) AND VALUES(client_updated_at) >= client_updated_at, VALUES(odometer_km), odometer_km),
                        volume_amount = IF(user_id = VALUES(user_id) AND VALUES(client_updated_at) >= client_updated_at, VALUES(volume_amount), volume_amount),
                        volume_unit = IF(user_id = VALUES(user_id) AND VALUES(client_updated_at) >= client_updated_at, VALUES(volume_unit), volume_unit),
                        total_cost = IF(user_id = VALUES(user_id) AND VALUES(client_updated_at) >= client_updated_at, VALUES(total_cost), total_cost),
                        currency = IF(user_id = VALUES(user_id) AND VALUES(client_updated_at) >= client_updated_at, VALUES(currency), currency),
                        is_full_tank = IF(user_id = VALUES(user_id) AND VALUES(client_updated_at) >= client_updated_at, VALUES(is_full_tank), is_full_tank),
                        station_name = IF(user_id = VALUES(user_id) AND VALUES(client_updated_at) >= client_updated_at, VALUES(station_name), station_name),
                        notes = IF(user_id = VALUES(user_id) AND VALUES(client_updated_at) >= client_updated_at, VALUES(notes), notes),
                        deleted_at = IF(user_id = VALUES(user_id) AND VALUES(client_updated_at) >= client_updated_at, VALUES(deleted_at), deleted_at),
                        client_updated_at = IF(user_id = VALUES(user_id) AND VALUES(client_updated_at) >= client_updated_at, VALUES(client_updated_at), client_updated_at)'
                );

                foreach ($body['fuel_logs'] as $item) {
                    if (!is_array($item) || empty($item['local_uuid'])) {
                        continue;
                    }
                    $motoId = self::resolveMotoId($motoMap, $item['motorcycle_local_uuid'] ?? ($item['motorcycle_id'] ?? null)) ?? $fallbackMotoId;
                    if ($motoId === null) {
                        $warnings[] = 'fuel_log omitido por motorcycle_local_uuid inexistente: ' . $item['local_uuid'];
                        continue;
                    }
                    $unit = strtoupper(trim((string) ($item['volume_unit'] ?? 'gal'))) === 'L' ? 'L' : 'gal';
                    $currency = strtoupper(substr(trim((string) ($item['currency'] ?? 'COP')), 0, 3)) ?: 'COP';
                    // Aceptar tanqueadas rápidas de 2 campos (odometer_km y volume_amount/volume en null o 0)
                    $rawOdo = $item['odometer_km'] ?? 0;
                    $odometerKm = is_numeric($rawOdo) && (float) $rawOdo >= 0 ? (float) $rawOdo : 0.0;
                    $rawVol = $item['volume_amount'] ?? ($item['volume'] ?? 0);
                    $volumeAmount = is_numeric($rawVol) && (float) $rawVol >= 0 ? (float) $rawVol : 0.0;

                    $rawFuelUuid = substr(trim((string) $item['local_uuid']), 0, 64);
                    $stmt->execute([
                        ':local_uuid' => self::resolveScopedLocalUuid($pdo, 'fuel_logs', $userId, $rawFuelUuid),
                        ':user_id' => $userId,
                        ':motorcycle_id' => $motoId,
                        ':logged_at' => estela_parse_iso_to_mysql($item['logged_at'] ?? ($item['timestamp'] ?? null)) ?? gmdate('Y-m-d H:i:s'),
                        ':odometer_km' => $odometerKm,
                        ':volume_amount' => $volumeAmount,
                        ':volume_unit' => $unit,
                        ':total_cost' => max(0.0, (float) ($item['total_cost'] ?? 0)),
                        ':currency' => $currency,
                        ':is_full_tank' => isset($item['is_full_tank']) ? (!empty($item['is_full_tank']) ? 1 : 0) : 0,
                        ':station_name' => isset($item['station_name']) && trim((string) $item['station_name']) !== '' ? substr(trim((string) $item['station_name']), 0, 120) : null,
                        ':notes' => isset($item['notes']) && trim((string) $item['notes']) !== '' ? (string) $item['notes'] : null,
                        ':deleted_at' => estela_parse_iso_to_mysql($item['deleted_at'] ?? null),
                        ':client_updated_at' => estela_parse_iso_to_mysql($item['client_updated_at'] ?? null) ?? gmdate('Y-m-d H:i:s'),
                    ]);
                    $counts['fuel_logs']++;
                }
            }

            // 4. Upsert trip_sessions (soporte seguro para navigation_app, route_stops e incomplete_gps si existen en BD)
            $currentStep = 'trip_sessions';
            if (isset($body['trip_sessions']) && is_array($body['trip_sessions'])) {
                $hasExtendedTripCols =
                    self::tableHasColumn($pdo, 'trip_sessions', 'navigation_app') &&
                    self::tableHasColumn($pdo, 'trip_sessions', 'route_stops') &&
                    self::tableHasColumn($pdo, 'trip_sessions', 'incomplete_gps');

                if ($hasExtendedTripCols) {
                    $stmt = $pdo->prepare(
                        'INSERT INTO trip_sessions (
                            local_uuid, user_id, motorcycle_id, started_at, ended_at,
                            distance_km, duration_seconds, mode, navigation_app, had_external_navigation,
                            point_count, incomplete_gps, estimated_avg_speed_kmh, odometer_start_km, odometer_end_km,
                            title, notes, route_stops, deleted_at, client_updated_at
                         ) VALUES (
                            :local_uuid, :user_id, :motorcycle_id, :started_at, :ended_at,
                            :distance_km, :duration_seconds, :mode, :navigation_app, :had_external_navigation,
                            :point_count, :incomplete_gps, :estimated_avg_speed_kmh, :odometer_start_km, :odometer_end_km,
                            :title, :notes, :route_stops, :deleted_at, :client_updated_at
                         )
                         ON DUPLICATE KEY UPDATE
                            user_id = COALESCE(user_id, VALUES(user_id)),
                            motorcycle_id = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND VALUES(client_updated_at) >= client_updated_at, VALUES(motorcycle_id), motorcycle_id),
                            started_at = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND VALUES(client_updated_at) >= client_updated_at, VALUES(started_at), started_at),
                            ended_at = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND VALUES(client_updated_at) >= client_updated_at, VALUES(ended_at), ended_at),
                            distance_km = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND VALUES(client_updated_at) >= client_updated_at, VALUES(distance_km), distance_km),
                            duration_seconds = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND VALUES(client_updated_at) >= client_updated_at, VALUES(duration_seconds), duration_seconds),
                            mode = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND VALUES(client_updated_at) >= client_updated_at, VALUES(mode), mode),
                            navigation_app = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND (VALUES(client_updated_at) >= client_updated_at OR navigation_app = \'none\'), IF(VALUES(navigation_app) <> \'none\', VALUES(navigation_app), navigation_app), navigation_app),
                            had_external_navigation = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND VALUES(client_updated_at) >= client_updated_at, VALUES(had_external_navigation), had_external_navigation),
                            point_count = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND VALUES(client_updated_at) >= client_updated_at, VALUES(point_count), point_count),
                            incomplete_gps = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND VALUES(client_updated_at) >= client_updated_at, VALUES(incomplete_gps), incomplete_gps),
                            estimated_avg_speed_kmh = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND VALUES(client_updated_at) >= client_updated_at, VALUES(estimated_avg_speed_kmh), estimated_avg_speed_kmh),
                            odometer_start_km = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND VALUES(client_updated_at) >= client_updated_at, VALUES(odometer_start_km), odometer_start_km),
                            odometer_end_km = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND VALUES(client_updated_at) >= client_updated_at, VALUES(odometer_end_km), odometer_end_km),
                            title = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND (VALUES(client_updated_at) >= client_updated_at OR title IS NULL), VALUES(title), title),
                            notes = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND (VALUES(client_updated_at) >= client_updated_at OR notes IS NULL), VALUES(notes), notes),
                            route_stops = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND (VALUES(client_updated_at) >= client_updated_at OR route_stops IS NULL), COALESCE(VALUES(route_stops), route_stops), route_stops),
                            deleted_at = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND VALUES(client_updated_at) >= client_updated_at, VALUES(deleted_at), deleted_at),
                            client_updated_at = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND VALUES(client_updated_at) >= client_updated_at, VALUES(client_updated_at), client_updated_at)'
                    );
                } else {
                    $stmt = $pdo->prepare(
                        'INSERT INTO trip_sessions (
                            local_uuid, user_id, motorcycle_id, started_at, ended_at,
                            distance_km, duration_seconds, mode, had_external_navigation,
                            point_count, estimated_avg_speed_kmh, odometer_start_km, odometer_end_km,
                            title, notes, deleted_at, client_updated_at
                         ) VALUES (
                            :local_uuid, :user_id, :motorcycle_id, :started_at, :ended_at,
                            :distance_km, :duration_seconds, :mode, :had_external_navigation,
                            :point_count, :estimated_avg_speed_kmh, :odometer_start_km, :odometer_end_km,
                            :title, :notes, :deleted_at, :client_updated_at
                         )
                         ON DUPLICATE KEY UPDATE
                            user_id = COALESCE(user_id, VALUES(user_id)),
                            motorcycle_id = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND VALUES(client_updated_at) >= client_updated_at, VALUES(motorcycle_id), motorcycle_id),
                            started_at = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND VALUES(client_updated_at) >= client_updated_at, VALUES(started_at), started_at),
                            ended_at = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND VALUES(client_updated_at) >= client_updated_at, VALUES(ended_at), ended_at),
                            distance_km = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND VALUES(client_updated_at) >= client_updated_at, VALUES(distance_km), distance_km),
                            duration_seconds = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND VALUES(client_updated_at) >= client_updated_at, VALUES(duration_seconds), duration_seconds),
                            mode = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND VALUES(client_updated_at) >= client_updated_at, VALUES(mode), mode),
                            had_external_navigation = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND VALUES(client_updated_at) >= client_updated_at, VALUES(had_external_navigation), had_external_navigation),
                            point_count = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND VALUES(client_updated_at) >= client_updated_at, VALUES(point_count), point_count),
                            estimated_avg_speed_kmh = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND VALUES(client_updated_at) >= client_updated_at, VALUES(estimated_avg_speed_kmh), estimated_avg_speed_kmh),
                            odometer_start_km = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND VALUES(client_updated_at) >= client_updated_at, VALUES(odometer_start_km), odometer_start_km),
                            odometer_end_km = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND VALUES(client_updated_at) >= client_updated_at, VALUES(odometer_end_km), odometer_end_km),
                            title = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND (VALUES(client_updated_at) >= client_updated_at OR title IS NULL), VALUES(title), title),
                            notes = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND (VALUES(client_updated_at) >= client_updated_at OR notes IS NULL), VALUES(notes), notes),
                            deleted_at = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND VALUES(client_updated_at) >= client_updated_at, VALUES(deleted_at), deleted_at),
                            client_updated_at = IF((user_id = VALUES(user_id) OR user_id IS NULL) AND VALUES(client_updated_at) >= client_updated_at, VALUES(client_updated_at), client_updated_at)'
                    );
                }

                $validModes = ['free_ride', 'guided_bridge', 'internal_nav', 'manual_adjustment'];
                $validNavApps = ['google_maps', 'waze', 'internal_map', 'none'];
                $skippedTrips = 0;
                foreach ($body['trip_sessions'] as $item) {
                    if (!is_array($item) || empty($item['local_uuid'])) {
                        continue;
                    }
                    $motoId = self::resolveMotoId($motoMap, $item['motorcycle_local_uuid'] ?? ($item['motorcycle_id'] ?? null)) ?? $fallbackMotoId;
                    if ($motoId === null) {
                        $skippedTrips++;
                        $warnings[] = 'trip_session omitido por motorcycle_local_uuid inexistente: ' . $item['local_uuid'];
                        continue;
                    }
                    $mode = in_array($item['mode'] ?? '', $validModes, true) ? (string) $item['mode'] : 'free_ride';
                    $rawNavApp = strtolower(trim((string) ($item['navigation_app'] ?? 'none')));
                    $navApp = in_array($rawNavApp, $validNavApps, true) ? $rawNavApp : 'none';
                    $routeStopsJson = null;
                    if (isset($item['route_stops']) && is_array($item['route_stops'])) {
                        $cleanStops = [];
                        foreach ($item['route_stops'] as $stop) {
                            $s = trim((string) $stop);
                            if ($s !== '') {
                                $cleanStops[] = substr($s, 0, 120);
                            }
                        }
                        if ($cleanStops !== []) {
                            $encodedStops = json_encode($cleanStops, JSON_UNESCAPED_UNICODE);
                            if (is_string($encodedStops)) {
                                $routeStopsJson = $encodedStops;
                            }
                        }
                    }
                    $title = isset($item['title']) && trim((string) $item['title']) !== ''
                        ? substr(trim((string) $item['title']), 0, 120)
                        : null;
                    $notes = isset($item['notes']) && trim((string) $item['notes']) !== ''
                        ? (string) $item['notes']
                        : null;
                    $rawTripUuid = substr(trim((string) $item['local_uuid']), 0, 64);
                    $scopedTripUuid = self::resolveScopedLocalUuid($pdo, 'trip_sessions', $userId, $rawTripUuid);
                    $distanceKm = is_numeric($item['distance_km'] ?? null)
                        ? max(0.0, min(999999.999, (float) $item['distance_km']))
                        : 0.0;
                    $avgSpeedKmh = is_numeric($item['estimated_avg_speed_kmh'] ?? null)
                        ? max(0.0, min(999.99, (float) $item['estimated_avg_speed_kmh']))
                        : 0.0;
                    $odoStart = isset($item['odometer_start_km']) && is_numeric($item['odometer_start_km'])
                        ? max(0.0, min(9999999.99, (float) $item['odometer_start_km']))
                        : null;
                    $odoEnd = isset($item['odometer_end_km']) && is_numeric($item['odometer_end_km'])
                        ? max(0.0, min(9999999.99, (float) $item['odometer_end_km']))
                        : null;

                    $tripParams = [
                        ':local_uuid' => $scopedTripUuid,
                        ':user_id' => $userId,
                        ':motorcycle_id' => $motoId,
                        ':started_at' => estela_parse_iso_to_mysql($item['started_at'] ?? null) ?? gmdate('Y-m-d H:i:s'),
                        ':ended_at' => estela_parse_iso_to_mysql($item['ended_at'] ?? null),
                        ':distance_km' => $distanceKm,
                        ':duration_seconds' => max(0, (int) ($item['duration_seconds'] ?? 0)),
                        ':mode' => $mode,
                        ':had_external_navigation' => !empty($item['had_external_navigation']) ? 1 : 0,
                        ':point_count' => max(0, (int) ($item['point_count'] ?? 0)),
                        ':estimated_avg_speed_kmh' => $avgSpeedKmh,
                        ':odometer_start_km' => $odoStart,
                        ':odometer_end_km' => $odoEnd,
                        ':title' => $title,
                        ':notes' => $notes,
                        ':deleted_at' => estela_parse_iso_to_mysql($item['deleted_at'] ?? null),
                        ':client_updated_at' => estela_parse_iso_to_mysql($item['client_updated_at'] ?? null) ?? gmdate('Y-m-d H:i:s'),
                    ];
                    if ($hasExtendedTripCols) {
                        $tripParams[':navigation_app'] = $navApp;
                        $tripParams[':incomplete_gps'] = !empty($item['incomplete_gps']) ? 1 : 0;
                        $tripParams[':route_stops'] = $routeStopsJson;
                    }
                    $stmt->execute($tripParams);
                    $counts['trip_sessions']++;
                }

                if ($skippedTrips > 0 && $counts['trip_sessions'] === 0) {
                    if ($pdo->inTransaction()) {
                        $pdo->rollBack();
                    }
                    estela_error_response(
                        'TRIP_MOTORCYCLE_NOT_FOUND',
                        'No se pudieron guardar los viajes porque no se encontró una motocicleta asociada para esta cuenta.',
                        422
                    );
                }
            }

            // 5. Upsert maintenance_reminders
            $currentStep = 'maintenance_reminders';
            if (isset($body['maintenance_reminders']) && is_array($body['maintenance_reminders'])) {
                $stmt = $pdo->prepare(
                    'INSERT INTO maintenance_reminders (
                        local_uuid, user_id, motorcycle_id, title, category, trigger_type,
                        last_service_km, interval_km, next_due_km, next_override_due_km,
                        recurring_interval_km, purchase_date, next_due_date, plate_number,
                        notes, is_active, deleted_at, client_updated_at
                     ) VALUES (
                        :local_uuid, :user_id, :motorcycle_id, :title, :category, :trigger_type,
                        :last_service_km, :interval_km, :next_due_km, :next_override_due_km,
                        :recurring_interval_km, :purchase_date, :next_due_date, :plate_number,
                        :notes, :is_active, :deleted_at, :client_updated_at
                     )
                     ON DUPLICATE KEY UPDATE
                        motorcycle_id = IF(user_id = VALUES(user_id) AND VALUES(client_updated_at) >= client_updated_at, VALUES(motorcycle_id), motorcycle_id),
                        title = IF(user_id = VALUES(user_id) AND VALUES(client_updated_at) >= client_updated_at, VALUES(title), title),
                        category = IF(user_id = VALUES(user_id) AND VALUES(client_updated_at) >= client_updated_at, VALUES(category), category),
                        trigger_type = IF(user_id = VALUES(user_id) AND VALUES(client_updated_at) >= client_updated_at, VALUES(trigger_type), trigger_type),
                        last_service_km = IF(user_id = VALUES(user_id) AND VALUES(client_updated_at) >= client_updated_at, VALUES(last_service_km), last_service_km),
                        interval_km = IF(user_id = VALUES(user_id) AND VALUES(client_updated_at) >= client_updated_at, VALUES(interval_km), interval_km),
                        next_due_km = IF(user_id = VALUES(user_id) AND VALUES(client_updated_at) >= client_updated_at, VALUES(next_due_km), next_due_km),
                        next_override_due_km = IF(user_id = VALUES(user_id) AND VALUES(client_updated_at) >= client_updated_at, VALUES(next_override_due_km), next_override_due_km),
                        recurring_interval_km = IF(user_id = VALUES(user_id) AND VALUES(client_updated_at) >= client_updated_at, VALUES(recurring_interval_km), recurring_interval_km),
                        purchase_date = IF(user_id = VALUES(user_id) AND VALUES(client_updated_at) >= client_updated_at, VALUES(purchase_date), purchase_date),
                        next_due_date = IF(user_id = VALUES(user_id) AND VALUES(client_updated_at) >= client_updated_at, VALUES(next_due_date), next_due_date),
                        plate_number = IF(user_id = VALUES(user_id) AND VALUES(client_updated_at) >= client_updated_at, VALUES(plate_number), plate_number),
                        notes = IF(user_id = VALUES(user_id) AND VALUES(client_updated_at) >= client_updated_at, VALUES(notes), notes),
                        is_active = IF(user_id = VALUES(user_id) AND VALUES(client_updated_at) >= client_updated_at, VALUES(is_active), is_active),
                        deleted_at = IF(user_id = VALUES(user_id) AND VALUES(client_updated_at) >= client_updated_at, VALUES(deleted_at), deleted_at),
                        client_updated_at = IF(user_id = VALUES(user_id) AND VALUES(client_updated_at) >= client_updated_at, VALUES(client_updated_at), client_updated_at)'
                );

                $validCats = ['oil', 'service', 'chain', 'tires', 'docs', 'other'];
                $validTriggers = ['km', 'date', 'both'];

                foreach ($body['maintenance_reminders'] as $item) {
                    if (!is_array($item) || empty($item['local_uuid'])) {
                        continue;
                    }
                    $motoId = self::resolveMotoId($motoMap, $item['motorcycle_local_uuid'] ?? ($item['motorcycle_id'] ?? null)) ?? $fallbackMotoId;
                    if ($motoId === null) {
                        $warnings[] = 'maintenance_reminder omitido por motorcycle_local_uuid inexistente: ' . $item['local_uuid'];
                        continue;
                    }
                    $rawCat = (string) ($item['category'] ?? ($item['type'] ?? 'service'));
                    $cat = in_array($rawCat, $validCats, true) ? $rawCat : 'service';
                    $trigger = in_array($item['trigger_type'] ?? '', $validTriggers, true) ? (string) $item['trigger_type'] : 'km';
                    $rawNextDueKm = $item['next_due_km'] ?? ($item['target_odometer_km'] ?? null);
                    $rawDueDate = $item['next_due_date'] ?? ($item['due_date'] ?? null);
                    $rawPlate = $item['plate_number'] ?? ($item['plate'] ?? null);
                    $plateNumber = (is_string($rawPlate) && trim($rawPlate) !== '')
                        ? strtoupper(substr(preg_replace('/[\s-]+/', '', trim($rawPlate)) ?? '', 0, 24))
                        : null;
                    $notes = isset($item['notes']) && trim((string) $item['notes']) !== ''
                        ? (string) $item['notes']
                        : null;

                    $rawRemUuid = substr(trim((string) $item['local_uuid']), 0, 64);
                    $stmt->execute([
                        ':local_uuid' => self::resolveScopedLocalUuid($pdo, 'maintenance_reminders', $userId, $rawRemUuid),
                        ':user_id' => $userId,
                        ':motorcycle_id' => $motoId,
                        ':title' => substr(trim((string) ($item['title'] ?? 'Mantenimiento')), 0, 120),
                        ':category' => $cat,
                        ':trigger_type' => $trigger,
                        ':last_service_km' => isset($item['last_service_km']) && is_numeric($item['last_service_km']) ? (float) $item['last_service_km'] : null,
                        ':interval_km' => isset($item['interval_km']) && is_numeric($item['interval_km']) ? (float) $item['interval_km'] : null,
                        ':next_due_km' => is_numeric($rawNextDueKm) ? (float) $rawNextDueKm : null,
                        ':next_override_due_km' => isset($item['next_override_due_km']) && is_numeric($item['next_override_due_km']) ? (float) $item['next_override_due_km'] : null,
                        ':recurring_interval_km' => isset($item['recurring_interval_km']) && is_numeric($item['recurring_interval_km']) ? (float) $item['recurring_interval_km'] : null,
                        ':purchase_date' => estela_parse_iso_to_mysql($item['purchase_date'] ?? null),
                        ':next_due_date' => estela_parse_iso_to_mysql($rawDueDate),
                        ':plate_number' => $plateNumber,
                        ':notes' => $notes,
                        ':is_active' => isset($item['is_active']) ? (!empty($item['is_active']) ? 1 : 0) : 1,
                        ':deleted_at' => estela_parse_iso_to_mysql($item['deleted_at'] ?? null),
                        ':client_updated_at' => estela_parse_iso_to_mysql($item['client_updated_at'] ?? null) ?? gmdate('Y-m-d H:i:s'),
                    ]);
                    $counts['maintenance_reminders']++;
                }
            }

            // 6. Upsert subscription / prueba gratis de 7 días (sin degradar Pro/Plus verificados)
            $currentStep = 'subscription';
            if (isset($body['subscription']) && is_array($body['subscription'])) {
                $sub = $body['subscription'];
                $validPlans = ['free', 'trial', 'pro', 'plus'];
                $validStatuses = ['active', 'expired', 'canceled', 'pending', 'revoked'];
                $plan = in_array($sub['plan'] ?? '', $validPlans, true) ? (string) $sub['plan'] : 'free';
                $status = in_array($sub['status'] ?? '', $validStatuses, true) ? (string) $sub['status'] : 'active';
                $trialStarted = estela_parse_iso_to_mysql($sub['trial_started_at'] ?? null);
                $trialExpires = estela_parse_iso_to_mysql($sub['trial_expires_at'] ?? ($sub['expires_at'] ?? null));
                $trialTripsUsed = max(0, (int) ($sub['trial_trips_used'] ?? 0));
                $trialTripsLimit = max(1, (int) ($sub['trial_trips_limit'] ?? 7));

                // Sincronizar trial offline si se inició/activó una prueba gratis de 7 días
                if ($plan === 'trial' || $trialStarted !== null) {
                    $existingSubStmt = $pdo->prepare(
                        "SELECT id FROM subscriptions
                         WHERE user_id = :user_id AND provider = 'offline_trial'
                         ORDER BY id DESC LIMIT 1"
                    );
                    $existingSubStmt->execute([':user_id' => $userId]);
                    $existingSubId = $existingSubStmt->fetchColumn();

                    $effectivePlan = $plan === 'trial' ? 'trial' : 'free';
                    $effectiveStatus = ($effectivePlan === 'trial' && $status === 'active') ? 'active' : 'expired';
                    if ($trialExpires !== null && strtotime($trialExpires . ' UTC') <= time()) {
                        $effectiveStatus = 'expired';
                    }

                    if ($existingSubId !== false) {
                        $updSub = $pdo->prepare(
                            'UPDATE subscriptions
                             SET device_id = COALESCE(:device_id, device_id),
                                 plan = :plan,
                                 status = :status,
                                 trial_started_at = COALESCE(trial_started_at, :trial_started_at),
                                 trial_expires_at = COALESCE(trial_expires_at, :trial_expires_at),
                                 trial_trips_used = GREATEST(trial_trips_used, :trial_trips_used),
                                 trial_trips_limit = :trial_trips_limit,
                                 expires_at = COALESCE(expires_at, :expires_at),
                                 last_billing_sync_at = UTC_TIMESTAMP()
                             WHERE id = :id'
                        );
                        $updSub->execute([
                            ':device_id' => $deviceId,
                            ':plan' => $effectivePlan,
                            ':status' => $effectiveStatus,
                            ':trial_started_at' => $trialStarted,
                            ':trial_expires_at' => $trialExpires,
                            ':trial_trips_used' => $trialTripsUsed,
                            ':trial_trips_limit' => $trialTripsLimit,
                            ':expires_at' => $trialExpires,
                            ':id' => (int) $existingSubId,
                        ]);
                    } else {
                        $insSub = $pdo->prepare(
                            "INSERT INTO subscriptions (
                                user_id, device_id, plan, status, provider,
                                trial_started_at, trial_expires_at, trial_trips_used, trial_trips_limit,
                                starts_at, expires_at, last_billing_sync_at
                             ) VALUES (
                                :user_id, :device_id, :plan, :status, 'offline_trial',
                                :trial_started_at, :trial_expires_at, :trial_trips_used, :trial_trips_limit,
                                COALESCE(:starts_at, UTC_TIMESTAMP()), :expires_at, UTC_TIMESTAMP()
                             )"
                        );
                        $insSub->execute([
                            ':user_id' => $userId,
                            ':device_id' => $deviceId,
                            ':plan' => $effectivePlan,
                            ':status' => $effectiveStatus,
                            ':trial_started_at' => $trialStarted ?? gmdate('Y-m-d H:i:s'),
                            ':trial_expires_at' => $trialExpires,
                            ':trial_trips_used' => $trialTripsUsed,
                            ':trial_trips_limit' => $trialTripsLimit,
                            ':starts_at' => $trialStarted,
                            ':expires_at' => $trialExpires,
                        ]);
                    }
                    $counts['subscription'] = 1;
                }
            }

            $pdo->commit();
        } catch (PDOException $e) {
            if ($pdo->inTransaction()) {
                $pdo->rollBack();
            }
            error_log('[SyncController::push] PDOException en ' . $currentStep . ': ' . $e->getMessage());
            estela_error_response(
                'DATABASE_ERROR',
                'Error interno al guardar ' . $currentStep . ' en la base de datos.',
                500
            );
        } catch (Throwable $e) {
            if ($pdo->inTransaction()) {
                $pdo->rollBack();
            }
            throw $e;
        }

        estela_json_response([
            'ok' => true,
            'server_time_utc' => estela_utc_now_iso(),
            'counts' => $counts,
            'warnings' => $warnings,
        ]);
    }

    public static function pull(): never
    {
        $claims = estela_require_auth_claims();
        $userId = (int) $claims['uid'];

        $sinceIso = isset($_GET['since']) ? trim((string) $_GET['since']) : null;
        $sinceMysql = estela_parse_iso_to_mysql($sinceIso);

        $pdo = estela_db();
        $whereSince = $sinceMysql !== null ? ' AND t.updated_at >= :since' : '';
        $params = [':user_id' => $userId];
        if ($sinceMysql !== null) {
            $params[':since'] = $sinceMysql;
        }

        try {
            // 1. Motorcycles
        $stmtMotos = $pdo->prepare(
            "SELECT local_uuid, custom_name, brand, brand_preset, model_name, color, model_year,
                    plate_number, odometer_km, tank_capacity_liters, has_first_service, first_service_km,
                    recurring_service_interval_km, chain_interval_km, paired_tripper_mac,
                    paired_tripper_name, is_primary, deleted_at, client_updated_at, updated_at
             FROM motorcycles t
             WHERE t.user_id = :user_id{$whereSince}
             ORDER BY t.updated_at ASC"
        );
        $stmtMotos->execute($params);
        $motorcycles = array_map(static fn(array $r): array => [
            'local_uuid' => self::stripUserScope($userId, (string) $r['local_uuid']),
            'custom_name' => $r['custom_name'],
            'brand' => $r['brand'],
            'brand_preset' => $r['brand_preset'],
            'model_name' => $r['model_name'],
            'color' => $r['color'] !== null ? (string) $r['color'] : null,
            'model_year' => $r['model_year'] !== null ? (int) $r['model_year'] : null,
            'plate_number' => $r['plate_number'],
            'plate' => $r['plate_number'],
            'odometer_km' => $r['odometer_km'] !== null ? (float) $r['odometer_km'] : null,
            'tank_capacity_liters' => (float) $r['tank_capacity_liters'],
            'has_first_service' => (bool) $r['has_first_service'],
            'first_service_km' => (float) $r['first_service_km'],
            'recurring_service_interval_km' => (float) $r['recurring_service_interval_km'],
            'chain_interval_km' => (float) $r['chain_interval_km'],
            'paired_tripper_mac' => $r['paired_tripper_mac'],
            'paired_tripper_name' => $r['paired_tripper_name'],
            'is_primary' => (bool) $r['is_primary'],
            'deleted_at' => estela_mysql_to_iso($r['deleted_at']),
            'client_updated_at' => estela_mysql_to_iso($r['client_updated_at']),
            'updated_at' => estela_mysql_to_iso($r['updated_at']),
        ], $stmtMotos->fetchAll());

        // 2. Odometer anchors
        $stmtAnchors = $pdo->prepare(
            "SELECT t.local_uuid, m.local_uuid AS motorcycle_local_uuid, t.odometer_km, t.source,
                    t.previous_estimated_km, t.delta_km, t.recorded_at, t.deleted_at,
                    t.client_updated_at, t.updated_at
             FROM odometer_anchors t
             INNER JOIN motorcycles m ON m.id = t.motorcycle_id
             WHERE t.user_id = :user_id{$whereSince}
             ORDER BY t.recorded_at DESC"
        );
        $stmtAnchors->execute($params);
        $anchors = array_map(static fn(array $r): array => [
            'local_uuid' => self::stripUserScope($userId, (string) $r['local_uuid']),
            'motorcycle_local_uuid' => self::stripUserScope($userId, (string) $r['motorcycle_local_uuid']),
            'odometer_km' => (float) $r['odometer_km'],
            'source' => $r['source'],
            'previous_estimated_km' => $r['previous_estimated_km'] !== null ? (float) $r['previous_estimated_km'] : null,
            'delta_km' => $r['delta_km'] !== null ? (float) $r['delta_km'] : null,
            'recorded_at' => estela_mysql_to_iso($r['recorded_at']),
            'deleted_at' => estela_mysql_to_iso($r['deleted_at']),
            'client_updated_at' => estela_mysql_to_iso($r['client_updated_at']),
            'updated_at' => estela_mysql_to_iso($r['updated_at']),
        ], $stmtAnchors->fetchAll());

        // 3. Fuel logs
        $stmtFuel = $pdo->prepare(
            "SELECT t.local_uuid, m.local_uuid AS motorcycle_local_uuid, t.logged_at, t.odometer_km,
                    t.volume_amount, t.volume_unit, t.total_cost, t.currency, t.is_full_tank,
                    t.station_name, t.notes, t.deleted_at, t.client_updated_at, t.updated_at
             FROM fuel_logs t
             INNER JOIN motorcycles m ON m.id = t.motorcycle_id
             WHERE t.user_id = :user_id{$whereSince}
             ORDER BY t.logged_at DESC"
        );
        $stmtFuel->execute($params);
        $fuelLogs = array_map(static fn(array $r): array => [
            'local_uuid' => self::stripUserScope($userId, (string) $r['local_uuid']),
            'motorcycle_local_uuid' => self::stripUserScope($userId, (string) $r['motorcycle_local_uuid']),
            'logged_at' => estela_mysql_to_iso($r['logged_at']),
            'odometer_km' => (float) $r['odometer_km'],
            'volume_amount' => (float) $r['volume_amount'],
            'volume_unit' => $r['volume_unit'],
            'total_cost' => (float) $r['total_cost'],
            'currency' => $r['currency'],
            'is_full_tank' => (bool) $r['is_full_tank'],
            'station_name' => $r['station_name'],
            'notes' => $r['notes'],
            'deleted_at' => estela_mysql_to_iso($r['deleted_at']),
            'client_updated_at' => estela_mysql_to_iso($r['client_updated_at']),
            'updated_at' => estela_mysql_to_iso($r['updated_at']),
        ], $stmtFuel->fetchAll());

        // 4. Trip sessions
        $hasExtendedTripCols =
            self::tableHasColumn($pdo, 'trip_sessions', 'navigation_app') &&
            self::tableHasColumn($pdo, 'trip_sessions', 'route_stops') &&
            self::tableHasColumn($pdo, 'trip_sessions', 'incomplete_gps');
        $extraTripSelect = $hasExtendedTripCols
            ? ', t.navigation_app, t.route_stops, t.incomplete_gps'
            : '';

        $stmtTrips = $pdo->prepare(
            "SELECT t.local_uuid, m.local_uuid AS motorcycle_local_uuid, m.custom_name AS motorcycle_custom_name,
                    m.model_name AS motorcycle_model_name, t.started_at, t.ended_at,
                    t.distance_km, t.duration_seconds, t.mode, t.had_external_navigation,
                    t.point_count, t.estimated_avg_speed_kmh, t.odometer_start_km, t.odometer_end_km,
                    t.title, t.notes, t.deleted_at, t.client_updated_at, t.updated_at{$extraTripSelect}
             FROM trip_sessions t
             INNER JOIN motorcycles m ON m.id = t.motorcycle_id
             WHERE t.user_id = :user_id{$whereSince}
             ORDER BY t.started_at DESC"
        );
        $stmtTrips->execute($params);
        $trips = array_map(static function (array $r) use ($userId, $hasExtendedTripCols): array {
            $stops = [];
            if ($hasExtendedTripCols && !empty($r['route_stops'])) {
                $decodedStops = json_decode((string) $r['route_stops'], true);
                if (is_array($decodedStops)) {
                    foreach ($decodedStops as $st) {
                        $clean = trim((string) $st);
                        if ($clean !== '') {
                            $stops[] = $clean;
                        }
                    }
                }
            }
            return [
                'local_uuid' => self::stripUserScope($userId, (string) $r['local_uuid']),
                'motorcycle_local_uuid' => self::stripUserScope($userId, (string) $r['motorcycle_local_uuid']),
                'motorcycle_name' => trim((string) ($r['motorcycle_custom_name'] ?? '')) !== ''
                    ? trim((string) $r['motorcycle_custom_name']) . ' · ' . trim((string) ($r['motorcycle_model_name'] ?? ''))
                    : trim((string) ($r['motorcycle_model_name'] ?? '')),
                'started_at' => estela_mysql_to_iso($r['started_at']),
                'ended_at' => estela_mysql_to_iso($r['ended_at']),
                'distance_km' => (float) $r['distance_km'],
                'duration_seconds' => (int) $r['duration_seconds'],
                'mode' => $r['mode'],
                'navigation_app' => $hasExtendedTripCols
                    ? (string) ($r['navigation_app'] ?? 'none')
                    : 'none',
                'had_external_navigation' => (bool) $r['had_external_navigation'],
                'point_count' => (int) $r['point_count'],
                'incomplete_gps' => $hasExtendedTripCols ? (bool) ($r['incomplete_gps'] ?? false) : false,
                'estimated_avg_speed_kmh' => (float) $r['estimated_avg_speed_kmh'],
                'odometer_start_km' => $r['odometer_start_km'] !== null ? (float) $r['odometer_start_km'] : null,
                'odometer_end_km' => $r['odometer_end_km'] !== null ? (float) $r['odometer_end_km'] : null,
                'title' => $r['title'] !== null ? (string) $r['title'] : null,
                'notes' => $r['notes'] !== null ? (string) $r['notes'] : null,
                'route_stops' => $stops,
                'deleted_at' => estela_mysql_to_iso($r['deleted_at']),
                'client_updated_at' => estela_mysql_to_iso($r['client_updated_at']),
                'updated_at' => estela_mysql_to_iso($r['updated_at']),
            ];
        }, $stmtTrips->fetchAll());

        // 5. Maintenance reminders
        $stmtMaint = $pdo->prepare(
            "SELECT t.local_uuid, m.local_uuid AS motorcycle_local_uuid, t.title, t.category,
                    t.trigger_type, t.last_service_km, t.interval_km, t.next_due_km,
                    t.next_override_due_km, t.recurring_interval_km, t.purchase_date,
                    t.next_due_date, t.plate_number, t.notes,
                    t.is_active, t.deleted_at, t.client_updated_at, t.updated_at
             FROM maintenance_reminders t
             INNER JOIN motorcycles m ON m.id = t.motorcycle_id
             WHERE t.user_id = :user_id{$whereSince}
             ORDER BY t.updated_at DESC"
        );
        $stmtMaint->execute($params);
        $reminders = array_map(static fn(array $r): array => [
            'local_uuid' => self::stripUserScope($userId, (string) $r['local_uuid']),
            'motorcycle_local_uuid' => self::stripUserScope($userId, (string) $r['motorcycle_local_uuid']),
            'title' => $r['title'],
            'category' => $r['category'],
            'type' => $r['category'],
            'trigger_type' => $r['trigger_type'],
            'last_service_km' => $r['last_service_km'] !== null ? (float) $r['last_service_km'] : null,
            'interval_km' => $r['interval_km'] !== null ? (float) $r['interval_km'] : null,
            'next_due_km' => $r['next_due_km'] !== null ? (float) $r['next_due_km'] : null,
            'target_odometer_km' => $r['next_due_km'] !== null ? (float) $r['next_due_km'] : null,
            'next_override_due_km' => $r['next_override_due_km'] !== null ? (float) $r['next_override_due_km'] : null,
            'recurring_interval_km' => $r['recurring_interval_km'] !== null ? (float) $r['recurring_interval_km'] : null,
            'purchase_date' => estela_mysql_to_iso($r['purchase_date']),
            'next_due_date' => estela_mysql_to_iso($r['next_due_date']),
            'due_date' => estela_mysql_to_iso($r['next_due_date']),
            'plate_number' => $r['plate_number'],
            'plate' => $r['plate_number'],
            'notes' => $r['notes'],
            'is_active' => (bool) $r['is_active'],
            'deleted_at' => estela_mysql_to_iso($r['deleted_at']),
            'client_updated_at' => estela_mysql_to_iso($r['client_updated_at']),
            'updated_at' => estela_mysql_to_iso($r['updated_at']),
        ], $stmtMaint->fetchAll());

        // 6. Suscripción / Trial vigente del usuario
        $subscription = estela_resolve_effective_subscription($pdo, $userId, null);
        } catch (PDOException) {
            estela_error_response(
                'DATABASE_ERROR',
                'Error interno al consultar la base de datos.',
                500
            );
        }

        estela_json_response([
            'ok' => true,
            'server_time_utc' => estela_utc_now_iso(),
            'since' => $sinceMysql !== null ? estela_mysql_to_iso($sinceMysql) : null,
            'subscription' => $subscription,
            'data' => [
                'motorcycles' => $motorcycles,
                'odometer_anchors' => $anchors,
                'fuel_logs' => $fuelLogs,
                'trip_sessions' => $trips,
                'maintenance_reminders' => $reminders,
            ],
        ]);
    }

    /**
     * @return array<string, int>
     */
    private static function loadUserMotorcycleMap(PDO $pdo, int $userId): array
    {
        $stmt = $pdo->prepare('SELECT id, local_uuid FROM motorcycles WHERE user_id = :user_id');
        $stmt->execute([':user_id' => $userId]);
        $map = [];
        foreach ($stmt->fetchAll() as $row) {
            $stored = (string) $row['local_uuid'];
            $id = (int) $row['id'];
            $map[$stored] = $id;
            $stripped = self::stripUserScope($userId, $stored);
            $map[$stripped] = $id;
        }
        return $map;
    }

    /**
     * Evita colisiones globales de `UNIQUE KEY (local_uuid)` entre distintos usuarios
     * (ej. cuando múltiples cuentas sincronizan `moto_primary` o IDs iguales):
     * si el `local_uuid` pertenece a otro `user_id`, lo guarda con prefijo `u{uid}::`.
     */
    private static function resolveScopedLocalUuid(PDO $pdo, string $table, int $userId, string $rawLocalUuid): string
    {
        $clean = substr(trim($rawLocalUuid), 0, 64);
        $allowedTables = [
            'motorcycles',
            'odometer_anchors',
            'fuel_logs',
            'trip_sessions',
            'maintenance_reminders',
        ];
        if (!in_array($table, $allowedTables, true) || $clean === '') {
            return $clean;
        }

        $stmt = $pdo->prepare("SELECT user_id FROM {$table} WHERE local_uuid = :local_uuid LIMIT 1");
        $stmt->execute([':local_uuid' => $clean]);
        $existingOwner = $stmt->fetchColumn();
        if ($existingOwner !== false && $existingOwner !== null && (int) $existingOwner !== $userId) {
            $prefix = 'u' . $userId . '::';
            return substr($prefix . $clean, 0, 64);
        }

        return $clean;
    }

    private static function stripUserScope(int $userId, string $storedLocalUuid): string
    {
        $prefix = 'u' . $userId . '::';
        if (str_starts_with($storedLocalUuid, $prefix)) {
            return substr($storedLocalUuid, strlen($prefix));
        }
        return $storedLocalUuid;
    }

    /**
     * @param array<string, int> $motoMap
     */
    private static function resolveMotoId(array $motoMap, mixed $motoLocalUuid): ?int
    {
        if (!is_string($motoLocalUuid) || trim($motoLocalUuid) === '') {
            return null;
        }
        return $motoMap[trim($motoLocalUuid)] ?? null;
    }

    /** @var array<string, bool> */
    private static array $columnExistsCache = [];

    private static function tableHasColumn(PDO $pdo, string $table, string $column): bool
    {
        $key = $table . '.' . $column;
        if (array_key_exists($key, self::$columnExistsCache)) {
            return self::$columnExistsCache[$key];
        }
        try {
            $stmt = $pdo->prepare(
                'SELECT COUNT(*) FROM INFORMATION_SCHEMA.COLUMNS
                 WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = :tbl AND COLUMN_NAME = :col'
            );
            $stmt->execute([':tbl' => $table, ':col' => $column]);
            $exists = ((int) $stmt->fetchColumn()) > 0;
            self::$columnExistsCache[$key] = $exists;
            return $exists;
        } catch (PDOException) {
            return false;
        }
    }
}
