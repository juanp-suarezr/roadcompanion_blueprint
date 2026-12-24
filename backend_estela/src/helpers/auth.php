<?php
declare(strict_types=1);

require_once dirname(__DIR__) . '/config/env.php';
require_once __DIR__ . '/response.php';

function estela_base64url_encode(string $data): string
{
    return rtrim(strtr(base64_encode($data), '+/', '-_'), '=');
}

function estela_base64url_decode(string $data): string
{
    $padding = strlen($data) % 4;
    if ($padding > 0) {
        $data .= str_repeat('=', 4 - $padding);
    }
    $decoded = base64_decode(strtr($data, '-_', '+/'), true);
    return $decoded === false ? '' : $decoded;
}

/**
 * Emite un JWT HS256 compacto sin dependencias externas.
 */
function estela_jwt_encode(array $claims): string
{
    $secret = estela_env('JWT_SECRET');
    if (strlen($secret) < 32) {
        estela_error_response(
            'SERVER_MISCONFIGURED',
            'JWT_SECRET debe configurarse con al menos 32 caracteres en .env.',
            500
        );
    }

    $header = estela_base64url_encode(json_encode(['alg' => 'HS256', 'typ' => 'JWT']));
    $payload = estela_base64url_encode(json_encode($claims, JSON_UNESCAPED_SLASHES));
    $signature = estela_base64url_encode(
        hash_hmac('sha256', $header . '.' . $payload, $secret, true)
    );

    return $header . '.' . $payload . '.' . $signature;
}

/**
 * Verifica firma HMAC-SHA256 y expiración de un Bearer JWT.
 */
function estela_jwt_decode(string $token): ?array
{
    $secret = estela_env('JWT_SECRET');
    if (strlen($secret) < 32) {
        return null;
    }

    $parts = explode('.', $token);
    if (count($parts) !== 3) {
        return null;
    }
    [$headerB64, $payloadB64, $sigB64] = $parts;

    $expectedSig = estela_base64url_encode(
        hash_hmac('sha256', $headerB64 . '.' . $payloadB64, $secret, true)
    );
    if (!hash_equals($expectedSig, $sigB64)) {
        return null;
    }

    $payloadJson = estela_base64url_decode($payloadB64);
    $claims = json_decode($payloadJson, true);
    if (!is_array($claims)) {
        return null;
    }

    if (isset($claims['exp']) && (int) $claims['exp'] < time()) {
        return null;
    }

    return $claims;
}

function estela_extract_bearer_token(): ?string
{
    $header = $_SERVER['HTTP_AUTHORIZATION']
        ?? $_SERVER['REDIRECT_HTTP_AUTHORIZATION']
        ?? '';

    if ($header === '' && function_exists('apache_request_headers')) {
        $headers = apache_request_headers();
        foreach ($headers as $name => $value) {
            if (strtolower((string) $name) === 'authorization') {
                $header = (string) $value;
                break;
            }
        }
    }

    if (preg_match('/^\s*Bearer\s+(.+)\s*$/i', $header, $matches)) {
        return trim($matches[1]);
    }
    return null;
}

function estela_optional_auth_claims(): ?array
{
    $token = estela_extract_bearer_token();
    if ($token === null) {
        return null;
    }
    return estela_jwt_decode($token);
}

function estela_require_auth_claims(): array
{
    $token = estela_extract_bearer_token();
    if ($token === null) {
        estela_error_response('UNAUTHORIZED', 'Falta header Authorization: Bearer <token>.', 401);
    }
    $claims = estela_jwt_decode($token);
    if ($claims === null || empty($claims['uid'])) {
        estela_error_response('INVALID_TOKEN', 'El token Bearer es inválido o expiró.', 401);
    }
    return $claims;
}

/**
 * Valida un `id_token` de Google Sign-In contra el endpoint oficial tokeninfo de Google.
 */
function estela_verify_google_id_token(string $idToken): ?array
{
    $url = 'https://oauth2.googleapis.com/tokeninfo?id_token=' . rawurlencode($idToken);
    $raw = null;
    $statusCode = 0;

    if (function_exists('curl_init')) {
        $ch = curl_init($url);
        curl_setopt_array($ch, [
            CURLOPT_RETURNTRANSFER => true,
            CURLOPT_TIMEOUT => 8,
            CURLOPT_CONNECTTIMEOUT => 4,
            CURLOPT_SSL_VERIFYPEER => true,
        ]);
        $result = curl_exec($ch);
        $statusCode = (int) curl_getinfo($ch, CURLINFO_HTTP_CODE);
        curl_close($ch);
        if (is_string($result)) {
            $raw = $result;
        }
    } else {
        $context = stream_context_create([
            'http' => ['timeout' => 8, 'ignore_errors' => true],
        ]);
        $result = @file_get_contents($url, false, $context);
        if (is_string($result)) {
            $raw = $result;
            $statusCode = 200;
        }
    }

    if ($raw === null || $statusCode !== 200) {
        return null;
    }

    $data = json_decode($raw, true);
    if (!is_array($data) || empty($data['sub']) || empty($data['email'])) {
        return null;
    }

    $expectedClientId = estela_env('GOOGLE_WEB_CLIENT_ID');
    if ($expectedClientId === '') {
        $expectedClientId = estela_env('GOOGLE_CLIENT_ID');
    }
    if ($expectedClientId !== '' && ($data['aud'] ?? '') !== $expectedClientId) {
        return null;
    }

    if (isset($data['email_verified']) && $data['email_verified'] === 'false') {
        return null;
    }

    return [
        'google_uid' => (string) $data['sub'],
        'email' => strtolower(trim((string) $data['email'])),
        'display_name' => isset($data['name']) ? (string) $data['name'] : null,
        'avatar_url' => isset($data['picture']) ? (string) $data['picture'] : null,
        'locale' => isset($data['locale']) ? (string) $data['locale'] : 'es-CO',
    ];
}
