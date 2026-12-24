<?php
declare(strict_types=1);

final class RankingController
{
    private const VALID_SCOPES = ['global', 'department', 'municipality'];
    private const VALID_METRICS = ['total_km', 'longest_trip_km', 'month_km'];

    /**
     * GET /api/ranking
     *
     * Parámetros opcionales:
     * - `scope`: `global` (default) | `department` | `municipality`
     * - `department_code`: código DIVIPOLA de 2 dígitos (ej. `05`)
     * - `municipality_code`: código DIVIPOLA de 5 dígitos (ej. `05001`)
     * - `metric`: `total_km` (default) | `longest_trip_km` | `month_km`
     * - `period_month`: formato `YYYY-MM` (ej. `2026-12`; default mes actual UTC cuando `metric=month_km`)
     * - `limit`: `1..100` (default `20`)
     */
    public static function leaderboard(): never
    {
        $scope = strtolower(trim((string) ($_GET['scope'] ?? 'global')));
        $metric = strtolower(trim((string) ($_GET['metric'] ?? 'total_km')));
        $departmentCode = isset($_GET['department_code'])
            ? trim((string) $_GET['department_code'])
            : '';
        $municipalityCode = isset($_GET['municipality_code'])
            ? trim((string) $_GET['municipality_code'])
            : '';
        $periodMonth = isset($_GET['period_month'])
            ? trim((string) $_GET['period_month'])
            : '';
        $limit = isset($_GET['limit']) ? (int) $_GET['limit'] : 20;
        $limit = max(1, min(100, $limit));

        if (!in_array($scope, self::VALID_SCOPES, true)) {
            estela_error_response(
                'VALIDATION_ERROR',
                'El parámetro scope debe ser global, department o municipality.',
                400
            );
        }

        if (!in_array($metric, self::VALID_METRICS, true)) {
            estela_error_response(
                'VALIDATION_ERROR',
                'El parámetro metric debe ser total_km, longest_trip_km o month_km.',
                400
            );
        }

        if ($departmentCode !== '' && preg_match('/^[0-9]{2}$/', $departmentCode) !== 1) {
            estela_error_response(
                'VALIDATION_ERROR',
                'El parámetro department_code debe tener exactamente 2 dígitos DIVIPOLA (ej. 05).',
                400
            );
        }

        if ($municipalityCode !== '' && preg_match('/^[0-9]{5}$/', $municipalityCode) !== 1) {
            estela_error_response(
                'VALIDATION_ERROR',
                'El parámetro municipality_code debe tener exactamente 5 dígitos DIVIPOLA (ej. 05001).',
                400
            );
        }

        if ($scope === 'department' && $departmentCode === '') {
            estela_error_response(
                'VALIDATION_ERROR',
                'El parámetro department_code es obligatorio cuando scope=department.',
                400
            );
        }

        if ($scope === 'municipality' && $municipalityCode === '') {
            estela_error_response(
                'VALIDATION_ERROR',
                'El parámetro municipality_code es obligatorio cuando scope=municipality.',
                400
            );
        }

        if ($periodMonth !== '' && !self::isValidPeriodMonth($periodMonth)) {
            estela_error_response(
                'VALIDATION_ERROR',
                'El parámetro period_month debe tener formato YYYY-MM (ej. 2026-12).',
                400
            );
        }

        $effectivePeriodMonth = $periodMonth;
        if ($metric === 'month_km' && $effectivePeriodMonth === '') {
            $effectivePeriodMonth = gmdate('Y-m');
        }

        $where = [];
        $params = [];

        if ($scope === 'department' || ($scope === 'global' && $departmentCode !== '')) {
            $where[] = 'r.department_code = :department_code';
            $params[':department_code'] = $departmentCode;
        }

        if ($scope === 'municipality' || ($scope === 'global' && $municipalityCode !== '')) {
            $where[] = 'r.municipality_code = :municipality_code';
            $params[':municipality_code'] = $municipalityCode;
        }

        if ($effectivePeriodMonth !== '') {
            $where[] = 'r.period_month = :period_month';
            $params[':period_month'] = $effectivePeriodMonth;
        }

        $whereSql = $where !== [] ? 'WHERE ' . implode(' AND ', $where) : '';

        $orderBySql = match ($metric) {
            'longest_trip_km' => 'r.longest_trip_km DESC, r.total_km DESC, r.total_trips DESC, r.updated_at ASC',
            'month_km' => 'r.month_km DESC, r.month_trips DESC, r.total_km DESC, r.updated_at ASC',
            default => 'r.total_km DESC, r.total_trips DESC, r.longest_trip_km DESC, r.updated_at ASC',
        };

        $sql = "SELECT r.display_name,
                       r.brand,
                       r.model_name,
                       r.department_code,
                       r.municipality_code,
                       d.name AS department_name,
                       m.name AS municipality_name,
                       r.total_km,
                       r.longest_trip_km,
                       r.month_km,
                       r.total_trips,
                       r.month_trips,
                       r.period_month,
                       r.level_number,
                       r.updated_at
                FROM rider_ranking_profiles r
                LEFT JOIN departments d ON d.code = r.department_code
                LEFT JOIN municipalities m ON m.code = r.municipality_code
                {$whereSql}
                ORDER BY {$orderBySql}
                LIMIT {$limit}";

        $pdo = estela_db();
        $stmt = $pdo->prepare($sql);
        $stmt->execute($params);
        $rows = $stmt->fetchAll();

        $entries = [];
        $rank = 1;
        foreach ($rows as $row) {
            $entries[] = [
                'rank' => $rank,
                'display_name' => (string) $row['display_name'],
                'brand' => $row['brand'] !== null ? (string) $row['brand'] : null,
                'model_name' => $row['model_name'] !== null ? (string) $row['model_name'] : null,
                'municipality_code' => $row['municipality_code'] !== null ? (string) $row['municipality_code'] : null,
                'department_code' => $row['department_code'] !== null ? (string) $row['department_code'] : null,
                'municipality_name' => $row['municipality_name'] !== null ? (string) $row['municipality_name'] : null,
                'department_name' => $row['department_name'] !== null ? (string) $row['department_name'] : null,
                'total_km' => round((float) $row['total_km'], 2),
                'longest_trip_km' => round((float) $row['longest_trip_km'], 2),
                'month_km' => round((float) $row['month_km'], 2),
                'total_trips' => (int) $row['total_trips'],
                'month_trips' => (int) $row['month_trips'],
                'period_month' => (string) $row['period_month'],
                'level_number' => (int) $row['level_number'],
                'updated_at' => estela_mysql_to_iso($row['updated_at'] ?? null),
            ];
            $rank++;
        }

        estela_json_response([
            'ok' => true,
            'server_time_utc' => estela_utc_now_iso(),
            'query' => [
                'scope' => $scope,
                'metric' => $metric,
                'department_code' => $departmentCode !== '' ? $departmentCode : null,
                'municipality_code' => $municipalityCode !== '' ? $municipalityCode : null,
                'period_month' => $effectivePeriodMonth !== '' ? $effectivePeriodMonth : null,
                'limit' => $limit,
            ],
            'count' => count($entries),
            'ranking' => $entries,
        ]);
    }

