-- ============================================================================
-- REstellar — Migración Multi-Moto (Odómetro, Placa, SOAT, Alertas y Tanqueo Rápido)
-- Compatible con MySQL 8.0+ y MariaDB 10.4+ (phpMyAdmin ready, 100% idempotente)
-- ============================================================================
-- Qué asegura esta migración en Hostinger:
--   1. `motorcycles.odometer_km` para almacenar el odómetro vigente por moto.
--   2. `maintenance_reminders.purchase_date`, `plate_number` y `notes` para SOAT
--      editable por fecha de compra/vencimiento, placa y notas de cadena (500 km).
--   3. `fuel_logs.odometer_km` y `fuel_logs.volume_amount` con DEFAULT 0 para
--      aceptar tanqueadas rápidas de 2 campos (solo costo total y fecha).
-- ============================================================================

SET NAMES utf8mb4;
SET time_zone = '+00:00';

-- 1. motorcycles.odometer_km
SET @col_exists := (
  SELECT COUNT(*) FROM INFORMATION_SCHEMA.COLUMNS
  WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'motorcycles' AND COLUMN_NAME = 'odometer_km'
);
SET @ddl := IF(
  @col_exists = 0,
  'ALTER TABLE `motorcycles` ADD COLUMN `odometer_km` DECIMAL(10,2) NULL DEFAULT NULL AFTER `plate_number`',
  'SELECT 1'
);
PREPARE stmt FROM @ddl;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;

-- 2. maintenance_reminders.purchase_date
SET @col_exists := (
  SELECT COUNT(*) FROM INFORMATION_SCHEMA.COLUMNS
  WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'maintenance_reminders' AND COLUMN_NAME = 'purchase_date'
);
SET @ddl := IF(
  @col_exists = 0,
  'ALTER TABLE `maintenance_reminders` ADD COLUMN `purchase_date` DATETIME NULL DEFAULT NULL AFTER `recurring_interval_km`',
  'SELECT 1'
);
PREPARE stmt FROM @ddl;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;

-- 3. maintenance_reminders.plate_number
SET @col_exists := (
  SELECT COUNT(*) FROM INFORMATION_SCHEMA.COLUMNS
  WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'maintenance_reminders' AND COLUMN_NAME = 'plate_number'
);
SET @ddl := IF(
  @col_exists = 0,
  'ALTER TABLE `maintenance_reminders` ADD COLUMN `plate_number` VARCHAR(24) NULL DEFAULT NULL AFTER `next_due_date`',
  'SELECT 1'
);
PREPARE stmt FROM @ddl;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;

-- 4. maintenance_reminders.notes
SET @col_exists := (
  SELECT COUNT(*) FROM INFORMATION_SCHEMA.COLUMNS
  WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'maintenance_reminders' AND COLUMN_NAME = 'notes'
);
SET @ddl := IF(
  @col_exists = 0,
  'ALTER TABLE `maintenance_reminders` ADD COLUMN `notes` TEXT NULL DEFAULT NULL AFTER `plate_number`',
  'SELECT 1'
);
PREPARE stmt FROM @ddl;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;

-- 5. fuel_logs defaults para tanqueadas rápidas de 2 campos (odometer_km y volume_amount en 0)
ALTER TABLE `fuel_logs`
  MODIFY COLUMN `odometer_km` DECIMAL(10,2) NOT NULL DEFAULT 0.00,
  MODIFY COLUMN `volume_amount` DECIMAL(8,3) NOT NULL DEFAULT 0.000;
