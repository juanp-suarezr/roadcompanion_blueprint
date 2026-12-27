-- ============================================================================
-- REstelar Beta Gate — Control de expiración y Kill Switch (MySQL / MariaDB)
-- Importar directamente en phpMyAdmin de Hostinger.
-- ============================================================================

CREATE TABLE IF NOT EXISTS `restelar_beta_config` (
  `id` INT NOT NULL DEFAULT 1,
  `beta_active` TINYINT(1) NOT NULL DEFAULT 1,
  `min_version_code` INT NOT NULL DEFAULT 1,
  `expiration_date` DATETIME NOT NULL,
  `message` VARCHAR(255) NOT NULL,
  `action_url` VARCHAR(255) DEFAULT NULL,
  `updated_at` TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (`id`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Registro inicial (idempotente: no sobrescribe cambios si ya existe id = 1)
INSERT INTO `restelar_beta_config` (
  `id`,
  `beta_active`,
  `min_version_code`,
  `expiration_date`,
  `message`,
  `action_url`
) VALUES (
  1,
  1,
  1,
  '2027-02-28 23:59:59',
  '¡Gracias por rodar con nosotros en la Beta de REstelar! Esta versión de prueba ha finalizado. Descarga la nueva versión oficial para continuar.',
  'https://restelar.glbmultienvios.com'
)
ON DUPLICATE KEY UPDATE
  `id` = `id`;
