-- ============================================================================
-- REstelar · Migración idempotente de enriquecimiento de viajes (trip_sessions)
-- Agrega: navigation_app, route_stops (JSON array en TEXT) e incomplete_gps.
-- Compatible con MySQL 8 y MariaDB 10.4+ (phpMyAdmin en Hostinger).
-- ============================================================================

SET @db := DATABASE();

SET @sql := IF(
  (SELECT COUNT(*) FROM INFORMATION_SCHEMA.COLUMNS
   WHERE TABLE_SCHEMA = @db AND TABLE_NAME = 'trip_sessions' AND COLUMN_NAME = 'navigation_app') = 0,
  "ALTER TABLE trip_sessions ADD COLUMN navigation_app VARCHAR(32) NOT NULL DEFAULT 'none' AFTER mode",
  'SELECT 1'
);
PREPARE stmt FROM @sql;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;

SET @sql := IF(
  (SELECT COUNT(*) FROM INFORMATION_SCHEMA.COLUMNS
   WHERE TABLE_SCHEMA = @db AND TABLE_NAME = 'trip_sessions' AND COLUMN_NAME = 'route_stops') = 0,
  'ALTER TABLE trip_sessions ADD COLUMN route_stops TEXT NULL AFTER notes',
  'SELECT 1'
);
PREPARE stmt FROM @sql;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;

SET @sql := IF(
  (SELECT COUNT(*) FROM INFORMATION_SCHEMA.COLUMNS
   WHERE TABLE_SCHEMA = @db AND TABLE_NAME = 'trip_sessions' AND COLUMN_NAME = 'incomplete_gps') = 0,
  'ALTER TABLE trip_sessions ADD COLUMN incomplete_gps TINYINT(1) NOT NULL DEFAULT 0 AFTER point_count',
  'SELECT 1'
);
PREPARE stmt FROM @sql;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;
