-- ============================================================================
-- ESTELA — Migración Idempotente: Catálogo `motorcycle_brands` + campos
-- `color` y `model_year` en `motorcycles`
-- Compatible con MySQL 8.0+ y MariaDB 10.4+ (listo para importar en phpMyAdmin)
-- ============================================================================

SET NAMES utf8mb4;
SET time_zone = "+00:00";

-- ----------------------------------------------------------------------------
-- 1. Tabla `motorcycle_brands` (catálogo compartido parametrizable)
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

-- ----------------------------------------------------------------------------
-- 2. Agregar columnas `color` y `model_year` en `motorcycles` solo si no existen
--    (100 % compatible e idempotente en MySQL 8.0 y MariaDB 10.4+)
-- ----------------------------------------------------------------------------
SET @has_color := (
  SELECT COUNT(*)
  FROM INFORMATION_SCHEMA.COLUMNS
  WHERE TABLE_SCHEMA = DATABASE()
    AND TABLE_NAME = 'motorcycles'
    AND COLUMN_NAME = 'color'
);
SET @sql_add_color := IF(
  @has_color = 0,
  'ALTER TABLE `motorcycles` ADD COLUMN `color` VARCHAR(60) NULL DEFAULT NULL AFTER `model_name`',
  'SELECT 1'
);
PREPARE stmt_add_color FROM @sql_add_color;
EXECUTE stmt_add_color;
DEALLOCATE PREPARE stmt_add_color;

SET @has_model_year := (
  SELECT COUNT(*)
  FROM INFORMATION_SCHEMA.COLUMNS
  WHERE TABLE_SCHEMA = DATABASE()
    AND TABLE_NAME = 'motorcycles'
    AND COLUMN_NAME = 'model_year'
);
SET @sql_add_model_year := IF(
  @has_model_year = 0,
  'ALTER TABLE `motorcycles` ADD COLUMN `model_year` SMALLINT UNSIGNED NULL DEFAULT NULL AFTER `color`',
  'SELECT 1'
);
PREPARE stmt_add_model_year FROM @sql_add_model_year;
EXECUTE stmt_add_model_year;
DEALLOCATE PREPARE stmt_add_model_year;

-- ----------------------------------------------------------------------------
-- 3. Seed inicial de marcas tradicionales (idempotente por `slug` único)
-- ----------------------------------------------------------------------------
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
