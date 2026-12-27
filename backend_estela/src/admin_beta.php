<?php
declare(strict_types=1);

/**
 * REstelar — Mini Panel de Administración del Focus Group (Beta)
 *
 * Ubicación en Hostinger: subir en la raíz web del backend junto a `index.php`
 * (ej. `restelar.glbmultienvios.com/admin_beta.php`).
 *
 * Seguridad:
 * - Protegido por sesión PHP + contraseña configurable en `.env` (`ADMIN_BETA_PASSWORD`)
 *   o mediante la constante `ADMIN_BETA_DEFAULT_PASSWORD` al inicio de este archivo.
 * - Cabeceras `X-Robots-Tag: noindex, nofollow` y `<meta name="robots" content="noindex, nofollow">`.
 * - Escapado estricto con `htmlspecialchars` en toda salida HTML.
 */

// ============================================================================
// CONTRASEÑA DE ACCESO (CAMBIAR ANTES DE SUBIR O DEFINIR EN `.env` COMO ADMIN_BETA_PASSWORD)
// ============================================================================
const ADMIN_BETA_DEFAULT_PASSWORD = 'REstelar#FocusGroup2026!';
// ============================================================================

header('Content-Type: text/html; charset=utf-8');
header('X-Robots-Tag: noindex, nofollow, noarchive');
header('Cache-Control: no-store, no-cache, must-revalidate, max-age=0');
header('Pragma: no-cache');
header('X-Frame-Options: DENY');
header('X-Content-Type-Options: nosniff');

$isHttps = (!empty($_SERVER['HTTPS']) && $_SERVER['HTTPS'] !== 'off')
    || ((int) ($_SERVER['SERVER_PORT'] ?? 80) === 443)
    || (strtolower((string) ($_SERVER['HTTP_X_FORWARDED_PROTO'] ?? '')) === 'https');

session_name('RESTELAR_ADMIN_BETA_SESS');
session_set_cookie_params([
    'lifetime' => 0,
    'path' => '/',
    'secure' => $isHttps,
    'httponly' => true,
    'samesite' => 'Lax',
]);
session_start();

require_once __DIR__ . '/config/env.php';
require_once __DIR__ . '/config/database.php';

estela_load_env();

$expectedPassword = estela_env('ADMIN_BETA_PASSWORD', ADMIN_BETA_DEFAULT_PASSWORD);
if (empty($_SESSION['csrf_token'])) {
    $_SESSION['csrf_token'] = bin2hex(random_bytes(24));
}
$csrfToken = (string) $_SESSION['csrf_token'];

function h(mixed $value): string
{
    return htmlspecialchars((string) ($value ?? ''), ENT_QUOTES | ENT_SUBSTITUTE, 'UTF-8');
}

function format_number(float|int $value, int $decimals = 0): string
{
    return number_format((float) $value, $decimals, ',', '.');
}

function parse_utc_datetime(?string $mysqlDt): ?DateTimeImmutable
{
    if ($mysqlDt === null || trim($mysqlDt) === '') {
        return null;
    }
    try {
        return new DateTimeImmutable($mysqlDt, new DateTimeZone('UTC'));
    } catch (Throwable) {
        return null;
    }
}

/**
 * @return array{badge: string, detail: string, tone: string}
 */
function describe_activity(?DateTimeImmutable $utcDt, DateTimeImmutable $nowUtc, DateTimeZone $displayTz): array
{
    if ($utcDt === null) {
        return [
            'badge' => 'Sin actividad',
            'detail' => 'Nunca sincronizado',
            'tone' => 'muted',
        ];
    }

    $localDt = $utcDt->setTimezone($displayTz);
    $localNow = $nowUtc->setTimezone($displayTz);
    $diffSec = $nowUtc->getTimestamp() - $utcDt->getTimestamp();

    if ($diffSec < 0) {
        $diffSec = 0;
    }

    $detail = $localDt->format('d/m/Y · H:i');

    if ($diffSec < 300) {
        return ['badge' => 'Ahora', 'detail' => $detail, 'tone' => 'active'];
    }
    if ($diffSec < 3600) {
        $mins = (int) floor($diffSec / 60);
        return ['badge' => "Hace {$mins} min", 'detail' => $detail, 'tone' => 'active'];
    }
    if ($localDt->format('Y-m-d') === $localNow->format('Y-m-d')) {
        $hours = (int) floor($diffSec / 3600);
        return ['badge' => "Hoy (hace {$hours} h)", 'detail' => $detail, 'tone' => 'active'];
    }
    if ($diffSec < 86400) {
        $hours = (int) floor($diffSec / 3600);
        return ['badge' => "Hace {$hours} h", 'detail' => $detail, 'tone' => 'active'];
    }
    $days = (int) floor($diffSec / 86400);
    if ($days === 1) {
        return ['badge' => 'Hace 1 día', 'detail' => $detail, 'tone' => 'recent'];
    }
    if ($days <= 7) {
        return ['badge' => "Hace {$days} días", 'detail' => $detail, 'tone' => 'recent'];
    }
    return ['badge' => $localDt->format('d/m/Y'), 'detail' => $detail, 'tone' => 'stale'];
}

