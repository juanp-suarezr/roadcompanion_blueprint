<?php
declare(strict_types=1);

final class AuthController
{
    public static function googleLogin(): never
    {
        $body = estela_read_json_body();
        $idToken = trim((string) ($body['id_token'] ?? ''));
        $deviceUuid = trim((string) ($body['device_uuid'] ?? ''));

        if ($idToken === '' || $deviceUuid === '' || strlen($deviceUuid) > 64) {
            estela_error_response(
                'VALIDATION_ERROR',
                'Los campos id_token y device_uuid son obligatorios.',
                400
            );
        }

        $googleUser = estela_verify_google_id_token($idToken);
        if ($googleUser === null) {
            estela_error_response(
                'INVALID_GOOGLE_TOKEN',
                'El id_token de Google es inválido, expiró o no corresponde a esta aplicación.',
                401
            );
        }

        $platform = strtolower(trim((string) ($body['platform'] ?? 'android')));
        if (!in_array($platform, ['android', 'ios'], true)) {
            $platform = 'android';
        }
        $appVersion = substr(trim((string) ($body['app_version'] ?? '1.0.0')), 0, 32) ?: '1.0.0';
        $osVersion = isset($body['os_version']) ? substr(trim((string) $body['os_version']), 0, 64) : null;
        $deviceModel = isset($body['device_model']) ? substr(trim((string) $body['device_model']), 0, 120) : null;

        $pdo = estela_db();
        $pdo->beginTransaction();

        try {
            // 1. Upsert usuario por google_uid
            $upsertUser = $pdo->prepare(
                'INSERT INTO users (google_uid, email, display_name, avatar_url, locale, last_login_at)
                 VALUES (:google_uid, :email, :display_name, :avatar_url, :locale, UTC_TIMESTAMP())
                 ON DUPLICATE KEY UPDATE
                   email = VALUES(email),
                   display_name = COALESCE(VALUES(display_name), display_name),
                   avatar_url = COALESCE(VALUES(avatar_url), avatar_url),
                   locale = VALUES(locale),
                   last_login_at = UTC_TIMESTAMP()'
            );
            $upsertUser->execute([
                ':google_uid' => $googleUser['google_uid'],
                ':email' => $googleUser['email'],
                ':display_name' => $googleUser['display_name'],
                ':avatar_url' => $googleUser['avatar_url'],
                ':locale' => substr($googleUser['locale'], 0, 16),
            ]);

            $userStmt = $pdo->prepare(
                'SELECT id, google_uid, email, display_name, avatar_url FROM users WHERE google_uid = :google_uid LIMIT 1'
            );
            $userStmt->execute([':google_uid' => $googleUser['google_uid']]);
            $userRow = $userStmt->fetch();
            $userId = (int) $userRow['id'];

            // 2. Vincular device_uuid al usuario autenticado
            $upsertDevice = $pdo->prepare(
                'INSERT INTO devices (device_uuid, user_id, platform, app_version, os_version, device_model, first_seen_at, last_seen_at)
                 VALUES (:device_uuid, :user_id, :platform, :app_version, :os_version, :device_model, UTC_TIMESTAMP(), UTC_TIMESTAMP())
                 ON DUPLICATE KEY UPDATE
                   user_id = VALUES(user_id),
                   platform = VALUES(platform),
                   app_version = VALUES(app_version),
                   os_version = COALESCE(VALUES(os_version), os_version),
                   device_model = COALESCE(VALUES(device_model), device_model),
                   last_seen_at = UTC_TIMESTAMP()'
            );
            $upsertDevice->execute([
                ':device_uuid' => $deviceUuid,
                ':user_id' => $userId,
                ':platform' => $platform,
                ':app_version' => $appVersion,
                ':os_version' => $osVersion,
                ':device_model' => $deviceModel,
            ]);

            $devStmt = $pdo->prepare('SELECT id FROM devices WHERE device_uuid = :device_uuid LIMIT 1');
            $devStmt->execute([':device_uuid' => $deviceUuid]);
            $deviceId = (int) $devStmt->fetchColumn();

            // 3. Reasignar suscripciones o motos previas anónimas de este dispositivo al usuario
            $linkSubs = $pdo->prepare(
                'UPDATE subscriptions SET user_id = :user_id WHERE device_id = :device_id AND user_id IS NULL'
            );
            $linkSubs->execute([':user_id' => $userId, ':device_id' => $deviceId]);

            $linkMotos = $pdo->prepare(
                'UPDATE motorcycles SET user_id = :user_id WHERE device_id = :device_id AND user_id IS NULL'
            );
            $linkMotos->execute([':user_id' => $userId, ':device_id' => $deviceId]);

            // Vincular perfil de ranking v2 si la tabla ya existe en el servidor
            try {
                $linkRanking = $pdo->prepare(
                    'UPDATE rider_ranking_profiles SET user_id = :user_id WHERE device_id = :device_uuid AND user_id IS NULL'
                );
                $linkRanking->execute([':user_id' => $userId, ':device_uuid' => $deviceUuid]);
            } catch (Throwable) {
                // Ignorar si la tabla rider_ranking_profiles aún no fue migrada
            }

            $pdo->commit();
        } catch (Throwable $e) {
            if ($pdo->inTransaction()) {
                $pdo->rollBack();
            }
            throw $e;
        }

        $ttl = max(3600, (int) estela_env('JWT_TTL_SECONDS', '2592000'));
        $now = time();
        $token = estela_jwt_encode([
            'iss' => 'estela-api',
            'uid' => $userId,
            'did' => $deviceId,
            'duuid' => $deviceUuid,
            'iat' => $now,
            'exp' => $now + $ttl,
        ]);

        $appConfig = estela_fetch_public_config($pdo);
        $subscription = estela_resolve_effective_subscription($pdo, $userId, $deviceId);
        $adsEnabled = estela_resolve_ads_enabled($subscription, $appConfig);

        estela_json_response([
            'ok' => true,
            'token' => $token,
            'token_type' => 'Bearer',
            'expires_in' => $ttl,
            'user' => [
                'id' => $userId,
                'google_uid' => $userRow['google_uid'],
                'email' => $userRow['email'],
                'display_name' => $userRow['display_name'],
                'avatar_url' => $userRow['avatar_url'],
            ],
            'subscription' => $subscription,
            'ads' => [
                'enabled' => $adsEnabled,
            ],
        ]);
    }
}