    /**
     * POST /api/ranking/sync
     *
     * Sincroniza (upsert idempotente por `device_id`) el resumen agregado del piloto
     * para participar en el ranking comunitario, con asociación opcional a `user_id`
     * cuando el cliente envíe un Bearer token de Google Sign-In.
     */
    public static function sync(): never
    {
        $body = estela_read_json_body();

        $deviceId = trim((string) ($body['device_id'] ?? $body['device_uuid'] ?? ''));
        if ($deviceId === '' || strlen($deviceId) < 6 || strlen($deviceId) > 64) {
            estela_error_response(
                'VALIDATION_ERROR',
                'device_id es obligatorio y debe tener entre 6 y 64 caracteres.',
                400
            );
        }

        $rawDisplayName = trim((string) ($body['display_name'] ?? ''));
        $displayName = trim(preg_replace('/\s+/u', ' ', $rawDisplayName) ?? '');
        if ($displayName === '' || mb_strlen($displayName, 'UTF-8') < 2 || mb_strlen($displayName, 'UTF-8') > 80) {
            estela_error_response(
                'VALIDATION_ERROR',
                'display_name es obligatorio y debe tener entre 2 y 80 caracteres.',
                400
            );
        }

        $departmentCode = self::trimNullable($body['department_code'] ?? null);
        $municipalityCode = self::trimNullable($body['municipality_code'] ?? null);

        if ($departmentCode !== null && preg_match('/^[0-9]{2}$/', $departmentCode) !== 1) {
            estela_error_response(
                'VALIDATION_ERROR',
                'department_code debe tener exactamente 2 dígitos DIVIPOLA (ej. 05).',
                400
            );
        }

        if ($municipalityCode !== null && preg_match('/^[0-9]{5}$/', $municipalityCode) !== 1) {
            estela_error_response(
                'VALIDATION_ERROR',
                'municipality_code debe tener exactamente 5 dígitos DIVIPOLA (ej. 05001).',
                400
            );
        }

        if ($municipalityCode !== null) {
            $derivedDept = substr($municipalityCode, 0, 2);
            if ($departmentCode === null) {
                $departmentCode = $derivedDept;
            } elseif ($departmentCode !== $derivedDept) {
                estela_error_response(
                    'VALIDATION_ERROR',
                    'municipality_code no corresponde al department_code indicado.',
                    400
                );
            }
        }

        $brand = self::trimNullable($body['brand'] ?? null, 80);
        $modelName = self::trimNullable($body['model_name'] ?? null, 80);

        $totalKm = self::parseNonNegativeFloat($body['total_km'] ?? null, 'total_km', 2000000.0);
        $longestTripKm = self::parseNonNegativeFloat($body['longest_trip_km'] ?? 0, 'longest_trip_km', 50000.0);
        $monthKm = self::parseNonNegativeFloat($body['month_km'] ?? 0, 'month_km', 100000.0);

        $totalTrips = self::parseNonNegativeInt($body['total_trips'] ?? 0, 'total_trips', 100000);
        $monthTrips = self::parseNonNegativeInt($body['month_trips'] ?? 0, 'month_trips', 10000);

        if ($longestTripKm > $totalKm + 0.01) {
            estela_error_response(
                'VALIDATION_ERROR',
                'longest_trip_km no puede superar total_km.',
                400
            );
        }
        if ($longestTripKm > $totalKm) {
            $longestTripKm = $totalKm;
        }

        if ($monthKm > $totalKm + 0.01) {
            estela_error_response(
                'VALIDATION_ERROR',
                'month_km no puede superar total_km.',
                400
            );
        }
        if ($monthKm > $totalKm) {
            $monthKm = $totalKm;
        }

        if ($monthTrips > $totalTrips) {
            estela_error_response(
                'VALIDATION_ERROR',
                'month_trips no puede superar total_trips.',
                400
            );
        }

        $periodMonth = trim((string) ($body['period_month'] ?? gmdate('Y-m')));
        if (!self::isValidPeriodMonth($periodMonth)) {
            estela_error_response(
                'VALIDATION_ERROR',
                'period_month debe tener formato YYYY-MM (ej. 2026-12).',
                400
            );
        }

        $levelNumber = self::parseNonNegativeInt($body['level_number'] ?? 1, 'level_number', 20);
        if ($levelNumber < 1) {
            $levelNumber = 1;
        }

        // Asociación opcional con cuenta autenticada (Google Sign-In / Bearer JWT)
        $claims = estela_optional_auth_claims();
        $userId = ($claims !== null && !empty($claims['uid'])) ? (int) $claims['uid'] : null;

        $pdo = estela_db();

        $upsert = $pdo->prepare(
            'INSERT INTO rider_ranking_profiles (
                device_id,
                user_id,
                display_name,
                department_code,
                municipality_code,
                brand,
                model_name,
                total_km,
                longest_trip_km,
                total_trips,
                month_km,
                month_trips,
                period_month,
                level_number
             ) VALUES (
                :device_id,
                :user_id,
                :display_name,
                :department_code,
                :municipality_code,
                :brand,
                :model_name,
                :total_km,
                :longest_trip_km,
                :total_trips,
                :month_km,
                :month_trips,
                :period_month,
                :level_number
             )
             ON DUPLICATE KEY UPDATE
                user_id = COALESCE(VALUES(user_id), user_id),
                display_name = VALUES(display_name),
                department_code = VALUES(department_code),
                municipality_code = VALUES(municipality_code),
                brand = VALUES(brand),
                model_name = VALUES(model_name),
                total_km = VALUES(total_km),
                longest_trip_km = VALUES(longest_trip_km),
                total_trips = VALUES(total_trips),
                month_km = VALUES(month_km),
                month_trips = VALUES(month_trips),
                period_month = VALUES(period_month),
                level_number = VALUES(level_number),
                updated_at = CURRENT_TIMESTAMP'
        );

