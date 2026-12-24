-- ============================================================================
-- ESTELA / RoadCompanion Blue — Migración Ranking Comunitario v2
-- Compatible con MySQL 8.0+ y MariaDB 10.4+ (phpMyAdmin ready, 100% idempotente)
-- ============================================================================
-- Qué hace esta migración:
--   1. Crea la tabla `rider_ranking_profiles` para almacenar el resumen
--      agregado por piloto/dispositivo (local-first por `device_id`, con
--      `user_id` nullable listo para futura asociación a Google Sign-In).
--   2. Agrega índices compuestos para consultas rápidas de ranking por:
--      - `total_km DESC` (global, departamento, municipio)
--      - `longest_trip_km DESC` (global, departamento, municipio)
--      - `period_month` + `month_km DESC` (mensual global, departamento, municipio)
-- ============================================================================

SET NAMES utf8mb4;
SET time_zone = '+00:00';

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
