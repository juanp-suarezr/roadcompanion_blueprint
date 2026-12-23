<?php
declare(strict_types=1);

final class HealthController
{
    public static function handle(): never
    {
        try {
            $pdo = estela_db();
            $pdo->query('SELECT 1')->fetchColumn();

            estela_json_response([
                'ok' => true,
                'service' => 'estela-api',
                'version' => estela_env('APP_VERSION', '1.0.0'),
                'env' => estela_env('APP_ENV', 'production'),
                'database' => 'connected',
                'server_time_utc' => estela_utc_now_iso(),
            ], 200);
        } catch (Throwable $e) {
            $debug = estela_env('APP_DEBUG', 'false') === 'true';
            estela_json_response([
                'ok' => false,
                'service' => 'estela-api',
                'database' => 'error',
                'error' => [
                    'code' => 'DB_UNAVAILABLE',
                    'message' => $debug
                        ? $e->getMessage()
                        : 'No fue posible conectar con la base de datos.',
                ],
            ], 503);
        }
    }
}
