<?php
declare(strict_types=1);

function estela_json_response(array $payload, int $status = 200): never
{
    http_response_code($status);
    header('Content-Type: application/json; charset=utf-8');
    echo json_encode($payload, JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES);
    exit;
}

function estela_error_response(string $code, string $message, int $status = 400): never
{
    estela_json_response([
        'ok' => false,
        'error' => [
            'code' => $code,
            'message' => $message,
        ],
    ], $status);
}

function estela_read_json_body(): array
{
    $raw = file_get_contents('php://input');
    if ($raw === false || trim($raw) === '') {
        return [];
    }
    $decoded = json_decode($raw, true);
    if (!is_array($decoded)) {
        estela_error_response('INVALID_JSON', 'El cuerpo de la petición no es JSON válido.', 400);
    }
    return $decoded;
}

function estela_utc_now_iso(): string
{
    return gmdate('Y-m-d\TH:i:s\Z');
}

function estela_parse_iso_to_mysql(?string $iso): ?string
{
    if ($iso === null || trim($iso) === '') {
        return null;
    }
    try {
        $dt = new DateTimeImmutable($iso);
        return $dt->setTimezone(new DateTimeZone('UTC'))->format('Y-m-d H:i:s');
    } catch (Throwable) {
        return null;
    }
}

function estela_mysql_to_iso(?string $mysqlDt): ?string
{
    if ($mysqlDt === null || trim($mysqlDt) === '') {
        return null;
    }
    try {
        $dt = new DateTimeImmutable($mysqlDt, new DateTimeZone('UTC'));
        return $dt->format('Y-m-d\TH:i:s\Z');
    } catch (Throwable) {
        return null;
    }
}

/**
 * Carga todos los flags públicos de `app_config` convertidos a su tipo nativo.
 */
function estela_fetch_public_config(PDO $pdo): array
{
    $stmt = $pdo->query(
        'SELECT config_key, config_value, value_type FROM app_config WHERE is_public = 1'
    );
    $config = [];
    foreach ($stmt->fetchAll() as $row) {
        $key = (string) $row['config_key'];
        $raw = (string) $row['config_value'];
        $type = (string) $row['value_type'];

        $config[$key] = match ($type) {
            'bool' => in_array(strtolower(trim($raw)), ['1', 'true', 'yes'], true),
            'int' => (int) $raw,
            'float' => (float) $raw,
            'json' => json_decode($raw, true),
            default => $raw,
        };
    }
    return $config;
}

/**
 * Resuelve la suscripción vigente (priorizando Pro/Plus/Trial activos) para un user_id o device_id.
 */
function estela_resolve_effective_subscription(PDO $pdo, ?int $userId, ?int $deviceId): array
{
    $conditions = [];
    $params = [];

    if ($userId !== null) {
        $conditions[] = 'user_id = :user_id';
        $params[':user_id'] = $userId;
    }
    if ($deviceId !== null) {
        $conditions[] = 'device_id = :device_id';
        $params[':device_id'] = $deviceId;
    }

    if ($conditions === []) {
        return [
            'plan' => 'free',
            'status' => 'active',
            'provider' => 'offline_trial',
            'product_id' => null,
            'expires_at' => null,
            'feature_overrides' => new stdClass(),
        ];
    }

    $sql = sprintf(
        "SELECT plan, status, provider, product_id, expires_at,
                trial_started_at, trial_expires_at, trial_trips_used, trial_trips_limit,
                feature_overrides
         FROM subscriptions
         WHERE (%s)
           AND status = 'active'
           AND (expires_at IS NULL OR expires_at > UTC_TIMESTAMP())
         ORDER BY FIELD(plan, 'plus', 'pro', 'trial', 'free') ASC, updated_at DESC
         LIMIT 1",
        implode(' OR ', $conditions)
    );

    $stmt = $pdo->prepare($sql);
    $stmt->execute($params);
    $row = $stmt->fetch();

    if (!$row) {
        return [
            'plan' => 'free',
            'status' => 'active',
            'provider' => 'offline_trial',
            'product_id' => null,
            'expires_at' => null,
            'trial_started_at' => null,
            'trial_expires_at' => null,
            'trial_trips_used' => 0,
            'trial_trips_limit' => 7,
            'feature_overrides' => new stdClass(),
        ];
    }

    $plan = (string) $row['plan'];
    $expiresRaw = $plan === 'trial' ? ($row['trial_expires_at'] ?? $row['expires_at']) : $row['expires_at'];
    if ($expiresRaw !== null && strtotime($expiresRaw . ' UTC') <= time()) {
        $plan = 'free';
    }

    $overrides = null;
    if (!empty($row['feature_overrides'])) {
        $decoded = json_decode((string) $row['feature_overrides'], true);
        if (is_array($decoded) && $decoded !== []) {
            $overrides = $decoded;
        }
    }

    return [
        'plan' => $plan,
        'status' => (string) $row['status'],
        'provider' => (string) $row['provider'],
        'product_id' => $row['product_id'],
        'expires_at' => estela_mysql_to_iso($expiresRaw),
        'trial_started_at' => estela_mysql_to_iso($row['trial_started_at'] ?? null),
        'trial_expires_at' => estela_mysql_to_iso($row['trial_expires_at'] ?? null),
        'trial_trips_used' => isset($row['trial_trips_used']) ? (int) $row['trial_trips_used'] : 0,
        'trial_trips_limit' => isset($row['trial_trips_limit']) ? (int) $row['trial_trips_limit'] : 7,
        'feature_overrides' => $overrides ?? new stdClass(),
    ];
}

function estela_resolve_ads_enabled(array $subscription, array $appConfig): bool
{
    $plan = $subscription['plan'] ?? 'free';
    if (in_array($plan, ['trial', 'pro', 'plus'], true)) {
        return (bool) ($appConfig['ads_enabled_pro'] ?? false);
    }
    return (bool) ($appConfig['ads_enabled_free'] ?? true);
}
