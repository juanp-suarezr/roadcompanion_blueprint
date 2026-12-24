-- ============================================================================
-- ESTELA / REstelar — Esquema SQL Oficial (Local-First + Multi-Moto + Pro + v2)
-- Compatible con MySQL 8.0+ y MariaDB 10.4+ (listo para importar en phpMyAdmin)
-- Motor: InnoDB | Codificación: utf8mb4_unicode_ci | Zona horaria: UTC
-- ============================================================================

SET SQL_MODE = "NO_AUTO_VALUE_ON_ZERO";
SET time_zone = "+00:00";
SET NAMES utf8mb4;

-- ----------------------------------------------------------------------------
-- 1. USERS — Usuarios autenticados con Google (opcional en modo local-first)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS `users` (
  `id` BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  `google_uid` VARCHAR(128) NOT NULL COMMENT 'Claim sub del id_token de Google',
  `email` VARCHAR(191) NOT NULL,
  `display_name` VARCHAR(140) NULL DEFAULT NULL,
  `avatar_url` VARCHAR(512) NULL DEFAULT NULL,
  `locale` VARCHAR(16) NOT NULL DEFAULT 'es-CO',
  `last_login_at` DATETIME NULL DEFAULT NULL,
  `created_at` DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  `updated_at` DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (`id`),
  UNIQUE KEY `uq_users_google_uid` (`google_uid`),
  UNIQUE KEY `uq_users_email` (`email`),
  KEY `idx_users_last_login` (`last_login_at`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ----------------------------------------------------------------------------
-- 2. DEVICES — Dispositivos anónimos identificados por device_uuid
--    Permite operar sin login y vincularse luego a users.id al iniciar sesión.
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS `devices` (
  `id` BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  `device_uuid` VARCHAR(64) NOT NULL COMMENT 'UUID persistente generado en la instalación de la app',
  `user_id` BIGINT UNSIGNED NULL DEFAULT NULL,
  `platform` ENUM('android', 'ios') NOT NULL DEFAULT 'android',
  `app_version` VARCHAR(32) NOT NULL DEFAULT '1.0.0',
  `os_version` VARCHAR(64) NULL DEFAULT NULL,
  `device_model` VARCHAR(120) NULL DEFAULT NULL,
  `push_token` VARCHAR(255) NULL DEFAULT NULL,
  `first_seen_at` DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  `last_seen_at` DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  `created_at` DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  `updated_at` DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (`id`),
  UNIQUE KEY `uq_devices_device_uuid` (`device_uuid`),
  KEY `idx_devices_user_id` (`user_id`),
  KEY `idx_devices_last_seen` (`last_seen_at`),
  CONSTRAINT `fk_devices_user`
    FOREIGN KEY (`user_id`) REFERENCES `users` (`id`)
    ON DELETE SET NULL ON UPDATE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ----------------------------------------------------------------------------
-- 3. SUBSCRIPTIONS — Control de Estela Pro / Trial / Plus (usuario o dispositivo)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS `subscriptions` (
  `id` BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  `user_id` BIGINT UNSIGNED NULL DEFAULT NULL,
  `device_id` BIGINT UNSIGNED NULL DEFAULT NULL,
  `plan` ENUM('free', 'trial', 'pro', 'plus') NOT NULL DEFAULT 'free',
  `status` ENUM('active', 'expired', 'canceled', 'pending', 'revoked') NOT NULL DEFAULT 'active',
  `provider` ENUM('offline_trial', 'google_play', 'manual_grant', 'promo') NOT NULL DEFAULT 'offline_trial',
  `product_id` VARCHAR(96) NULL DEFAULT NULL COMMENT 'Ej. estela_pro_lifetime',
  `purchase_token` VARCHAR(255) NULL DEFAULT NULL COMMENT 'Token único de Google Play Billing',
  `trial_started_at` DATETIME NULL DEFAULT NULL,
  `trial_expires_at` DATETIME NULL DEFAULT NULL,
  `trial_trips_used` INT UNSIGNED NOT NULL DEFAULT 0,
  `trial_trips_limit` INT UNSIGNED NOT NULL DEFAULT 7,
  `starts_at` DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  `expires_at` DATETIME NULL DEFAULT NULL COMMENT 'NULL para compra vitalicia Estela Pro',
  `feature_overrides` JSON NULL DEFAULT NULL COMMENT 'Overrides opcionales por FeatureKey',
  `last_billing_sync_at` DATETIME NULL DEFAULT NULL,
  `created_at` DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  `updated_at` DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (`id`),
  UNIQUE KEY `uq_subscriptions_purchase_token` (`purchase_token`),
  KEY `idx_subscriptions_user_status` (`user_id`, `status`, `plan`),
  KEY `idx_subscriptions_device_status` (`device_id`, `status`, `plan`),
  KEY `idx_subscriptions_expires_at` (`expires_at`),
  CONSTRAINT `fk_subscriptions_user`
    FOREIGN KEY (`user_id`) REFERENCES `users` (`id`)
    ON DELETE CASCADE ON UPDATE CASCADE,
  CONSTRAINT `fk_subscriptions_device`
    FOREIGN KEY (`device_id`) REFERENCES `devices` (`id`)
    ON DELETE SET NULL ON UPDATE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ----------------------------------------------------------------------------
-- 4. APP_CONFIG — Flags remotos, anuncios y control de versión mínima
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS `app_config` (
  `config_key` VARCHAR(64) NOT NULL,
  `config_value` TEXT NOT NULL,
  `value_type` ENUM('bool', 'int', 'float', 'string', 'json') NOT NULL DEFAULT 'string',
  `description` VARCHAR(255) NULL DEFAULT NULL,
  `is_public` TINYINT(1) NOT NULL DEFAULT 1 COMMENT '1 = expuesto en /api/device/status',
  `updated_at` DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (`config_key`),
  KEY `idx_app_config_public` (`is_public`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ----------------------------------------------------------------------------
-- 5. MOTORCYCLES — Soporte multi-moto + vinculación opcional con Tripper Pod
--    paired_tripper_mac es único cuando no es NULL para diferenciar varias RE_DISP.
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS `motorcycles` (
  `id` BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  `local_uuid` VARCHAR(64) NOT NULL COMMENT 'Identificador idempotente generado en la app',
  `user_id` BIGINT UNSIGNED NULL DEFAULT NULL,
  `device_id` BIGINT UNSIGNED NULL DEFAULT NULL,
  `custom_name` VARCHAR(100) NOT NULL DEFAULT 'Mi Moto',
  `brand` VARCHAR(80) NOT NULL DEFAULT 'Royal Enfield',
  `brand_preset` ENUM('royal_enfield', 'other') NOT NULL DEFAULT 'royal_enfield',
  `model_name` VARCHAR(100) NOT NULL DEFAULT 'Meteor 350',
  `color` VARCHAR(60) NULL DEFAULT NULL,
  `model_year` SMALLINT UNSIGNED NULL DEFAULT NULL,
  `plate_number` VARCHAR(24) NULL DEFAULT NULL,
  `odometer_km` DECIMAL(10,2) NULL DEFAULT NULL,
  `tank_capacity_liters` DECIMAL(6,2) NOT NULL DEFAULT 15.00,
  `has_first_service` TINYINT(1) NOT NULL DEFAULT 1,
  `first_service_km` DECIMAL(10,2) NOT NULL DEFAULT 500.00,
  `recurring_service_interval_km` DECIMAL(10,2) NOT NULL DEFAULT 5000.00,
  `chain_interval_km` DECIMAL(10,2) NOT NULL DEFAULT 500.00,
  `paired_tripper_mac` VARCHAR(32) NULL DEFAULT NULL COMMENT 'MAC BLE única (AA:BB:CC:DD:EE:FF) para diferenciar varias RE_DISP',
  `paired_tripper_name` VARCHAR(64) NULL DEFAULT NULL COMMENT 'Ej. RE_DISP',
  `is_primary` TINYINT(1) NOT NULL DEFAULT 0,
  `deleted_at` DATETIME NULL DEFAULT NULL,
  `client_updated_at` DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  `created_at` DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  `updated_at` DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (`id`),
  UNIQUE KEY `uq_motorcycles_local_uuid` (`local_uuid`),
  UNIQUE KEY `uq_motorcycles_paired_tripper_mac` (`paired_tripper_mac`),
  KEY `idx_motorcycles_user_updated` (`user_id`, `updated_at`),
  KEY `idx_motorcycles_device_id` (`device_id`),
  KEY `idx_motorcycles_deleted_at` (`deleted_at`),
  CONSTRAINT `fk_motorcycles_user`
    FOREIGN KEY (`user_id`) REFERENCES `users` (`id`)
    ON DELETE CASCADE ON UPDATE CASCADE,
  CONSTRAINT `fk_motorcycles_device`
    FOREIGN KEY (`device_id`) REFERENCES `devices` (`id`)
    ON DELETE SET NULL ON UPDATE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ----------------------------------------------------------------------------
-- 6. ODOMETER_ANCHORS — Anclas de odómetro real desacopladas de tanqueadas
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS `odometer_anchors` (
  `id` BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  `local_uuid` VARCHAR(64) NOT NULL,
  `user_id` BIGINT UNSIGNED NULL DEFAULT NULL,
  `motorcycle_id` BIGINT UNSIGNED NOT NULL,
  `odometer_km` DECIMAL(10,2) NOT NULL,
  `source` ENUM('initial', 'manual_adjust', 'fuel_log') NOT NULL DEFAULT 'initial',
  `previous_estimated_km` DECIMAL(10,2) NULL DEFAULT NULL,
  `delta_km` DECIMAL(10,2) NULL DEFAULT NULL,
  `recorded_at` DATETIME NOT NULL,
  `deleted_at` DATETIME NULL DEFAULT NULL,
  `client_updated_at` DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  `created_at` DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  `updated_at` DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (`id`),
  UNIQUE KEY `uq_odometer_anchors_local_uuid` (`local_uuid`),
  KEY `idx_odometer_anchors_moto_time` (`motorcycle_id`, `recorded_at`),
  KEY `idx_odometer_anchors_user_updated` (`user_id`, `updated_at`),
  CONSTRAINT `fk_odometer_anchors_user`
    FOREIGN KEY (`user_id`) REFERENCES `users` (`id`)
    ON DELETE CASCADE ON UPDATE CASCADE,
  CONSTRAINT `fk_odometer_anchors_moto`
    FOREIGN KEY (`motorcycle_id`) REFERENCES `motorcycles` (`id`)
    ON DELETE CASCADE ON UPDATE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ----------------------------------------------------------------------------
-- 7. FUEL_LOGS — Registro histórico de tanqueadas de combustible
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS `fuel_logs` (
  `id` BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  `local_uuid` VARCHAR(64) NOT NULL,
  `user_id` BIGINT UNSIGNED NULL DEFAULT NULL,
  `motorcycle_id` BIGINT UNSIGNED NOT NULL,
  `logged_at` DATETIME NOT NULL,
  `odometer_km` DECIMAL(10,2) NOT NULL DEFAULT 0.00,
  `volume_amount` DECIMAL(8,3) NOT NULL DEFAULT 0.000,
  `volume_unit` ENUM('gal', 'L') NOT NULL DEFAULT 'gal',
  `total_cost` DECIMAL(12,2) NOT NULL DEFAULT 0.00,
  `currency` CHAR(3) NOT NULL DEFAULT 'COP',
  `is_full_tank` TINYINT(1) NOT NULL DEFAULT 1,
  `station_name` VARCHAR(120) NULL DEFAULT NULL,
  `notes` TEXT NULL DEFAULT NULL,
  `deleted_at` DATETIME NULL DEFAULT NULL,
  `client_updated_at` DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  `created_at` DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  `updated_at` DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (`id`),
  UNIQUE KEY `uq_fuel_logs_local_uuid` (`local_uuid`),
  KEY `idx_fuel_logs_moto_logged_at` (`motorcycle_id`, `logged_at`),
  KEY `idx_fuel_logs_user_updated` (`user_id`, `updated_at`),
  CONSTRAINT `fk_fuel_logs_user`
    FOREIGN KEY (`user_id`) REFERENCES `users` (`id`)
    ON DELETE CASCADE ON UPDATE CASCADE,
  CONSTRAINT `fk_fuel_logs_moto`
    FOREIGN KEY (`motorcycle_id`) REFERENCES `motorcycles` (`id`)
    ON DELETE CASCADE ON UPDATE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ----------------------------------------------------------------------------
-- 8. TRIP_SESSIONS — Tramos GPS registrados (Solo Tripper, Maps/Waze, Manual)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS `trip_sessions` (
  `id` BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  `local_uuid` VARCHAR(64) NOT NULL,
  `user_id` BIGINT UNSIGNED NULL DEFAULT NULL,
  `motorcycle_id` BIGINT UNSIGNED NOT NULL,
  `started_at` DATETIME NOT NULL,
  `ended_at` DATETIME NULL DEFAULT NULL,
  `distance_km` DECIMAL(10,3) NOT NULL DEFAULT 0.000,
  `duration_seconds` INT UNSIGNED NOT NULL DEFAULT 0,
  `mode` ENUM('free_ride', 'guided_bridge', 'internal_nav', 'manual_adjustment') NOT NULL DEFAULT 'free_ride',
  `had_external_navigation` TINYINT(1) NOT NULL DEFAULT 0,
  `point_count` INT UNSIGNED NOT NULL DEFAULT 0,
  `estimated_avg_speed_kmh` DECIMAL(6,2) NOT NULL DEFAULT 0.00,
  `odometer_start_km` DECIMAL(10,2) NULL DEFAULT NULL,
  `odometer_end_km` DECIMAL(10,2) NULL DEFAULT NULL,
  `title` VARCHAR(120) NULL DEFAULT NULL,
  `notes` TEXT NULL DEFAULT NULL,
  `deleted_at` DATETIME NULL DEFAULT NULL,
  `client_updated_at` DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  `created_at` DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  `updated_at` DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (`id`),
  UNIQUE KEY `uq_trip_sessions_local_uuid` (`local_uuid`),
  KEY `idx_trip_sessions_moto_started` (`motorcycle_id`, `started_at`),
  KEY `idx_trip_sessions_user_updated` (`user_id`, `updated_at`),
  CONSTRAINT `fk_trip_sessions_user`
    FOREIGN KEY (`user_id`) REFERENCES `users` (`id`)
    ON DELETE CASCADE ON UPDATE CASCADE,
  CONSTRAINT `fk_trip_sessions_moto`
    FOREIGN KEY (`motorcycle_id`) REFERENCES `motorcycles` (`id`)
    ON DELETE CASCADE ON UPDATE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ----------------------------------------------------------------------------
-- 9. MAINTENANCE_REMINDERS — Recordatorios por km y/o fecha (con salto 500->5000)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS `maintenance_reminders` (
  `id` BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  `local_uuid` VARCHAR(64) NOT NULL,
  `user_id` BIGINT UNSIGNED NULL DEFAULT NULL,
  `motorcycle_id` BIGINT UNSIGNED NOT NULL,
  `title` VARCHAR(120) NOT NULL,
  `category` ENUM('oil', 'service', 'chain', 'tires', 'docs', 'other') NOT NULL DEFAULT 'service',
  `trigger_type` ENUM('km', 'date', 'both') NOT NULL DEFAULT 'km',
  `last_service_km` DECIMAL(10,2) NULL DEFAULT NULL,
  `interval_km` DECIMAL(10,2) NULL DEFAULT NULL,
  `next_due_km` DECIMAL(10,2) NULL DEFAULT NULL,
  `next_override_due_km` DECIMAL(10,2) NULL DEFAULT NULL COMMENT 'Soporta salto 1a rev 500 km -> 5000 km',
  `recurring_interval_km` DECIMAL(10,2) NULL DEFAULT NULL,
  `purchase_date` DATETIME NULL DEFAULT NULL,
  `next_due_date` DATETIME NULL DEFAULT NULL,
  `plate_number` VARCHAR(24) NULL DEFAULT NULL,
  `notes` TEXT NULL DEFAULT NULL,
  `is_active` TINYINT(1) NOT NULL DEFAULT 1,
  `deleted_at` DATETIME NULL DEFAULT NULL,
  `client_updated_at` DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  `created_at` DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  `updated_at` DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (`id`),
  UNIQUE KEY `uq_maintenance_reminders_local_uuid` (`local_uuid`),
  KEY `idx_maintenance_moto_active` (`motorcycle_id`, `is_active`),
  KEY `idx_maintenance_user_updated` (`user_id`, `updated_at`),
  CONSTRAINT `fk_maintenance_reminders_user`
    FOREIGN KEY (`user_id`) REFERENCES `users` (`id`)
    ON DELETE CASCADE ON UPDATE CASCADE,
  CONSTRAINT `fk_maintenance_reminders_moto`
    FOREIGN KEY (`motorcycle_id`) REFERENCES `motorcycles` (`id`)
    ON DELETE CASCADE ON UPDATE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ----------------------------------------------------------------------------
-- 10. PLACES — Mapa comunitario de Aliados Estela v2
--     Talleres, cafés moteros, clubes, concesionarios RE, montallantas, etc.
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS `places` (
  `id` BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  `slug` VARCHAR(120) NULL DEFAULT NULL,
  `name` VARCHAR(140) NOT NULL,
  `category` ENUM(
    'taller',
    'repuestos',
    'lubricantes',
    'lavadero',
    'app_servicios',
    'hotel',
    'restaurante',
    'grua',
    'workshop',
    'cafe',
    'club',
    're_dealer',
    'tire_shop',
    'gas_station',
    'viewpoint',
    'lodging',
    'other'
  ) NOT NULL DEFAULT 'taller',
  `description` TEXT NULL DEFAULT NULL,
  `address` VARCHAR(255) NULL DEFAULT NULL,
  `city` VARCHAR(100) NULL DEFAULT NULL,
  `department` VARCHAR(100) NULL DEFAULT NULL,
  `department_code` CHAR(2) NULL DEFAULT NULL,
  `municipality_code` CHAR(5) NULL DEFAULT NULL,
  `country_code` CHAR(2) NOT NULL DEFAULT 'CO',
  `latitude` DECIMAL(10,7) NULL DEFAULT NULL,
  `longitude` DECIMAL(10,7) NULL DEFAULT NULL,
  `phone` VARCHAR(40) NULL DEFAULT NULL,
  `whatsapp` VARCHAR(40) NULL DEFAULT NULL,
  `website_url` VARCHAR(255) NULL DEFAULT NULL,
  `instagram_handle` VARCHAR(80) NULL DEFAULT NULL,
  `opening_hours` VARCHAR(180) NULL DEFAULT NULL,
  `is_royal_enfield_specialist` TINYINT(1) NOT NULL DEFAULT 0,
  `is_verified_ally` TINYINT(1) NOT NULL DEFAULT 0,
  `ally_tier` ENUM('community', 'verified', 'featured') NOT NULL DEFAULT 'community',
  `benefit_summary` VARCHAR(200) NULL DEFAULT NULL COMMENT 'Beneficio para usuarios Estela (ej. 10% en mano de obra)',
  `rating_avg` DECIMAL(3,2) NOT NULL DEFAULT 0.00,
  `rating_count` INT UNSIGNED NOT NULL DEFAULT 0,
  `status` ENUM('pending', 'active', 'inactive') NOT NULL DEFAULT 'active',
  `submitted_by_user_id` BIGINT UNSIGNED NULL DEFAULT NULL,
  `created_at` DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  `updated_at` DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (`id`),
  UNIQUE KEY `uq_places_slug` (`slug`),
  KEY `idx_places_lat_lng` (`latitude`, `longitude`),
  KEY `idx_places_category_status` (`category`, `status`),
  KEY `idx_places_city` (`city`),
  KEY `idx_places_department_code` (`department_code`),
  KEY `idx_places_municipality_code` (`municipality_code`),
  KEY `idx_places_ally` (`is_verified_ally`, `ally_tier`),
  CONSTRAINT `fk_places_submitted_by`
    FOREIGN KEY (`submitted_by_user_id`) REFERENCES `users` (`id`)
    ON DELETE SET NULL ON UPDATE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ----------------------------------------------------------------------------
-- 11. MOTORCYCLE_BRANDS — Catálogo parametrizable de marcas de motocicletas
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS `motorcycle_brands` (
  `id` BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  `name` VARCHAR(80) NOT NULL,
  `slug` VARCHAR(96) NOT NULL,
  `is_verified` TINYINT(1) NOT NULL DEFAULT 0,
  `created_at` DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (`id`),
  UNIQUE KEY `uq_motorcycle_brands_slug` (`slug`),
  KEY `idx_motorcycle_brands_name` (`name`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

INSERT INTO `motorcycle_brands` (`name`, `slug`, `is_verified`) VALUES
  ('Royal Enfield', 'royal-enfield', 1),
  ('Yamaha', 'yamaha', 1),
  ('Honda', 'honda', 1),
  ('Suzuki', 'suzuki', 1),
  ('Kawasaki', 'kawasaki', 1),
  ('KTM', 'ktm', 1),
  ('Auteco', 'auteco', 1),
  ('Bajaj', 'bajaj', 1),
  ('TVS', 'tvs', 1),
  ('AKT', 'akt', 1),
  ('Victory', 'victory', 1),
  ('Hero', 'hero', 1),
  ('Harley-Davidson', 'harley-davidson', 1),
  ('BMW Motorrad', 'bmw-motorrad', 1),
  ('Ducati', 'ducati', 1),
  ('Triumph', 'triumph', 1),
  ('Benelli', 'benelli', 1),
  ('CFMOTO', 'cfmoto', 1),
  ('Husqvarna', 'husqvarna', 1),
  ('Aprilia', 'aprilia', 1),
  ('Vespa', 'vespa', 1),
  ('Kymco', 'kymco', 1)
ON DUPLICATE KEY UPDATE
  `name` = VALUES(`name`),
  `is_verified` = GREATEST(`is_verified`, VALUES(`is_verified`));

-- ----------------------------------------------------------------------------
-- 12. DEPARTMENTS & MUNICIPALITIES — Catálogo DIVIPOLA Colombia (DANE)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS `departments` (
  `code` CHAR(2) NOT NULL,
  `name` VARCHAR(100) NOT NULL,
  `slug` VARCHAR(100) NOT NULL,
  PRIMARY KEY (`code`),
  UNIQUE KEY `uq_departments_slug` (`slug`),
  KEY `idx_departments_name` (`name`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS `municipalities` (
  `code` CHAR(5) NOT NULL,
  `department_code` CHAR(2) NOT NULL,
  `name` VARCHAR(120) NOT NULL,
  `slug` VARCHAR(120) NOT NULL,
  PRIMARY KEY (`code`),
  KEY `idx_municipalities_dept_name` (`department_code`, `name`),
  KEY `idx_municipalities_slug` (`slug`),
  CONSTRAINT `fk_municipalities_department`
    FOREIGN KEY (`department_code`) REFERENCES `departments` (`code`)
    ON DELETE RESTRICT ON UPDATE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ----------------------------------------------------------------------------
-- 13. RIDER_RANKING_PROFILES — Ranking comunitario v2 (por km, viaje y mes)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS `rider_ranking_profiles` (
  `id` BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  `device_id` VARCHAR(64) NOT NULL COMMENT 'UUID único por instalación (local-first)',
  `user_id` BIGINT UNSIGNED NULL DEFAULT NULL COMMENT 'Asociación futura a Google Sign-In (users.id)',
  `display_name` VARCHAR(80) NOT NULL,
  `department_code` CHAR(2) NULL DEFAULT NULL COMMENT 'Código DIVIPOLA departamento (ej. 05)',
  `municipality_code` CHAR(5) NULL DEFAULT NULL COMMENT 'Código DIVIPOLA municipio (ej. 05001)',
  `brand` VARCHAR(80) NULL DEFAULT NULL,
  `model_name` VARCHAR(80) NULL DEFAULT NULL,
  `total_km` DECIMAL(10,2) NOT NULL DEFAULT 0.00,
  `longest_trip_km` DECIMAL(10,2) NOT NULL DEFAULT 0.00,
  `total_trips` INT UNSIGNED NOT NULL DEFAULT 0,
  `month_km` DECIMAL(10,2) NOT NULL DEFAULT 0.00,
  `month_trips` INT UNSIGNED NOT NULL DEFAULT 0,
  `period_month` CHAR(7) NOT NULL COMMENT 'Periodo mensual YYYY-MM (ej. 2026-12)',
  `level_number` TINYINT UNSIGNED NOT NULL DEFAULT 1,
  `created_at` DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  `updated_at` DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (`id`),
  UNIQUE KEY `uq_ranking_device_id` (`device_id`),
  KEY `idx_ranking_user_id` (`user_id`),
  KEY `idx_ranking_total_km` (`total_km` DESC, `total_trips` DESC),
  KEY `idx_ranking_longest_trip` (`longest_trip_km` DESC, `total_km` DESC),
  KEY `idx_ranking_period_month_km` (`period_month`, `month_km` DESC),
  KEY `idx_ranking_dept_total` (`department_code`, `total_km` DESC),
  KEY `idx_ranking_dept_longest` (`department_code`, `longest_trip_km` DESC),
  KEY `idx_ranking_dept_period_month` (`department_code`, `period_month`, `month_km` DESC),
  KEY `idx_ranking_muni_total` (`municipality_code`, `total_km` DESC),
  KEY `idx_ranking_muni_longest` (`municipality_code`, `longest_trip_km` DESC),
  KEY `idx_ranking_muni_period_month` (`municipality_code`, `period_month`, `month_km` DESC),
  CONSTRAINT `fk_ranking_profiles_user`
    FOREIGN KEY (`user_id`) REFERENCES `users` (`id`)
    ON DELETE SET NULL ON UPDATE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ============================================================================
-- DATOS INICIALES (SEED) — app_config (idempotente)
-- ============================================================================
INSERT INTO `app_config` (`config_key`, `config_value`, `value_type`, `description`, `is_public`) VALUES
  ('ads_enabled_free', '1', 'bool', 'Habilita anuncios discretos para usuarios en plan Gratis (1=activo, 0=apagado)', 1),
  ('ads_enabled_pro', '0', 'bool', 'Anuncios para usuarios Trial/Pro/Plus (siempre 0)', 1),
  ('min_app_version', '1.0.0', 'string', 'Versión mínima soportada de la app móvil', 1),
  ('latest_app_version', '1.0.0', 'string', 'Última versión publicada en Google Play / Beta', 1),
  ('force_update', '0', 'bool', 'Si es 1 bloquea versiones inferiores a min_app_version', 1),
  ('beta_message', '', 'string', 'Aviso opcional remoto para mostrar en banner informativo de beta', 1),
  ('beta_banner_enabled', '0', 'bool', 'Activa o desactiva la visualización de beta_message en la app', 1),
  ('trial_days', '7', 'int', 'Duración por defecto del periodo de prueba gratuito en días', 1),
  ('trial_trips_limit', '7', 'int', 'Límite de viajes del periodo de prueba gratuito', 1),
  ('places_v2_enabled', '0', 'bool', 'Feature flag remoto para activar el mapa de Aliados Estela v2', 1)
ON DUPLICATE KEY UPDATE
  `description` = VALUES(`description`),
  `value_type` = VALUES(`value_type`),
  `is_public` = VALUES(`is_public`);
