<?php
declare(strict_types=1);

/**
 * REstelar Beta Gate — Endpoint GET ligero de expiración y Kill Switch.
 * Subir en Hostinger (ej. public_html/api/beta-status.php) y reemplazar las credenciales.
 */

header('Content-Type: application/json; charset=utf-8');
header('Cache-Control: no-store, no-cache, must-revalidate, max-age=0');
header('Pragma: no-cache');

if (($_SERVER['REQUEST_METHOD'] ?? 'GET') !== 'GET') {
    http_response_code(405);
    echo json_encode([
        'error' => 'Method Not Allowed',
    ], JSON_UNESCAPED_UNICODE);
    exit;
}

// ============================================================================
// CREDENCIALES DE BASE DE DATOS (REEMPLAZAR AL SUBIR A HOSTINGER)
// ============================================================================
$host = 'localhost';
$db   = 'uXXXXXXXXX_restelar';
$user = 'uXXXXXXXXX_usuario';
$pass = 'TU_CONTRASENA_MYSQL';
// ============================================================================

try {
    $dsn = "mysql:host={$host};dbname={$db};charset=utf8mb4";
    $pdo = new PDO($dsn, $user, $pass, [
        PDO::ATTR_ERRMODE            => PDO::ERRMODE_EXCEPTION,
        PDO::ATTR_DEFAULT_FETCH_MODE => PDO::FETCH_ASSOC,
        PDO::ATTR_EMULATE_PREPARES   => false,
    ]);

    $stmt = $pdo->query(
        'SELECT beta_active, min_version_code, expiration_date, message, action_url '
        . 'FROM restelar_beta_config WHERE id = 1 LIMIT 1'
    );
    $row = $stmt->fetch();

    if (!$row) {
        http_response_code(503);
        echo json_encode([
            'error' => 'Beta configuration not found',
        ], JSON_UNESCAPED_UNICODE);
        exit;
    }

    $tz = new DateTimeZone('America/Bogota');
    $expDate = new DateTimeImmutable((string) $row['expiration_date'], $tz);

    $actionUrl = isset($row['action_url']) && trim((string) $row['action_url']) !== ''
        ? trim((string) $row['action_url'])
        : null;

    echo json_encode([
        'beta_active'      => ((int) $row['beta_active']) === 1,
        'min_version_code' => (int) $row['min_version_code'],
        'expiration_date'  => $expDate->format(DateTimeInterface::ATOM),
        'message'          => (string) $row['message'],
        'action_url'       => $actionUrl,
    ], JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES);
} catch (Throwable $e) {
    http_response_code(500);
    echo json_encode([
        'error' => 'Service temporarily unavailable',
    ], JSON_UNESCAPED_UNICODE);
}
