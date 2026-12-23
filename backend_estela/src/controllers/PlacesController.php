<?php
declare(strict_types=1);

final class PlacesController
{
    private const VALID_CATEGORIES = [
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

    public static function nearby(): never
    {
        if (!isset($_GET['lat'], $_GET['lng']) || !is_numeric($_GET['lat']) || !is_numeric($_GET['lng'])) {
            estela_error_response(
                'VALIDATION_ERROR',
                'Los parámetros numéricos lat y lng son obligatorios.',
                400
            );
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

        $category = isset($_GET['category']) ? strtolower(trim((string) $_GET['category'])) : '';
        if ($category !== '' && !in_array($category, self::VALID_CATEGORIES, true)) {
            estela_error_response(
                'VALIDATION_ERROR',
                'Categoría inválida. Valores permitidos: ' . implode(', ', self::VALID_CATEGORIES),
                400
            );
        }

        $onlyVerified = isset($_GET['only_verified']) && in_array((string) $_GET['only_verified'], ['1', 'true'], true);
        $limit = isset($_GET['limit']) && is_numeric($_GET['limit']) ? (int) $_GET['limit'] : 50;
        $limit = max(1, min(100, $limit));

        // Bounding box aproximado para acelerar el índice (latitude, longitude)
        $latDelta = $radiusKm / 111.045;
        $cosLat = max(0.01, cos(deg2rad($lat)));
        $lngDelta = $radiusKm / (111.045 * $cosLat);

        $where = [
            "status = 'active'",
            'latitude BETWEEN :min_lat AND :max_lat',
            'longitude BETWEEN :min_lng AND :max_lng',
        ];
        $params = [
            ':lat_a' => $lat,
            ':lat_b' => $lat,
            ':lng_a' => $lng,
            ':min_lat' => $lat - $latDelta,
            ':max_lat' => $lat + $latDelta,
            ':min_lng' => $lng - $lngDelta,
            ':max_lng' => $lng + $lngDelta,
            ':radius_km' => $radiusKm,
        ];

        if ($category !== '') {
            $where[] = 'category = :category';
            $params[':category'] = $category;
        }
        if ($onlyVerified) {
            $where[] = 'is_verified_ally = 1';
        }

        $sql = sprintf(
            "SELECT
                id, slug, name, category, description, address, city, department, country_code,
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

        $pdo = estela_db();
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
            'country_code' => $r['country_code'],
            'latitude' => (float) $r['latitude'],
            'longitude' => (float) $r['longitude'],
            'distance_km' => round((float) $r['distance_km'], 2),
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

        estela_json_response([
            'ok' => true,
            'query' => [
                'lat' => $lat,
                'lng' => $lng,
                'radius_km' => $radiusKm,
                'category' => $category !== '' ? $category : null,
            ],
            'count' => count($places),
            'places' => $places,
        ]);
    }
}
