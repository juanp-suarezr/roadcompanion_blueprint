<?php
declare(strict_types=1);

final class DeviceController
{
    public static function status(): never
    {
        $body = estela_read_json_body();
        $deviceUuid = trim((string) ($body['device_uuid'] ?? ''));

        if ($deviceUuid === '' || strlen($deviceUuid) > 64) {
            estela_error_response(
                'VALIDATION_ERROR',
                'El campo device_uuid es obligatorio (máx. 64 caracteres).',
                400
            );
        }

        $platform = strtolower(trim((string) ($body['platform'] ?? 'android')));
        if (!in_array($platform, ['android', 'ios'], true)) {
            $platform = 'android';
        }
        $appVersion = substr(trim((string) ($body['app_version'] ?? '1.0.0')), 0, 32) ?: '1.0.0';
        $osVersion = isset($body['os_version']) ? substr(trim((string) $body['os_version']), 0, 64) : null;
        $deviceModel = isset($body['device_model']) ? substr(trim((string) $body['device_model']), 0, 120) : null;

        $claims = estela_optional_auth_claims();
        $authUserId = isset($claims['uid']) ? (int) $claims['uid'] : null;

        $pdo = estela_db();

        $upsert = $pdo->prepare(
            'INSERT INTO devices (device_uuid, user_id, platform, app_version, os_version, device_model, first_seen_at, last_seen_at)
             VALUES (:device_uuid, :user_id, :platform, :app_version, :os_version, :device_model, UTC_TIMESTAMP(), UTC_TIMESTAMP())
             ON DUPLICATE KEY UPDATE
               user_id = COALESCE(VALUES(user_id), user_id),
               platform = VALUES(platform),
               app_version = VALUES(app_version),
               os_version = COALESCE(VALUES(os_version), os_version),
               device_model = COALESCE(VALUES(device_model), device_model),
               last_seen_at = UTC_TIMESTAMP()'
        );
        $upsert->execute([
            ':device_uuid' => $deviceUuid,
            ':user_id' => $authUserId,
            ':platform' => $platform,
            ':app_version' => $appVersion,
            ':os_version' => $osVersion,
            ':device_model' => $deviceModel,
        ]);

        $stmt = $pdo->prepare('SELECT id, user_id FROM devices WHERE device_uuid = :device_uuid LIMIT 1');
        $stmt->execute([':device_uuid' => $deviceUuid]);
        $device = $stmt->fetch();

        $deviceId = $device ? (int) $device['id'] : null;
        $linkedUserId = $authUserId ?? ($device && $device['user_id'] !== null ? (int) $device['user_id'] : null);

        $appConfig = estela_fetch_public_config($pdo);
        $subscription = estela_resolve_effective_subscription($pdo, $linkedUserId, $deviceId);
        $adsEnabled = estela_resolve_ads_enabled($subscription, $appConfig);

        $minVersion = (string) ($appConfig['min_app_version'] ?? '1.0.0');
        $forceUpdate = (bool) ($appConfig['force_update'] ?? false);
        $updateRequired = $forceUpdate && version_compare($appVersion, $minVersion, '<');

        estela_json_response([
            'ok' => true,
            'server_time_utc' => estela_utc_now_iso(),
            'device' => [
                'device_uuid' => $deviceUuid,
                'linked_user_id' => $linkedUserId,
            ],
            'subscription' => $subscription,
            'ads' => [
                'enabled' => $adsEnabled,
            ],
            'app_config' => $appConfig,
            'update_required' => $updateRequired,
        ]);
    }
}