function user_initials(?string $name, string $email): string
{
    $src = trim((string) ($name ?: $email));
    if ($src === '') {
        return 'R';
    }
    $parts = preg_split('/\s+/', $src) ?: [];
    if (count($parts) >= 2) {
        return strtoupper(mb_substr($parts[0], 0, 1) . mb_substr($parts[1], 0, 1));
    }
    return strtoupper(mb_substr($src, 0, 2));
}

// ============================================================================
// MANEJO DE LOGIN / LOGOUT
// ============================================================================
$loginError = null;
$requestMethod = (string) ($_SERVER['REQUEST_METHOD'] ?? 'GET');

if ($requestMethod === 'POST') {
    $action = (string) ($_POST['action'] ?? '');
    $postedCsrf = (string) ($_POST['csrf_token'] ?? '');

    if (!hash_equals($csrfToken, $postedCsrf)) {
        $loginError = 'Sesión expirada. Recarga la página e intenta nuevamente.';
    } elseif ($action === 'logout') {
        $_SESSION['admin_beta_auth'] = false;
        unset($_SESSION['admin_beta_auth'], $_SESSION['admin_beta_login_at']);
        session_regenerate_id(true);
        header('Location: ' . strtok((string) ($_SERVER['REQUEST_URI'] ?? 'admin_beta.php'), '?'));
        exit;
    } elseif ($action === 'login') {
        $inputPass = (string) ($_POST['password'] ?? '');
        if ($inputPass !== '' && hash_equals($expectedPassword, $inputPass)) {
            session_regenerate_id(true);
            $_SESSION['admin_beta_auth'] = true;
            $_SESSION['admin_beta_login_at'] = time();
            $_SESSION['csrf_token'] = bin2hex(random_bytes(24));
            header('Location: ' . strtok((string) ($_SERVER['REQUEST_URI'] ?? 'admin_beta.php'), '?'));
            exit;
        }
        usleep(350000); // Pequeña pausa anti fuerza bruta
        $loginError = 'Contraseña incorrecta.';
    }
}

$isAuthenticated = !empty($_SESSION['admin_beta_auth']);