        $upsert->execute([
            ':device_id' => $deviceId,
            ':user_id' => $userId,
            ':display_name' => $displayName,
            ':department_code' => $departmentCode,
            ':municipality_code' => $municipalityCode,
            ':brand' => $brand,
            ':model_name' => $modelName,
            ':total_km' => number_format($totalKm, 2, '.', ''),
            ':longest_trip_km' => number_format($longestTripKm, 2, '.', ''),
            ':total_trips' => $totalTrips,
            ':month_km' => number_format($monthKm, 2, '.', ''),
            ':month_trips' => $monthTrips,
            ':period_month' => $periodMonth,
            ':level_number' => $levelNumber,
        ]);

        // Calcular posición global actual por total_km para respuesta inmediata
        $rankStmt = $pdo->prepare(
            'SELECT COUNT(*) + 1 AS current_rank
             FROM rider_ranking_profiles
             WHERE total_km > :total_km
                OR (total_km = :total_km_eq AND total_trips > :total_trips)'
        );
        $rankStmt->execute([
            ':total_km' => number_format($totalKm, 2, '.', ''),
            ':total_km_eq' => number_format($totalKm, 2, '.', ''),
            ':total_trips' => $totalTrips,
        ]);
        $globalRank = (int) ($rankStmt->fetchColumn() ?: 1);

