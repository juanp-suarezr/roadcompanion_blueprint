<?php
declare(strict_types=1);

final class BrandsController
{
    /**
     * GET /api/brands
     * Devuelve el catálogo ordenado de marcas de motocicleta.
     */
    public static function listAll(): never
    {
        $pdo = estela_db();
        $stmt = $pdo->query(
            'SELECT id, name, slug, is_verified
             FROM motorcycle_brands
             ORDER BY name ASC'
        );

        $brands = array_map(static fn(array $r): array => [
            'id' => (int) $r['id'],
            'name' => (string) $r['name'],
            'slug' => (string) $r['slug'],
            'is_verified' => (bool) $r['is_verified'],
        ], $stmt->fetchAll());

        estela_json_response([
            'ok' => true,
            'count' => count($brands),
            'brands' => $brands,
        ]);
    }

    /**
     * POST /api/brands
     * Recibe `{"name": "..."}`, normaliza (trim, capitalización limpia, slug único)
     * e inserta de forma idempotente para disponibilidad global en el catálogo.
     */
    public static function create(): never
    {
        $body = estela_read_json_body();
        $rawName = trim((string) ($body['name'] ?? ''));
        $collapsed = preg_replace('/\s+/u', ' ', $rawName) ?? '';
        $collapsed = trim($collapsed);

        if ($collapsed === '' || mb_strlen($collapsed, 'UTF-8') < 2 || mb_strlen($collapsed, 'UTF-8') > 80) {
            estela_error_response(
                'VALIDATION_ERROR',
                'El nombre de la marca debe tener entre 2 y 80 caracteres.',
                400
            );
        }

        $cleanName = self::normalizeBrandName($collapsed);
        $slug = self::slugify($cleanName);

        if ($slug === '') {
            estela_error_response(
                'VALIDATION_ERROR',
                'El nombre de la marca debe contener caracteres alfanuméricos válidos.',
                400
            );
        }

        $pdo = estela_db();

        $existingStmt = $pdo->prepare(
            'SELECT id, name, slug, is_verified FROM motorcycle_brands WHERE slug = :slug LIMIT 1'
        );
        $existingStmt->execute([':slug' => $slug]);
        $existing = $existingStmt->fetch();

        if ($existing) {
            estela_json_response([
                'ok' => true,
                'created' => false,
                'brand' => [
                    'id' => (int) $existing['id'],
                    'name' => (string) $existing['name'],
                    'slug' => (string) $existing['slug'],
                    'is_verified' => (bool) $existing['is_verified'],
                ],
            ], 200);
        }

        $insert = $pdo->prepare(
            'INSERT INTO motorcycle_brands (name, slug, is_verified)
             VALUES (:name, :slug, 0)
             ON DUPLICATE KEY UPDATE name = name'
        );
        $insert->execute([
            ':name' => $cleanName,
            ':slug' => $slug,
        ]);

        $existingStmt->execute([':slug' => $slug]);
        $saved = $existingStmt->fetch();

        estela_json_response([
            'ok' => true,
            'created' => true,
            'brand' => [
                'id' => (int) $saved['id'],
                'name' => (string) $saved['name'],
                'slug' => (string) $saved['slug'],
                'is_verified' => (bool) $saved['is_verified'],
            ],
        ], 201);
    }

    private static function normalizeBrandName(string $input): string
    {
        $words = explode(' ', $input);
        $normalized = [];

        foreach ($words as $word) {
            if ($word === '') {
                continue;
            }
            // Preservar siglas cortas en mayúsculas (KTM, BMW, TVS, AKT, CFMOTO)
            if (preg_match('/^[A-Z0-9]{2,6}$/', $word) === 1) {
                $normalized[] = $word;
                continue;
            }
            // Preservar capitalización de partes separadas por guion (Harley-Davidson)
            $hyphenParts = explode('-', $word);
            $fixedParts = array_map(static function (string $part): string {
                if ($part === '') {
                    return '';
                }
                if (preg_match('/^[A-Z0-9]{2,6}$/', $part) === 1) {
                    return $part;
                }
                $lower = mb_strtolower($part, 'UTF-8');
                $first = mb_strtoupper(mb_substr($lower, 0, 1, 'UTF-8'), 'UTF-8');
                return $first . mb_substr($lower, 1, null, 'UTF-8');
            }, $hyphenParts);

            $normalized[] = implode('-', $fixedParts);
        }

        return implode(' ', $normalized);
    }

    private static function slugify(string $name): string
    {
        $map = [
            'á' => 'a', 'é' => 'e', 'í' => 'i', 'ó' => 'o', 'ú' => 'u', 'ü' => 'u', 'ñ' => 'n',
            'Á' => 'a', 'É' => 'e', 'Í' => 'i', 'Ó' => 'o', 'Ú' => 'u', 'Ü' => 'u', 'Ñ' => 'n',
        ];
        $ascii = strtr($name, $map);
        $lower = strtolower($ascii);
        $slug = preg_replace('/[^a-z0-9]+/', '-', $lower) ?? '';
        return trim(substr($slug, 0, 96), '-');
    }
}
