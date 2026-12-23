<?php
declare(strict_types=1);

require_once __DIR__ . '/env.php';

/**
 * Retorna instancia PDO singleton configurada para MySQL 8 / MariaDB en UTF-8 (utf8mb4) y UTC.
 */
function estela_db(): PDO
{
    static $pdo = null;
    if ($pdo instanceof PDO) {
        return $pdo;
    }

    estela_load_env();

    $host = estela_env('DB_HOST', '127.0.0.1');
    $port = estela_env('DB_PORT', '3306');
    $dbname = estela_env('DB_DATABASE', 'estela_app_db');
    $user = estela_env('DB_USERNAME', 'root');
    $pass = estela_env('DB_PASSWORD', '');

    $dsn = sprintf('mysql:host=%s;port=%s;dbname=%s;charset=utf8mb4', $host, $port, $dbname);

    $pdo = new PDO($dsn, $user, $pass, [
        PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION,
        PDO::ATTR_DEFAULT_FETCH_MODE => PDO::FETCH_ASSOC,
        PDO::ATTR_EMULATE_PREPARES => false,
    ]);

    $pdo->exec("SET time_zone = '+00:00'");

    return $pdo;
}