        estela_json_response([
            'ok' => true,
            'server_time_utc' => estela_utc_now_iso(),
            'global_rank_total_km' => $globalRank,
            'profile' => [
                'display_name' => $displayName,
                'department_code' => $departmentCode,
                'municipality_code' => $municipalityCode,
                'brand' => $brand,
                'model_name' => $modelName,
                'total_km' => round($totalKm, 2),
                'longest_trip_km' => round($longestTripKm, 2),
                'total_trips' => $totalTrips,
                'month_km' => round($monthKm, 2),
                'month_trips' => $monthTrips,
                'period_month' => $periodMonth,
                'level_number' => $levelNumber,
            ],
        ]);
    }

    private static function isValidPeriodMonth(string $value): bool
    {
        return preg_match('/^[0-9]{4}-(0[1-9]|1[0-2])$/', $value) === 1;
    }

    private static function trimNullable(mixed $raw, int $maxLength = 120): ?string
    {
        if ($raw === null) {
            return null;
        }
        $clean = trim((string) $raw);
        if ($clean === '') {
            return null;
        }
        return mb_substr($clean, 0, $maxLength, 'UTF-8');
    }

    private static function parseNonNegativeFloat(mixed $raw, string $field, float $maxValue): float
    {
        if ($raw === null || $raw === '' || !is_numeric($raw)) {
            estela_error_response(
                'VALIDATION_ERROR',
                sprintf('El campo %s debe ser numérico.', $field),
                400
            );
        }
        $val = (float) $raw;
        if (!is_finite($val) || $val < 0.0 || $val > $maxValue) {
            estela_error_response(
                'VALIDATION_ERROR',
                sprintf('El campo %s está fuera de rango permitido (0..%s).', $field, (string) $maxValue),
                400
            );
        }
        return round($val, 2);
    }

    private static function parseNonNegativeInt(mixed $raw, string $field, int $maxValue): int
    {
        if ($raw === null || $raw === '' || !is_numeric($raw)) {
            estela_error_response(
                'VALIDATION_ERROR',
                sprintf('El campo %s debe ser un número entero.', $field),
                400
            );
        }
        $val = (int) $raw;
        if ($val < 0 || $val > $maxValue) {
            estela_error_response(
                'VALIDATION_ERROR',
                sprintf('El campo %s está fuera de rango permitido (0..%d).', $field, $maxValue),
                400
            );
        }
        return $val;
    }
}
