<?php
declare(strict_types=1);

require_once __DIR__ . '/config/env.php';
require_once __DIR__ . '/config/database.php';
require_once __DIR__ . '/helpers/response.php';
require_once __DIR__ . '/helpers/auth.php';

require_once __DIR__ . '/controllers/HealthController.php';
require_once __DIR__ . '/controllers/DeviceController.php';
require_once __DIR__ . '/controllers/AuthController.php';
require_once __DIR__ . '/controllers/SyncController.php';
require_once __DIR__ . '/controllers/PlacesController.php';
require_once __DIR__ . '/controllers/BrandsController.php';
require_once __DIR__ . '/controllers/DivipolaController.php';
require_once __DIR__ . '/controllers/RankingController.php';

estela_load_env();
date_default_timezone_set(estela_env('APP_TIMEZONE', 'UTC'));

// CORS headers para pruebas locales y clientes móviles
$allowOrigin = estela_env('CORS_ALLOW_ORIGIN', '*');
header('Access-Control-Allow-Origin: ' . $allowOrigin);
header('Access-Control-Allow-Headers: Authorization, Content-Type, Accept');
header('Access-Control-Allow-Methods: GET, POST, OPTIONS');

$method = strtoupper($_SERVER['REQUEST_METHOD'] ?? 'GET');
if ($method === 'OPTIONS') {
    http_response_code(204);
    exit;
}

// Normaliza la ruta incluso si la API se despliega en una subcarpeta (ej. /estela_api/api/health)
$uriPath = parse_url($_SERVER['REQUEST_URI'] ?? '/', PHP_URL_PATH) ?: '/';
$apiPos = strpos($uriPath, '/api/');
$route = $apiPos !== false ? substr($uriPath, $apiPos) : $uriPath;
$route = rtrim($route, '/') ?: '/';

try {
    match (true) {
        $method === 'GET' && $route === '/api/health' => HealthController::handle(),
        $method === 'POST' && $route === '/api/device/status' => DeviceController::status(),
        $method === 'POST' && $route === '/api/auth/google' => AuthController::googleLogin(),
        $method === 'POST' && $route === '/api/sync/push' => SyncController::push(),
        $method === 'GET' && $route === '/api/sync/pull' => SyncController::pull(),
        $method === 'GET' && $route === '/api/places' => PlacesController::nearby(),
        $method === 'GET' && $route === '/api/brands' => BrandsController::listAll(),
        $method === 'POST' && $route === '/api/brands' => BrandsController::create(),
        $method === 'GET' && $route === '/api/divipola/departments' => DivipolaController::departments(),
        $method === 'GET' && $route === '/api/divipola/municipalities' => DivipolaController::municipalities(),
        $method === 'GET' && $route === '/api/ranking' => RankingController::leaderboard(),
        $method === 'POST' && $route === '/api/ranking/sync' => RankingController::sync(),
        default => estela_error_response(
            'NOT_FOUND',
            sprintf('Endpoint no encontrado: %s %s', $method, $route),
            404
        ),
    };
} catch (PDOException $e) {
    $debug = estela_env('APP_DEBUG', 'false') === 'true';
    estela_error_response(
        'DATABASE_ERROR',
        $debug ? $e->getMessage() : 'Error interno al consultar la base de datos.',
        500
    );
} catch (Throwable $e) {
    $debug = estela_env('APP_DEBUG', 'false') === 'true';
    estela_error_response(
        'INTERNAL_ERROR',
        $debug ? $e->getMessage() : 'Error interno inesperado en el servidor.',
        500
    );
}
