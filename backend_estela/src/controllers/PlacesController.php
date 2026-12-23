<?php
declare(strict_types=1);

final class PlacesController
{
    private const VALID_CATEGORIES = [
        // Categorías del Directorio Motero (Entremoteros)
        'taller',
        'repuestos',
        'lubricantes',
        'lavadero',
        'app_servicios',
        'hotel',
        'restaurante',
        'grua',
        // Categorías extendidas v2
        'workshop',
        'cafe',
        'club',
        're_dealer',
        'tire_shop',
        'gas_station',
        'viewpoint',
        'lodging',
        'other',
    ];

    /**
     * GET /api/places
     *
     * Soporta dos modos:
     * 1. Directorio por filtros (`city`, `category`, `q`, `only_verified`, `only_re`) SIN exigir `lat`/`lng`.
     * 2. Búsqueda por cercanía cuando se envían `lat` y `lng` (más `radius_km` opcional).
     */
    public static function nearby(): never
    {
        $hasLat = isset($_GET['lat']) && trim((string) $_GET['lat']) !== '';
        $hasLng = isset($_GET['lng']) && trim((string) $_GET['lng']) !== '';

        if ($hasLat !== $hasLng) {
            estela_error_response(
                'VALIDATION_ERROR',
                'Debes enviar tanto lat como lng para filtrar por cercanía, o omitir ambos para consultar el directorio.',
                400
            );
        }

        $lat = null;
        $lng = null;
        $radiusKm = null;

        if ($hasLat && $hasLng) {
            if (!is_numeric($_GET['lat']) || !is_numeric($_GET['lng'])) {
                estela_error_response('VALIDATION_ERROR', 'Los parámetros lat y lng deben ser numéricos.', 400);
            }
            $lat = (float) $_GET['lat'];
            $lng = (float) $_GET['lng'];
            if ($lat < -90.0 || $lat > 90.0 || $lng < -180.0 || $lng > 180.0) {
                estela_error_response('VALIDATION_ERROR', 'Coordenadas lat/lng fuera de rango válido.', 400);
            }
            $radiusKm = isset($_GET['radius_km']) && is_numeric($_GET['radius_km'])
                ? (float) $_GET['radius_km']
                : 25.0;
            $radiusKm = max(1.0, min(200.0, $radiusKm));
        }

        $city = isset($_GET['city']) ? trim((string) $_GET['city']) : '';
        $departmentCode = isset($_GET['department_code']) ? trim((string) $_GET['department_code']) : '';
        $municipalityCode = isset($_GET['municipality_code']) ? trim((string) $_GET['municipality_code']) : '';
        $category = isset($_GET['category']) ? strtolower(trim((string) $_GET['category'])) : '';
        $searchQ = isset($_GET['q']) ? trim((string) $_GET['q']) : '';

        if ($departmentCode !== '' && preg_match('/^[0-9]{2}$/', $departmentCode) !== 1) {
            estela_error_response('VALIDATION_ERROR', 'department_code debe tener 2 dígitos DIVIPOLA.', 400);
        }
        if ($municipalityCode !== '' && preg_match('/^[0-9]{5}$/', $municipalityCode) !== 1) {
            estela_error_response('VALIDATION_ERROR', 'municipality_code debe tener 5 dígitos DIVIPOLA.', 400);
        }

        if ($category !== '' && !in_array($category, self::VALID_CATEGORIES, true)) {
            estela_error_response(
                'VALIDATION_ERROR',
                'Categoría inválida. Valores permitidos: ' . implode(', ', self::VALID_CATEGORIES),
                400
            );
        }

        $onlyVerified = isset($_GET['only_verified']) && in_array((string) $_GET['only_verified'], ['1', 'true'], true);
        $onlyRe = isset($_GET['only_re']) && in_array((string) $_GET['only_re'], ['1', 'true'], true);
        $limit = isset($_GET['limit']) && is_numeric($_GET['limit']) ? (int) $_GET['limit'] : 100;
        $limit = max(1, min(200, $limit));

        $where = ["status = 'active'"];
        $params = [];

        if ($city !== '') {
            $where[] = 'LOWER(city) LIKE :city';
            $params[':city'] = '%' . mb_strtolower($city, 'UTF-8') . '%';
        }
        if ($departmentCode !== '') {
            $where[] = 'department_code = :department_code';
            $params[':department_code'] = $departmentCode;
        }
        if ($municipalityCode !== '') {
            $where[] = 'municipality_code = :municipality_code';
            $params[':municipality_code'] = $municipalityCode;
        }
        if ($category !== '') {
            $where[] = 'category = :category';
            $params[':category'] = $category;
        }
        if ($searchQ !== '') {
            $like = '%' . mb_strtolower($searchQ, 'UTF-8') . '%';
            $where[] = '(LOWER(name) LIKE :q_name OR LOWER(COALESCE(description, \'\')) LIKE :q_desc OR LOWER(COALESCE(city, \'\')) LIKE :q_city OR LOWER(COALESCE(department, \'\')) LIKE :q_dept OR LOWER(COALESCE(address, \'\')) LIKE :q_addr)';
            $params[':q_name'] = $like;
            $params[':q_desc'] = $like;
            $params[':q_city'] = $like;
            $params[':q_dept'] = $like;
            $params[':q_addr'] = $like;
        }
        if ($onlyVerified) {
            $where[] = 'is_verified_ally = 1';
        }
        if ($onlyRe) {
            $where[] = 'is_royal_enfield_specialist = 1';
        }

        $pdo = estela_db();

        if ($lat !== null && $lng !== null && $radiusKm !== null) {
            $latDelta = $radiusKm / 111.045;
            $cosLat = max(0.01, cos(deg2rad($lat)));
            $lngDelta = $radiusKm / (111.045 * $cosLat);

            $where[] = 'latitude IS NOT NULL';
            $where[] = 'longitude IS NOT NULL';
            $where[] = 'latitude BETWEEN :min_lat AND :max_lat';
            $where[] = 'longitude BETWEEN :min_lng AND :max_lng';

            $params[':lat_a'] = $lat;
            $params[':lat_b'] = $lat;
            $params[':lng_a'] = $lng;
            $params[':min_lat'] = $lat - $latDelta;
            $params[':max_lat'] = $lat + $latDelta;
            $params[':min_lng'] = $lng - $lngDelta;
            $params[':max_lng'] = $lng + $lngDelta;
            $params[':radius_km'] = $radiusKm;

            $sql = sprintf(
                "SELECT
                    id, slug, name, category, description, address, city, department, department_code, municipality_code, country_code,
                    latitude, longitude, phone, whatsapp, website_url, instagram_handle, opening_hours,
                    is_royal_enfield_specialist, is_verified_ally, ally_tier, benefit_summary,
                    rating_avg, rating_count,
                    (6371 * ACOS(
                        LEAST(1.0, GREATEST(-1.0,
                            COS(RADIANS(:lat_a)) * COS(RADIANS(latitude)) *
                            COS(RADIANS(longitude) - RADIANS(:lng_a)) +
                            SIN(RADIANS(:lat_b)) * SIN(RADIANS(latitude))
                        ))
                    )) AS distance_km
                 FROM places
                 WHERE %s
                 HAVING distance_km <= :radius_km
                 ORDER BY is_verified_ally DESC, distance_km ASC
                 LIMIT %d",
                implode(' AND ', $where),
                $limit
            );
        } else {
            $sql = sprintf(
                "SELECT
                    id, slug, name, category, description, address, city, department, department_code, municipality_code, country_code,
                    latitude, longitude, phone, whatsapp, website_url, instagram_handle, opening_hours,
                    is_royal_enfield_specialist, is_verified_ally, ally_tier, benefit_summary,
                    rating_avg, rating_count,
                    NULL AS distance_km
                 FROM places
                 WHERE %s
                 ORDER BY is_verified_ally DESC, is_royal_enfield_specialist DESC, city ASC, name ASC
                 LIMIT %d",
                implode(' AND ', $where),
                $limit
            );
        }

        $stmt = $pdo->prepare($sql);
        $stmt->execute($params);

        $places = array_map(static fn(array $r): array => [
            'id' => (int) $r['id'],
            'slug' => $r['slug'],
            'name' => $r['name'],
            'category' => $r['category'],
            'description' => $r['description'],
            'address' => $r['address'],
            'city' => $r['city'],
            'department' => $r['department'],
            'department_code' => $r['department_code'],
            'municipality_code' => $r['municipality_code'],
            'country_code' => $r['country_code'],
            'latitude' => $r['latitude'] !== null ? (float) $r['latitude'] : null,
            'longitude' => $r['longitude'] !== null ? (float) $r['longitude'] : null,
            'distance_km' => $r['distance_km'] !== null ? round((float) $r['distance_km'], 2) : null,
            'phone' => $r['phone'],
            'whatsapp' => $r['whatsapp'],
            'website_url' => $r['website_url'],
            'instagram_handle' => $r['instagram_handle'],
            'opening_hours' => $r['opening_hours'],
            'is_royal_enfield_specialist' => (bool) $r['is_royal_enfield_specialist'],
            'is_verified_ally' => (bool) $r['is_verified_ally'],
            'ally_tier' => $r['ally_tier'],
            'benefit_summary' => $r['benefit_summary'],
            'rating_avg' => (float) $r['rating_avg'],
            'rating_count' => (int) $r['rating_count'],
        ], $stmt->fetchAll());

        // Lista de ciudades activas para poblar filtros dinámicos en la app
        $citiesStmt = $pdo->query(
            "SELECT DISTINCT city FROM places WHERE status = 'active' AND city IS NOT NULL AND city <> '' ORDER BY city ASC"
        );
        $cities = array_values(array_map('strval', $citiesStmt->fetchAll(PDO::FETCH_COLUMN)));

        estela_json_response([
            'ok' => true,
            'query' => [
                'city' => $city !== '' ? $city : null,
                'department_code' => $departmentCode !== '' ? $departmentCode : null,
                'municipality_code' => $municipalityCode !== '' ? $municipalityCode : null,
                'category' => $category !== '' ? $category : null,
                'q' => $searchQ !== '' ? $searchQ : null,
                'lat' => $lat,
                'lng' => $lng,
                'radius_km' => $radiusKm,
            ],
            'count' => count($places),
            'cities' => $cities,
            'places' => $places,
        ]);
    }
}