// ============================================================================
// PANTALLA DE ACCESO SI NO ESTÁ AUTENTICADO
// ============================================================================
if (!$isAuthenticated) :
?>
<!DOCTYPE html>
<html lang="es">
<head>
  <meta charset="UTF-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0">
  <meta name="robots" content="noindex, nofollow">
  <title>REstelar · Acceso Admin Beta</title>
  <style>
    :root {
      --bg: #0B0F19;
      --card: #111827;
      --border: #1F2937;
      --accent: #38BDF8;
      --text: #F3F4F6;
      --muted: #9CA3AF;
      --danger: #F87171;
    }
    * { box-sizing: border-box; }
    body {
      margin: 0;
      min-height: 100vh;
      display: flex;
      align-items: center;
      justify-content: center;
      padding: 20px;
      background: radial-gradient(circle at top, #132238 0%, var(--bg) 55%);
      color: var(--text);
      font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
    }
    .login-card {
      width: 100%;
      max-width: 400px;
      background: var(--card);
      border: 1px solid var(--border);
      border-radius: 16px;
      padding: 28px 24px;
      box-shadow: 0 20px 50px rgba(0, 0, 0, 0.55);
    }
    .badge {
      display: inline-block;
      font-size: 11px;
      font-weight: 700;
      letter-spacing: 0.12em;
      text-transform: uppercase;
      color: var(--accent);
      background: rgba(56, 189, 248, 0.12);
      border: 1px solid rgba(56, 189, 248, 0.32);
      border-radius: 999px;
      padding: 4px 11px;
      margin-bottom: 14px;
    }
    h1 {
      margin: 0 0 6px 0;
      font-size: 22px;
      font-weight: 800;
    }
    p {
      margin: 0 0 20px 0;
      font-size: 13.5px;
      color: var(--muted);
      line-height: 1.45;
    }
    label {
      display: block;
      font-size: 12.5px;
      font-weight: 600;
      color: var(--muted);
      margin-bottom: 6px;
    }
    input[type="password"] {
      width: 100%;
      padding: 12px 14px;
      border-radius: 10px;
      border: 1px solid #334155;
      background: #0B1220;
      color: var(--text);
      font-size: 15px;
      outline: none;
      margin-bottom: 16px;
    }
    input[type="password"]:focus {
      border-color: var(--accent);
      box-shadow: 0 0 0 3px rgba(56, 189, 248, 0.2);
    }
    button {
      width: 100%;
      padding: 12px 16px;
      border: none;
      border-radius: 10px;
      background: var(--accent);
      color: #071220;
      font-size: 15px;
      font-weight: 800;
      cursor: pointer;
    }
    button:hover { filter: brightness(1.06); }
    .error {
      background: rgba(248, 113, 113, 0.14);
      border: 1px solid rgba(248, 113, 113, 0.4);
      color: #FCA5A5;
      border-radius: 10px;
      padding: 10px 12px;
      font-size: 13px;
      margin-bottom: 16px;
    }
    .foot {
      margin-top: 18px;
      text-align: center;
      font-size: 11.5px;
      color: #6B7280;
    }
  </style>
</head>
<body>
  <form class="login-card" method="post" autocomplete="off">
    <span class="badge">REstelar · Focus Group</span>
    <h1>Panel Admin Beta</h1>
    <p>Ingresa la contraseña de administración para consultar la actividad del Focus Group.</p>
    <?php if ($loginError !== null) : ?>
      <div class="error"><?= h($loginError) ?></div>
    <?php endif; ?>
    <input type="hidden" name="action" value="login">
    <input type="hidden" name="csrf_token" value="<?= h($csrfToken) ?>">
    <label for="password">Contraseña</label>
    <input id="password" type="password" name="password" placeholder="••••••••••••" required autofocus>
    <button type="submit">Entrar al panel</button>
    <div class="foot">TAYTECH · Acceso restringido</div>
  </form>
</body>
</html>
<?php
    exit;
endif;

// ============================================================================
// CARGA DE MÉTRICAS Y TABLA DE TESTERS DESDE MYSQL (PDO)
// ============================================================================
$dbError = null;
$displayTz = new DateTimeZone('America/Bogota');
$nowUtc = new DateTimeImmutable('now', new DateTimeZone('UTC'));
$nowLocalLabel = $nowUtc->setTimezone($displayTz)->format('d/m/Y · H:i:s') . ' COT';

$kpis = [
    'total_users' => 0,
    'active_24h' => 0,
    'active_7d' => 0,
    'total_devices' => 0,
    'anon_devices' => 0,
    'total_motos' => 0,
    'motos_with_tripper' => 0,
    'total_trips' => 0,
    'total_km' => 0.0,
    'total_fuel' => 0,
    'total_alerts' => 0,
];
$betaGateState = null;
$testers = [];

try {
    $pdo = estela_db();

    // 1. KPIs globales (consultas simples y rápidas sobre tablas reales)
    $kpis['total_users'] = (int) $pdo->query('SELECT COUNT(*) FROM users')->fetchColumn();
    $kpis['total_devices'] = (int) $pdo->query('SELECT COUNT(*) FROM devices')->fetchColumn();
    $kpis['anon_devices'] = (int) $pdo->query('SELECT COUNT(*) FROM devices WHERE user_id IS NULL')->fetchColumn();

    $motoStats = $pdo->query(
        'SELECT COUNT(*) AS total_motos,
                SUM(CASE WHEN paired_tripper_mac IS NOT NULL AND paired_tripper_mac <> "" THEN 1 ELSE 0 END) AS with_tripper
         FROM motorcycles
         WHERE deleted_at IS NULL'
    )->fetch();
    $kpis['total_motos'] = (int) ($motoStats['total_motos'] ?? 0);
    $kpis['motos_with_tripper'] = (int) ($motoStats['with_tripper'] ?? 0);

    $tripStats = $pdo->query(
        'SELECT COUNT(*) AS total_trips, COALESCE(SUM(distance_km), 0) AS total_km
         FROM trip_sessions
         WHERE deleted_at IS NULL'
    )->fetch();
    $kpis['total_trips'] = (int) ($tripStats['total_trips'] ?? 0);
    $kpis['total_km'] = (float) ($tripStats['total_km'] ?? 0);

    $kpis['total_fuel'] = (int) $pdo->query(
        'SELECT COUNT(*) FROM fuel_logs WHERE deleted_at IS NULL'
    )->fetchColumn();

    $kpis['total_alerts'] = (int) $pdo->query(
        'SELECT COUNT(*) FROM maintenance_reminders WHERE deleted_at IS NULL AND is_active = 1'
    )->fetchColumn();

    // Estado opcional de Beta Gate (si ya importó restelar_beta_config)
    try {
        $bgRow = $pdo->query(
            'SELECT beta_active, min_version_code, expiration_date FROM restelar_beta_config WHERE id = 1 LIMIT 1'
        )->fetch();
        if (is_array($bgRow)) {
            $betaGateState = [
                'active' => ((int) $bgRow['beta_active']) === 1,
                'min_version' => (int) $bgRow['min_version_code'],
                'expiration' => (string) $bgRow['expiration_date'],
            ];
        }
    } catch (Throwable) {
        $betaGateState = null;
    }

    // 2. Usuarios + agregados reales por tabla
    $sqlUsers = <<<'SQL'
        SELECT
            u.id,
            u.email,
            u.display_name,
            u.last_login_at,
            u.created_at,
            u.updated_at AS user_updated_at,

            COALESCE(m_agg.moto_count, 0) AS moto_count,
            m_agg.last_moto_at,

            COALESCE(t_agg.trip_count, 0) AS trip_count,
            COALESCE(t_agg.total_km, 0) AS total_km,
            t_agg.last_trip_at,

            COALESCE(f_agg.fuel_count, 0) AS fuel_count,
            f_agg.last_fuel_at,

            COALESCE(r_agg.alert_count, 0) AS alert_count,
            r_agg.last_alert_at,

            COALESCE(d_agg.device_count, 0) AS device_count,
            d_agg.last_device_seen_at
        FROM users u
        LEFT JOIN (
            SELECT user_id, COUNT(*) AS moto_count, MAX(updated_at) AS last_moto_at
            FROM motorcycles
            WHERE deleted_at IS NULL AND user_id IS NOT NULL
            GROUP BY user_id
        ) m_agg ON m_agg.user_id = u.id
        LEFT JOIN (
            SELECT user_id, COUNT(*) AS trip_count, COALESCE(SUM(distance_km), 0) AS total_km, MAX(updated_at) AS last_trip_at
            FROM trip_sessions
            WHERE deleted_at IS NULL AND user_id IS NOT NULL
            GROUP BY user_id
        ) t_agg ON t_agg.user_id = u.id
        LEFT JOIN (
            SELECT user_id, COUNT(*) AS fuel_count, MAX(updated_at) AS last_fuel_at
            FROM fuel_logs
            WHERE deleted_at IS NULL AND user_id IS NOT NULL
            GROUP BY user_id
        ) f_agg ON f_agg.user_id = u.id
        LEFT JOIN (
            SELECT user_id, COUNT(*) AS alert_count, MAX(updated_at) AS last_alert_at
            FROM maintenance_reminders
            WHERE deleted_at IS NULL AND is_active = 1 AND user_id IS NOT NULL
            GROUP BY user_id
        ) r_agg ON r_agg.user_id = u.id
        LEFT JOIN (
            SELECT user_id, COUNT(*) AS device_count, MAX(last_seen_at) AS last_device_seen_at
            FROM devices
            WHERE user_id IS NOT NULL
            GROUP BY user_id
        ) d_agg ON d_agg.user_id = u.id
SQL;

    $rawUsers = $pdo->query($sqlUsers)->fetchAll();

    // 3. Moto activa por usuario (prioriza is_primary DESC, updated_at DESC)
    $motosByUser = [];
    $stmtActiveMotos = $pdo->query(
        'SELECT user_id, custom_name, brand, model_name, model_year, plate_number, odometer_km, paired_tripper_mac
         FROM motorcycles
         WHERE deleted_at IS NULL AND user_id IS NOT NULL
         ORDER BY user_id ASC, is_primary DESC, updated_at DESC'
    );
    foreach ($stmtActiveMotos->fetchAll() as $row) {
        $uid = (int) $row['user_id'];
        if (!isset($motosByUser[$uid])) {
            $motosByUser[$uid] = $row;
        }
    }

    // 4. Último dispositivo vinculado por usuario
    $deviceByUser = [];
    $stmtDevices = $pdo->query(
        'SELECT user_id, platform, app_version, os_version, device_model, last_seen_at
         FROM devices
         WHERE user_id IS NOT NULL
         ORDER BY user_id ASC, last_seen_at DESC'
    );
    foreach ($stmtDevices->fetchAll() as $row) {
        $uid = (int) $row['user_id'];
        if (!isset($deviceByUser[$uid])) {
            $deviceByUser[$uid] = $row;
        }
    }

    // 5. Suscripción / Trial vigente por usuario (prioriza pro/plus/trial activos)
    $subByUser = [];
    $stmtSubs = $pdo->query(
        "SELECT user_id, plan, status, provider, trial_expires_at, expires_at, updated_at
         FROM subscriptions
         WHERE user_id IS NOT NULL
         ORDER BY
            user_id ASC,
            CASE status WHEN 'active' THEN 0 ELSE 1 END ASC,
            CASE plan WHEN 'plus' THEN 0 WHEN 'pro' THEN 1 WHEN 'trial' THEN 2 ELSE 3 END ASC,
            updated_at DESC"
    );
    foreach ($stmtSubs->fetchAll() as $row) {
        $uid = (int) $row['user_id'];
        if (!isset($subByUser[$uid])) {
            $subByUser[$uid] = $row;
        }
    }

    // 6. Construir filas enriquecidas + calcular activos 24 h / 7 días
    $cutoff24h = $nowUtc->getTimestamp() - 86400;
    $cutoff7d = $nowUtc->getTimestamp() - (7 * 86400);

    foreach ($rawUsers as $u) {
        $uid = (int) $u['id'];
        $candidateTimes = array_filter([
            parse_utc_datetime($u['last_login_at'] ?? null),
            parse_utc_datetime($u['last_device_seen_at'] ?? null),
            parse_utc_datetime($u['last_moto_at'] ?? null),
            parse_utc_datetime($u['last_trip_at'] ?? null),
            parse_utc_datetime($u['last_fuel_at'] ?? null),
            parse_utc_datetime($u['last_alert_at'] ?? null),
        ]);

        /** @var DateTimeImmutable|null $lastActivity */
        $lastActivity = null;
        foreach ($candidateTimes as $dt) {
            if ($lastActivity === null || $dt->getTimestamp() > $lastActivity->getTimestamp()) {
                $lastActivity = $dt;
            }
        }
        $createdAt = parse_utc_datetime($u['created_at'] ?? null);
        $effectiveSortTs = ($lastActivity ?? $createdAt)?->getTimestamp() ?? 0;

        if ($lastActivity !== null) {
            $ts = $lastActivity->getTimestamp();
            if ($ts >= $cutoff24h) {
                $kpis['active_24h']++;
            }
            if ($ts >= $cutoff7d) {
                $kpis['active_7d']++;
            }
        }

        $activeMoto = $motosByUser[$uid] ?? null;
        $device = $deviceByUser[$uid] ?? null;
        $sub = $subByUser[$uid] ?? null;

        // Evaluar etiqueta de plan/trial
        $planLabel = 'FREE';
        $planTone = 'muted';
        $planDetail = 'Plan gratuito';
        if ($sub !== null) {
            $plan = strtolower((string) $sub['plan']);
            $status = strtolower((string) $sub['status']);
            $expDt = parse_utc_datetime($sub['trial_expires_at'] ?? ($sub['expires_at'] ?? null));
            $isExpiredByDate = $expDt !== null && $expDt->getTimestamp() < $nowUtc->getTimestamp();

            if (($plan === 'pro' || $plan === 'plus') && $status === 'active' && !$isExpiredByDate) {
                $planLabel = strtoupper($plan);
                $planTone = 'pro';
                $planDetail = 'Activo (' . (string) $sub['provider'] . ')';
            } elseif ($plan === 'trial' && $status === 'active' && !$isExpiredByDate) {
                $planLabel = 'TRIAL';
                $planTone = 'accent';
                $planDetail = $expDt !== null
                    ? 'Vence ' . $expDt->setTimezone($displayTz)->format('d/m/Y')
                    : 'Prueba 7 días activa';
            } elseif ($plan === 'trial') {
                $planLabel = 'TRIAL EXP';
                $planTone = 'warn';
                $planDetail = 'Prueba vencida';
            }
        }

        // Evaluar estado del dispositivo
        $deviceBadge = 'Sin dispositivo';
        $deviceTone = 'muted';
        $deviceDetail = 'Aún sin ping /device/status';
        if ($device !== null) {
            $devSeen = parse_utc_datetime($device['last_seen_at'] ?? null);
            $devAge = $devSeen !== null ? ($nowUtc->getTimestamp() - $devSeen->getTimestamp()) : 999999;
            $devVer = trim((string) ($device['app_version'] ?? ''));
            $devPlatform = strtoupper((string) ($device['platform'] ?? 'android'));
            $devModel = trim((string) ($device['device_model'] ?? ''));

            if ($devAge <= 86400) {
                $deviceBadge = 'Activo · v' . ($devVer !== '' ? $devVer : '?');
                $deviceTone = 'active';
            } elseif ($devAge <= 7 * 86400) {
                $deviceBadge = 'Reciente · v' . ($devVer !== '' ? $devVer : '?');
                $deviceTone = 'recent';
            } else {
                $deviceBadge = 'Inactivo · v' . ($devVer !== '' ? $devVer : '?');
                $deviceTone = 'stale';
            }

            $parts = [$devPlatform];
            if ($devModel !== '') {
                $parts[] = $devModel;
            }
            if ((int) $u['device_count'] > 1) {
                $parts[] = ((int) $u['device_count']) . ' disp.';
            }
            $deviceDetail = implode(' · ', $parts);
        }

        $testers[] = [
            'id' => $uid,
            'display_name' => trim((string) ($u['display_name'] ?? '')) ?: 'Piloto sin nombre',
            'email' => (string) $u['email'],
            'created_at_label' => $createdAt !== null
                ? $createdAt->setTimezone($displayTz)->format('d/m/Y')
                : '—',
            'activity' => describe_activity($lastActivity, $nowUtc, $displayTz),
            'sort_ts' => $effectiveSortTs,
            'moto_count' => (int) $u['moto_count'],
            'active_moto' => $activeMoto,
            'trip_count' => (int) $u['trip_count'],
            'total_km' => (float) $u['total_km'],
            'fuel_count' => (int) $u['fuel_count'],
            'alert_count' => (int) $u['alert_count'],
            'plan_label' => $planLabel,
            'plan_tone' => $planTone,
            'plan_detail' => $planDetail,
            'device_badge' => $deviceBadge,
            'device_tone' => $deviceTone,
            'device_detail' => $deviceDetail,
        ];
    }

    // Ordenar por última actividad descendente
    usort($testers, static fn(array $a, array $b): int => $b['sort_ts'] <=> $a['sort_ts']);
} catch (Throwable $e) {
    error_log('[admin_beta.php] Error consultando BD: ' . $e->getMessage());
    $dbError = 'No fue posible conectar o consultar la base de datos en este momento.';
}
?>
<!DOCTYPE html>
<html lang="es">
<head>
  <meta charset="UTF-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0">
  <meta name="robots" content="noindex, nofollow">
  <title>REstelar · Panel Focus Group Beta</title>
  <style>
    :root {
      --bg: #0B0F19;
      --card: #111827;
      --card-elev: #162033;
      --border: #1F2937;
      --accent: #38BDF8;
      --text: #F9FAFB;
      --muted: #9CA3AF;
      --green: #34D399;
      --amber: #FBBF24;
      --red: #F87171;
    }
    * { box-sizing: border-box; }
    body {
      margin: 0;
      background: var(--bg);
      color: var(--text);
      font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
      line-height: 1.4;
      -webkit-font-smoothing: antialiased;
    }
    .wrap {
      max-width: 1320px;
      margin: 0 auto;
      padding: 20px 16px 40px;
    }
    .topbar {
      display: flex;
      flex-wrap: wrap;
      align-items: center;
      justify-content: space-between;
      gap: 12px;
      margin-bottom: 20px;
      padding-bottom: 16px;
      border-bottom: 1px solid var(--border);
    }
    .brand {
      display: flex;
      flex-direction: column;
      gap: 4px;
    }
    .brand-title {
      display: flex;
      align-items: center;
      gap: 10px;
      flex-wrap: wrap;
    }
    .brand h1 {
      margin: 0;
      font-size: 22px;
      font-weight: 800;
      letter-spacing: -0.01em;
    }
    .brand-sub {
      font-size: 12.5px;
      color: var(--muted);
    }
    .actions {
      display: flex;
      align-items: center;
      gap: 8px;
      flex-wrap: wrap;
    }
    .btn {
      display: inline-flex;
      align-items: center;
      gap: 6px;
      padding: 8px 13px;
      border-radius: 9px;
      border: 1px solid #334155;
      background: var(--card);
      color: var(--text);
      font-size: 13px;
      font-weight: 700;
      text-decoration: none;
      cursor: pointer;
    }
    .btn:hover { border-color: var(--accent); color: var(--accent); }
    .btn-danger {
      border-color: rgba(248, 113, 113, 0.4);
      color: #FCA5A5;
    }
    .btn-danger:hover {
      border-color: var(--red);
      color: #FEE2E2;
      background: rgba(248, 113, 113, 0.12);
    }

    .pill {
      display: inline-flex;
      align-items: center;
      gap: 5px;
      padding: 3px 9px;
      border-radius: 999px;
      font-size: 11px;
      font-weight: 700;
      letter-spacing: 0.03em;
      white-space: nowrap;
    }
    .pill-accent {
      background: rgba(56, 189, 248, 0.14);
      color: var(--accent);
      border: 1px solid rgba(56, 189, 248, 0.35);
    }
    .pill-active {
      background: rgba(52, 211, 153, 0.14);
      color: var(--green);
      border: 1px solid rgba(52, 211, 153, 0.35);
    }
    .pill-recent {
      background: rgba(56, 189, 248, 0.12);
      color: #7DD3FC;
      border: 1px solid rgba(56, 189, 248, 0.28);
    }
    .pill-pro {
      background: rgba(251, 191, 36, 0.16);
      color: var(--amber);
      border: 1px solid rgba(251, 191, 36, 0.4);
    }
    .pill-warn {
      background: rgba(248, 113, 113, 0.14);
      color: #FCA5A5;
      border: 1px solid rgba(248, 113, 113, 0.35);
    }
    .pill-stale, .pill-muted {
      background: rgba(156, 163, 175, 0.12);
      color: #CBD5E1;
      border: 1px solid rgba(156, 163, 175, 0.24);
    }

    .kpi-grid {
      display: grid;
      grid-template-columns: repeat(4, minmax(0, 1fr));
      gap: 14px;
      margin-bottom: 22px;
    }
    @media (max-width: 960px) {
      .kpi-grid { grid-template-columns: repeat(2, minmax(0, 1fr)); }
    }
    @media (max-width: 520px) {
      .kpi-grid { grid-template-columns: 1fr; }
    }
    .kpi {
      background: var(--card);
      border: 1px solid var(--border);
      border-radius: 14px;
      padding: 16px 18px;
    }
    .kpi-label {
      font-size: 11.5px;
      font-weight: 700;
      letter-spacing: 0.06em;
      text-transform: uppercase;
      color: var(--muted);
      margin-bottom: 8px;
    }
    .kpi-val {
      font-size: 28px;
      font-weight: 800;
      color: var(--text);
      line-height: 1.15;
    }
    .kpi-val span.accent { color: var(--accent); }
    .kpi-sub {
      margin-top: 6px;
      font-size: 12px;
      color: var(--muted);
    }

    .panel {
      background: var(--card);
      border: 1px solid var(--border);
      border-radius: 14px;
      overflow: hidden;
    }
    .panel-head {
      display: flex;
      flex-wrap: wrap;
      align-items: center;
      justify-content: space-between;
      gap: 12px;
      padding: 15px 18px;
      border-bottom: 1px solid var(--border);
    }
    .panel-head h2 {
      margin: 0;
      font-size: 15.5px;
      font-weight: 800;
    }
    .search-input {
      width: 280px;
      max-width: 100%;
      padding: 8px 12px;
      border-radius: 9px;
      border: 1px solid #334155;
      background: #0B1220;
      color: var(--text);
      font-size: 13px;
      outline: none;
    }
    .search-input:focus {
      border-color: var(--accent);
    }

    .table-scroll {
      width: 100%;
      overflow-x: auto;
      -webkit-overflow-scrolling: touch;
    }
    table {
      width: 100%;
      border-collapse: collapse;
      min-width: 920px;
    }
    th {
      text-align: left;
      padding: 11px 14px;
      font-size: 11px;
      font-weight: 700;
      text-transform: uppercase;
      letter-spacing: 0.06em;
      color: var(--muted);
      background: #0D1424;
      border-bottom: 1px solid var(--border);
      white-space: nowrap;
    }
    td {
      padding: 13px 14px;
      border-bottom: 1px solid var(--border);
      vertical-align: top;
      font-size: 13px;
    }
    tbody tr:hover {
      background: rgba(56, 189, 248, 0.04);
    }
    tbody tr:last-child td { border-bottom: none; }

    .user-cell {
      display: flex;
      align-items: center;
      gap: 10px;
    }
    .avatar {
      width: 34px;
      height: 34px;
      border-radius: 50%;
      background: rgba(56, 189, 248, 0.16);
      border: 1px solid rgba(56, 189, 248, 0.35);
      color: var(--accent);
      display: flex;
      align-items: center;
      justify-content: center;
      font-size: 12px;
      font-weight: 800;
      flex-shrink: 0;
    }
    .primary-txt {
      font-weight: 700;
      color: var(--text);
    }
    .sub-txt {
      font-size: 12px;
      color: var(--muted);
      margin-top: 2px;
    }
    .metric-strong {
      font-weight: 800;
      color: var(--accent);
      font-size: 13.5px;
    }
    .stack {
      display: flex;
      flex-direction: column;
      gap: 4px;
      align-items: flex-start;
    }
    .alert-box {
      margin-bottom: 18px;
      padding: 14px 16px;
      border-radius: 12px;
      background: rgba(248, 113, 113, 0.12);
      border: 1px solid rgba(248, 113, 113, 0.38);
      color: #FCA5A5;
      font-size: 13.5px;
    }
    .empty {
      padding: 36px 20px;
      text-align: center;
      color: var(--muted);
      font-size: 14px;
    }
  </style>
</head>
<body>
  <div class="wrap">
    <header class="topbar">
      <div class="brand">
        <div class="brand-title">
          <h1>REstelar · Monitor Beta</h1>
          <span class="pill pill-accent">Focus Group</span>
          <?php if ($betaGateState !== null) : ?>
            <span class="pill <?= $betaGateState['active'] ? 'pill-active' : 'pill-warn' ?>">
              Kill Switch: <?= $betaGateState['active'] ? 'BETA ACTIVA' : 'CERRADA' ?> (v&ge;<?= h($betaGateState['min_version']) ?>)
            </span>
          <?php endif; ?>
        </div>
        <div class="brand-sub">Actualizado: <?= h($nowLocalLabel) ?> · Host: <?= h($_SERVER['HTTP_HOST'] ?? 'restelar.glbmultienvios.com') ?></div>
      </div>
      <div class="actions">
        <a class="btn" href="<?= h(strtok((string) ($_SERVER['REQUEST_URI'] ?? 'admin_beta.php'), '?')) ?>">Actualizar</a>
        <form method="post" style="margin:0;">
          <input type="hidden" name="action" value="logout">
          <input type="hidden" name="csrf_token" value="<?= h($csrfToken) ?>">
          <button type="submit" class="btn btn-danger">Cerrar sesión</button>
        </form>
      </div>
    </header>

    <?php if ($dbError !== null) : ?>
      <div class="alert-box"><?= h($dbError) ?></div>
    <?php endif; ?>

    <section class="kpi-grid">
      <div class="kpi">
        <div class="kpi-label">Usuarios Google</div>
        <div class="kpi-val"><span class="accent"><?= h(format_number($kpis['total_users'])) ?></span></div>
        <div class="kpi-sub">
          <?= h(format_number($kpis['total_devices'])) ?> dispositivos (<?= h(format_number($kpis['anon_devices'])) ?> sin login)
        </div>
      </div>

      <div class="kpi">
        <div class="kpi-label">Activos (24 h / 7 días)</div>
        <div class="kpi-val">
          <span class="accent"><?= h(format_number($kpis['active_24h'])) ?></span>
          <span style="color:#4B5563;font-size:20px;"> / </span>
          <?= h(format_number($kpis['active_7d'])) ?>
        </div>
        <div class="kpi-sub">Con login, sync o ping reciente</div>
      </div>

      <div class="kpi">
        <div class="kpi-label">Motos registradas</div>
        <div class="kpi-val"><?= h(format_number($kpis['total_motos'])) ?></div>
        <div class="kpi-sub"><?= h(format_number($kpis['motos_with_tripper'])) ?> con Tripper Pod MAC vinculado</div>
      </div>

      <div class="kpi">
        <div class="kpi-label">Viajes y tanqueadas</div>
        <div class="kpi-val">
          <span class="accent"><?= h(format_number($kpis['total_trips'])) ?></span>
          <span style="color:#4B5563;font-size:18px;"> · </span>
          <?= h(format_number($kpis['total_fuel'])) ?>
        </div>
        <div class="kpi-sub">
          <?= h(format_number($kpis['total_km'], 1)) ?> km acumulados · <?= h(format_number($kpis['total_alerts'])) ?> alertas activas
        </div>
      </div>
    </section>

    <section class="panel">
      <div class="panel-head">
        <h2>Testers registrados (<?= h(count($testers)) ?>)</h2>
        <input
          id="filterInput"
          class="search-input"
          type="search"
          placeholder="Filtrar por nombre, correo, moto o versión..."
          aria-label="Filtrar testers"
        >
      </div>

      <?php if ($testers === []) : ?>
        <div class="empty">Aún no hay usuarios con cuenta Google sincronizados en la base de datos.</div>
      <?php else : ?>
        <div class="table-scroll">
          <table id="testersTable">
            <thead>
              <tr>
                <th>Piloto / Gmail</th>
                <th>Última actividad</th>
                <th>Moto activa</th>
                <th>Viajes y km</th>
                <th>Tanqueadas / Alertas</th>
                <th>Plan / Dispositivo</th>
              </tr>
            </thead>
            <tbody>
              <?php foreach ($testers as $t) : ?>
                <?php
                  $moto = $t['active_moto'];
                  $motoTitle = 'Sin moto sincronizada';
                  $motoMeta = '';
                  $hasTripper = false;
                  if (is_array($moto)) {
                      $custom = trim((string) ($moto['custom_name'] ?? ''));
                      $brand = trim((string) ($moto['brand'] ?? ''));
                      $model = trim((string) ($moto['model_name'] ?? ''));
                      $year = $moto['model_year'] !== null ? (string) $moto['model_year'] : '';
                      $plate = trim((string) ($moto['plate_number'] ?? ''));
                      $odo = $moto['odometer_km'] !== null ? format_number((float) $moto['odometer_km'], 0) . ' km' : '';
                      $hasTripper = trim((string) ($moto['paired_tripper_mac'] ?? '')) !== '';

                      $motoTitle = $custom !== '' ? $custom : ($model !== '' ? $model : 'Mi Moto');
                      $metaParts = array_filter([
                          trim($brand . ' ' . $model),
                          $year,
                          $plate !== '' ? 'Placa ' . $plate : '',
                          $odo,
                      ]);
                      $motoMeta = implode(' · ', $metaParts);
                  }
                ?>
                <tr>
                  <td>
                    <div class="user-cell">
                      <div class="avatar"><?= h(user_initials($t['display_name'], $t['email'])) ?></div>
                      <div>
                        <div class="primary-txt"><?= h($t['display_name']) ?></div>
                        <div class="sub-txt"><?= h($t['email']) ?></div>
                        <div class="sub-txt">Alta: <?= h($t['created_at_label']) ?></div>
                      </div>
                    </div>
                  </td>

                  <td>
                    <div class="stack">
                      <span class="pill pill-<?= h($t['activity']['tone']) ?>">
                        <?= h($t['activity']['badge']) ?>
                      </span>
                      <span class="sub-txt"><?= h($t['activity']['detail']) ?></span>
                    </div>
                  </td>

                  <td>
                    <div class="primary-txt">
                      <?= h($motoTitle) ?>
                      <?php if ($t['moto_count'] > 1) : ?>
                        <span class="sub-txt">(+<?= h($t['moto_count'] - 1) ?>)</span>
                      <?php endif; ?>
                    </div>
                    <?php if ($motoMeta !== '') : ?>
                      <div class="sub-txt"><?= h($motoMeta) ?></div>
                    <?php endif; ?>
                    <?php if ($hasTripper) : ?>
                      <div style="margin-top:4px;"><span class="pill pill-accent">RE · Tripper MAC</span></div>
                    <?php endif; ?>
                  </td>

                  <td>
                    <div class="metric-strong"><?= h(format_number($t['trip_count'])) ?> viajes</div>
                    <div class="sub-txt"><?= h(format_number($t['total_km'], 2)) ?> km totales</div>
                  </td>

                  <td>
                    <div class="primary-txt"><?= h(format_number($t['fuel_count'])) ?> tanqueadas</div>
                    <div class="sub-txt"><?= h(format_number($t['alert_count'])) ?> alertas activas</div>
                  </td>

                  <td>
                    <div class="stack">
                      <span class="pill pill-<?= h($t['plan_tone']) ?>"><?= h($t['plan_label']) ?></span>
                      <span class="sub-txt"><?= h($t['plan_detail']) ?></span>
                      <span class="pill pill-<?= h($t['device_tone']) ?>"><?= h($t['device_badge']) ?></span>
                      <span class="sub-txt"><?= h($t['device_detail']) ?></span>
                    </div>
                  </td>
                </tr>
              <?php endforeach; ?>
            </tbody>
          </table>
        </div>
      <?php endif; ?>
    </section>
  </div>

  <script>
    (function () {
      const input = document.getElementById('filterInput');
      const table = document.getElementById('testersTable');
      if (!input || !table) return;
      input.addEventListener('input', function () {
        const q = input.value.trim().toLowerCase();
        const rows = table.querySelectorAll('tbody tr');
        rows.forEach(function (row) {
          const text = (row.textContent || '').toLowerCase();
          row.style.display = q === '' || text.indexOf(q) !== -1 ? '' : 'none';
        });
      });
    })();
  </script>
</body>
</html>
