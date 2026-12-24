-- ============================================================================
-- ESTELA / RoadCompanion Blue — Migración Sync & Auth (Google Sign-In + Nube)
-- Compatible con MySQL 8.0+ y MariaDB 10.4+ (phpMyAdmin ready, 100% idempotente)
-- ============================================================================
-- Qué asegura esta migración:
--   1. Columna `color` y `model_year` en `motorcycles` (para sync completo del garaje).
--   2. Columnas `title` y `notes` en `trip_sessions` (para sincronizar nombres y
--      notas de viajes de "Mis viajes" entre dispositivos).
-- ============================================================================

SET NAMES utf8mb4;
SET time_zone = '+00:00';

-- 1. motorcycles.color
SET @col_exists := (
  SELECT COUNT(*) FROM INFORMATION_SCHEMA.COLUMNS
  WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'motorcycles' AND COLUMN_NAME = 'color'
);
SET @ddl := IF(
  @col_exists = 0,
  'ALTER TABLE `motorcycles` ADD COLUMN `color` VARCHAR(60) NULL DEFAULT NULL AFTER `model_name`',
  'SELECT 1'
);
PREPARE stmt FROM @ddl;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;

-- 2. motorcycles.model_year
SET @col_exists := (
  SELECT COUNT(*) FROM INFORMATION_SCHEMA.COLUMNS
  WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'motorcycles' AND COLUMN_NAME = 'model_year'
);
SET @ddl := IF(
  @col_exists = 0,
  'ALTER TABLE `motorcycles` ADD COLUMN `model_year` SMALLINT UNSIGNED NULL DEFAULT NULL AFTER `color`',
  'SELECT 1'
);
PREPARE stmt FROM @ddl;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;

-- 3. trip_sessions.title
SET @col_exists := (
  SELECT COUNT(*) FROM INFORMATION_SCHEMA.COLUMNS
  WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'trip_sessions' AND COLUMN_NAME = 'title'
);
SET @ddl := IF(
  @col_exists = 0,
  'ALTER TABLE `trip_sessions` ADD COLUMN `title` VARCHAR(120) NULL DEFAULT NULL AFTER `odometer_end_km`',
  'SELECT 1'
);
PREPARE stmt FROM @ddl;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;

-- 4. trip_sessions.notes
SET @col_exists := (
  SELECT COUNT(*) FROM INFORMATION_SCHEMA.COLUMNS
  WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'trip_sessions' AND COLUMN_NAME = 'notes'
);
SET @ddl := IF(
  @col_exists = 0,
  'ALTER TABLE `trip_sessions` ADD COLUMN `notes` TEXT NULL DEFAULT NULL AFTER `title`',
  'SELECT 1'
);
PREPARE stmt FROM @ddl;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;
