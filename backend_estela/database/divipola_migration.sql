-- ============================================================================
-- ESTELA — Migración Idempotente DIVIPOLA Colombia (33 departamentos + municipios)
-- + columnas `department_code` y `municipality_code` en `places`
-- Compatible con MySQL 8.0+ y MariaDB 10.4+ (listo para importar en phpMyAdmin)
-- ============================================================================

SET NAMES utf8mb4;
SET time_zone = "+00:00";

-- ----------------------------------------------------------------------------
-- 1. Tabla `departments` (33 departamentos y Distrito Capital — DANE DIVIPOLA)
-- ----------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS `departments` (
  `code` CHAR(2) NOT NULL,
  `name` VARCHAR(100) NOT NULL,
  `slug` VARCHAR(100) NOT NULL,
  PRIMARY KEY (`code`),
  UNIQUE KEY `uq_departments_slug` (`slug`),
  KEY `idx_departments_name` (`name`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ----------------------------------------------------------------------------
-- 2. Tabla `municipalities` (municipios DIVIPOLA con FK a `departments`)
-- ----------------------------------------------------------------------------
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
-- 3. Seed de los 33 departamentos / distritos de Colombia (idempotente)
-- ----------------------------------------------------------------------------
INSERT INTO `departments` (`code`, `name`, `slug`) VALUES
  ('05', 'Antioquia', 'antioquia'),
  ('08', 'Atlántico', 'atlantico'),
  ('11', 'Bogotá, D.C.', 'bogota-dc'),
  ('13', 'Bolívar', 'bolivar'),
  ('15', 'Boyacá', 'boyaca'),
  ('17', 'Caldas', 'caldas'),
  ('18', 'Caquetá', 'caqueta'),
  ('19', 'Cauca', 'cauca'),
  ('20', 'Cesar', 'cesar'),
  ('23', 'Córdoba', 'cordoba'),
  ('25', 'Cundinamarca', 'cundinamarca'),
  ('27', 'Chocó', 'choco'),
  ('41', 'Huila', 'huila'),
  ('44', 'La Guajira', 'la-guajira'),
  ('47', 'Magdalena', 'magdalena'),
  ('50', 'Meta', 'meta'),
  ('52', 'Nariño', 'narino'),
  ('54', 'Norte de Santander', 'norte-de-santander'),
  ('63', 'Quindío', 'quindio'),
  ('66', 'Risaralda', 'risaralda'),
  ('68', 'Santander', 'santander'),
  ('70', 'Sucre', 'sucre'),
  ('73', 'Tolima', 'tolima'),
  ('76', 'Valle del Cauca', 'valle-del-cauca'),
  ('81', 'Arauca', 'arauca'),
  ('85', 'Casanare', 'casanare'),
  ('86', 'Putumayo', 'putumayo'),
  ('88', 'Archipiélago de San Andrés, Providencia y Santa Catalina', 'san-andres-y-providencia'),
  ('91', 'Amazonas', 'amazonas'),
  ('94', 'Guainía', 'guainia'),
  ('95', 'Guaviare', 'guaviare'),
  ('97', 'Vaupés', 'vaupes'),
  ('99', 'Vichada', 'vichada')
ON DUPLICATE KEY UPDATE
  `name` = VALUES(`name`),
  `slug` = VALUES(`slug`);

-- ----------------------------------------------------------------------------
-- 4. Seed de capitales, corredores moteros principales y municipios del directorio
-- ----------------------------------------------------------------------------
INSERT INTO `municipalities` (`code`, `department_code`, `name`, `slug`) VALUES
  -- Antioquia (05)
  ('05001', '05', 'Medellín', 'medellin'),
  ('05042', '05', 'Santa Fe de Antioquia', 'santa-fe-de-antioquia'),
  ('05088', '05', 'Bello', 'bello'),
  ('05266', '05', 'Envigado', 'envigado'),
  ('05321', '05', 'Guatapé', 'guatape'),
  ('05360', '05', 'Itagüí', 'itagui'),
  ('05364', '05', 'Jardín', 'jardin'),
  ('05368', '05', 'Jericó', 'jerico'),
  ('05615', '05', 'Rionegro', 'rionegro'),
  -- Atlántico (08)
  ('08001', '08', 'Barranquilla', 'barranquilla'),
  ('08758', '08', 'Soledad', 'soledad'),
  -- Bogotá, D.C. (11)
  ('11001', '11', 'Bogotá, D.C.', 'bogota-dc'),
  -- Bolívar (13)
  ('13001', '13', 'Cartagena de Indias', 'cartagena-de-indias'),
  ('13468', '13', 'Santa Cruz de Mompox', 'mompox'),
  -- Boyacá (15)
  ('15001', '15', 'Tunja', 'tunja'),
  ('15238', '15', 'Duitama', 'duitama'),
  ('15407', '15', 'Villa de Leyva', 'villa-de-leyva'),
  ('15516', '15', 'Paipa', 'paipa'),
  ('15759', '15', 'Sogamoso', 'sogamoso'),
  -- Caldas (17)
  ('17001', '17', 'Manizales', 'manizales'),
  ('17013', '17', 'Aguadas', 'aguadas'),
  ('17174', '17', 'Chinchiná', 'chinchina'),
  ('17380', '17', 'La Dorada', 'la-dorada'),
  ('17495', '17', 'Norcasia', 'norcasia'),
  ('17653', '17', 'Salamina', 'salamina'),
  ('17873', '17', 'Villamaría', 'villamaria'),
  -- Caquetá (18)
  ('18001', '18', 'Florencia', 'florencia'),
  -- Cauca (19)
  ('19001', '19', 'Popayán', 'popayan'),
  ('19698', '19', 'Santander de Quilichao', 'santander-de-quilichao'),
  -- Cesar (20)
  ('20001', '20', 'Valledupar', 'valledupar'),
  ('20011', '20', 'Aguachica', 'aguachica'),
  ('20710', '20', 'San Alberto', 'san-alberto'),
  -- Córdoba (23)
  ('23001', '23', 'Montería', 'monteria'),
  -- Cundinamarca (25)
  ('25175', '25', 'Chía', 'chia'),
  ('25290', '25', 'Fusagasugá', 'fusagasuga'),
  ('25307', '25', 'Girardot', 'girardot'),
  ('25326', '25', 'Guatavita', 'guatavita'),
  ('25402', '25', 'La Vega', 'la-vega'),
  ('25754', '25', 'Soacha', 'soacha'),
  ('25875', '25', 'Villeta', 'villeta'),
  ('25899', '25', 'Zipaquirá', 'zipaquira'),
  -- Chocó (27)
  ('27001', '27', 'Quibdó', 'quibdo'),
  -- Huila (41)
  ('41001', '41', 'Neiva', 'neiva'),
  ('41551', '41', 'Pitalito', 'pitalito'),
  ('41668', '41', 'San Agustín', 'san-agustin'),
  ('41872', '41', 'Villavieja', 'villavieja'),
  -- La Guajira (44)
  ('44001', '44', 'Riohacha', 'riohacha'),
  -- Magdalena (47)
  ('47001', '47', 'Santa Marta', 'santa-marta'),
  -- Meta (50)
  ('50001', '50', 'Villavicencio', 'villavicencio'),
  ('50006', '50', 'Acacías', 'acacias'),
  -- Nariño (52)
  ('52001', '52', 'Pasto', 'pasto'),
  ('52356', '52', 'Ipiales', 'ipiales'),
  ('52835', '52', 'San Andrés de Tumaco', 'tumaco'),
  -- Norte de Santander (54)
  ('54001', '54', 'Cúcuta', 'cucuta'),
  ('54498', '54', 'Ocaña', 'ocana'),
  ('54518', '54', 'Pamplona', 'pamplona'),
  -- Quindío (63)
  ('63001', '63', 'Armenia', 'armenia'),
  ('63130', '63', 'Calarcá', 'calarca'),
  ('63272', '63', 'Filandia', 'filandia'),
  ('63470', '63', 'Montenegro', 'montenegro'),
  ('63690', '63', 'Salento', 'salento'),
  -- Risaralda (66)
  ('66001', '66', 'Pereira', 'pereira'),
  ('66170', '66', 'Dosquebradas', 'dosquebradas'),
  ('66440', '66', 'Marsella', 'marsella'),
  ('66682', '66', 'Santa Rosa de Cabal', 'santa-rosa-de-cabal'),
  -- Santander (68)
  ('68001', '68', 'Bucaramanga', 'bucaramanga'),
  ('68079', '68', 'Barichara', 'barichara'),
  ('68081', '68', 'Barrancabermeja', 'barrancabermeja'),
  ('68276', '68', 'Floridablanca', 'floridablanca'),
  ('68679', '68', 'San Gil', 'san-gil'),
  ('68755', '68', 'Socorro', 'socorro'),
  -- Sucre (70)
  ('70001', '70', 'Sincelejo', 'sincelejo'),
  -- Tolima (73)
  ('73001', '73', 'Ibagué', 'ibague'),
  ('73349', '73', 'Honda', 'honda'),
  ('73443', '73', 'San Sebastián de Mariquita', 'mariquita'),
  ('73449', '73', 'Melgar', 'melgar'),
  ('73461', '73', 'Murillo', 'murillo'),
  -- Valle del Cauca (76)
  ('76001', '76', 'Cali', 'cali'),
  ('76109', '76', 'Buenaventura', 'buenaventura'),
  ('76111', '76', 'Guadalajara de Buga', 'buga'),
  ('76147', '76', 'Cartago', 'cartago'),
  ('76520', '76', 'Palmira', 'palmira'),
  ('76834', '76', 'Tuluá', 'tulua'),
  -- Arauca (81)
  ('81001', '81', 'Arauca', 'arauca'),
  -- Casanare (85)
  ('85001', '85', 'Yopal', 'yopal'),
  -- Putumayo (86)
  ('86001', '86', 'Mocoa', 'mocoa'),
  ('86568', '86', 'Puerto Asís', 'puerto-asis'),
  ('86749', '86', 'Sibundoy', 'sibundoy'),
  -- San Andrés (88)
  ('88001', '88', 'San Andrés', 'san-andres'),
  -- Amazonas (91)
  ('91001', '91', 'Leticia', 'leticia'),
  -- Guainía (94)
  ('94001', '94', 'Inírida', 'inirida'),
  -- Guaviare (95)
  ('95001', '95', 'San José del Guaviare', 'san-jose-del-guaviare'),
  -- Vaupés (97)
  ('97001', '97', 'Mitú', 'mitu'),
  -- Vichada (99)
  ('99001', '99', 'Puerto Carreño', 'puerto-carreno')
ON DUPLICATE KEY UPDATE
  `department_code` = VALUES(`department_code`),
  `name` = VALUES(`name`),
  `slug` = VALUES(`slug`);

-- ----------------------------------------------------------------------------
-- 5. Agregar `department_code` y `municipality_code` e índices en `places` (idempotente)
-- ----------------------------------------------------------------------------
SET @has_dept_code := (
  SELECT COUNT(*)
  FROM INFORMATION_SCHEMA.COLUMNS
  WHERE TABLE_SCHEMA = DATABASE()
    AND TABLE_NAME = 'places'
    AND COLUMN_NAME = 'department_code'
);
SET @sql_add_dept_code := IF(
  @has_dept_code = 0,
  'ALTER TABLE `places` ADD COLUMN `department_code` CHAR(2) NULL DEFAULT NULL AFTER `department`',
  'SELECT 1'
);
PREPARE stmt_add_dept_code FROM @sql_add_dept_code;
EXECUTE stmt_add_dept_code;
DEALLOCATE PREPARE stmt_add_dept_code;

SET @has_muni_code := (
  SELECT COUNT(*)
  FROM INFORMATION_SCHEMA.COLUMNS
  WHERE TABLE_SCHEMA = DATABASE()
    AND TABLE_NAME = 'places'
    AND COLUMN_NAME = 'municipality_code'
);
SET @sql_add_muni_code := IF(
  @has_muni_code = 0,
  'ALTER TABLE `places` ADD COLUMN `municipality_code` CHAR(5) NULL DEFAULT NULL AFTER `department_code`',
  'SELECT 1'
);
PREPARE stmt_add_muni_code FROM @sql_add_muni_code;
EXECUTE stmt_add_muni_code;
DEALLOCATE PREPARE stmt_add_muni_code;

SET @has_idx_dept := (
  SELECT COUNT(*)
  FROM INFORMATION_SCHEMA.STATISTICS
  WHERE TABLE_SCHEMA = DATABASE()
    AND TABLE_NAME = 'places'
    AND INDEX_NAME = 'idx_places_department_code'
);
SET @sql_idx_dept := IF(
  @has_idx_dept = 0,
  'ALTER TABLE `places` ADD INDEX `idx_places_department_code` (`department_code`)',
  'SELECT 1'
);
PREPARE stmt_idx_dept FROM @sql_idx_dept;
EXECUTE stmt_idx_dept;
DEALLOCATE PREPARE stmt_idx_dept;

SET @has_idx_muni := (
  SELECT COUNT(*)
  FROM INFORMATION_SCHEMA.STATISTICS
  WHERE TABLE_SCHEMA = DATABASE()
    AND TABLE_NAME = 'places'
    AND INDEX_NAME = 'idx_places_municipality_code'
);
SET @sql_idx_muni := IF(
  @has_idx_muni = 0,
  'ALTER TABLE `places` ADD INDEX `idx_places_municipality_code` (`municipality_code`)',
  'SELECT 1'
);
PREPARE stmt_idx_muni FROM @sql_idx_muni;
EXECUTE stmt_idx_muni;
DEALLOCATE PREPARE stmt_idx_muni;

-- ----------------------------------------------------------------------------
-- 6. Asignar códigos DIVIPOLA exactos a los 21 negocios existentes en `places`
-- ----------------------------------------------------------------------------
UPDATE `places` SET `department_code` = '05', `municipality_code` = '05001', `department` = 'Antioquia', `city` = 'Medellín'
WHERE `slug` IN ('nitro-motos-la-46-medellin', 'sebas-repair-taller-medellin', 'paisa-oil-medellin', 'wraptor-medellin', 'garage-bike-medellin');

UPDATE `places` SET `department_code` = '11', `municipality_code` = '11001', `department` = 'Bogotá, D.C.', `city` = 'Bogotá, D.C.'
WHERE `slug` IN ('anana-bikers-bogota', 'lunatik-bikes-bogota', 'the-bullet-house-bogota');

UPDATE `places` SET `department_code` = '63', `municipality_code` = '63001', `department` = 'Quindío', `city` = 'Armenia'
WHERE `slug` = 'partes-royal-armenia';

UPDATE `places` SET `department_code` = '73', `municipality_code` = '73001', `department` = 'Tolima', `city` = 'Ibagué'
WHERE `slug` = 'taller-carlos-ibague';

UPDATE `places` SET `department_code` = '86', `municipality_code` = '86001', `department` = 'Putumayo', `city` = 'Mocoa'
WHERE `slug` IN ('area-59-mocoa', 'hotel-marli-plaza-mocoa');

UPDATE `places` SET `department_code` = '66', `municipality_code` = '66682', `department` = 'Risaralda', `city` = 'Santa Rosa de Cabal'
WHERE `slug` = 'cst-1980-santa-rosa-de-cabal';

UPDATE `places` SET `department_code` = '17', `municipality_code` = '17001', `department` = 'Caldas', `city` = 'Manizales'
WHERE `slug` = 'taller-mt-manizales';

UPDATE `places` SET `department_code` = '52', `municipality_code` = '52001', `department` = 'Nariño', `city` = 'Pasto'
WHERE `slug` IN ('moto-andina-pasto', 'motosprobike-pasto', 'hotel-buenaventura-pasto');

UPDATE `places` SET `department_code` = '76', `municipality_code` = '76001', `department` = 'Valle del Cauca', `city` = 'Cali'
WHERE `slug` = 'rodar-libre-cali-nacional';

UPDATE `places` SET `department_code` = '20', `municipality_code` = '20710', `department` = 'Cesar', `city` = 'San Alberto'
WHERE `slug` IN ('hotel-hacienda-victoria-san-alberto', 'los-reyes-parrilla-san-alberto');

UPDATE `places` SET `department_code` = '15', `municipality_code` = '15407', `department` = 'Boyacá', `city` = 'Villa de Leyva'
WHERE `slug` = 'hotel-las-palmas-villa-de-leyva';
