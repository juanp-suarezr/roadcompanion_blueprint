<?php
declare(strict_types=1);

final class DivipolaController
{
    /**
     * GET /api/divipola/departments
     * Soporta `?only_with_places=1` para retornar únicamente departamentos
     * que tengan al menos un negocio activo en `places`.
     */
    public static function departments(): never
    {
        $onlyWithPlaces = isset($_GET['only_with_places'])
            && in_array(strtolower(trim((string) $_GET['only_with_places'])), ['1', 'true'], true);

        $pdo = estela_db();

        if ($onlyWithPlaces) {
            $sql = "SELECT d.code, d.name, d.slug, COUNT(p.id) AS places_count
                    FROM departments d
                    INNER JOIN places p
                      ON p.department_code = d.code AND p.status = 'active'
                    GROUP BY d.code, d.name, d.slug
                    ORDER BY d.name ASC";
        } else {
            $sql = "SELECT d.code, d.name, d.slug,
                           (SELECT COUNT(*) FROM places p WHERE p.department_code = d.code AND p.status = 'active') AS places_count
                    FROM departments d
                    ORDER BY d.name ASC";
        }

        $stmt = $pdo->query($sql);
        $departments = array_map(static fn(array $r): array => [
            'code' => (string) $r['code'],
            'name' => (string) $r['name'],
            'slug' => (string) $r['slug'],
            'places_count' => (int) $r['places_count'],
        ], $stmt->fetchAll());

        estela_json_response([
            'ok' => true,
            'count' => count($departments),
            'only_with_places' => $onlyWithPlaces,
            'departments' => $departments,
        ]);
    }

    /**
     * GET /api/divipola/municipalities
     * Soporta `?department_code=XX` y `?only_with_places=1`.
     */
    public static function municipalities(): never
    {
        $departmentCode = isset($_GET['department_code'])
            ? trim((string) $_GET['department_code'])
            : '';
        $onlyWithPlaces = isset($_GET['only_with_places'])
            && in_array(strtolower(trim((string) $_GET['only_with_places'])), ['1', 'true'], true);

        if ($departmentCode !== '' && preg_match('/^[0-9]{2}$/', $departmentCode) !== 1) {
            estela_error_response(
                'VALIDATION_ERROR',
                'El parámetro department_code debe tener exactamente 2 dígitos DIVIPOLA (ej. 05).',
                400
            );
        }

        $pdo = estela_db();
        $params = [];
        $where = [];

        if ($departmentCode !== '') {
            $where[] = 'm.department_code = :department_code';
            $params[':department_code'] = $departmentCode;
        }

        if ($onlyWithPlaces) {
            $whereSql = $where !== [] ? 'WHERE ' . implode(' AND ', $where) : '';
            $sql = "SELECT m.code, m.department_code, m.name, m.slug, COUNT(p.id) AS places_count
                    FROM municipalities m
                    INNER JOIN places p
                      ON p.municipality_code = m.code AND p.status = 'active'
                    {$whereSql}
                    GROUP BY m.code, m.department_code, m.name, m.slug
                    ORDER BY m.name ASC";
        } else {
            $whereSql = $where !== [] ? 'WHERE ' . implode(' AND ', $where) : '';
            $sql = "SELECT m.code, m.department_code, m.name, m.slug,
                           (SELECT COUNT(*) FROM places p WHERE p.municipality_code = m.code AND p.status = 'active') AS places_count
                    FROM municipalities m
                    {$whereSql}
                    ORDER BY m.name ASC";
        }

        $stmt = $pdo->prepare($sql);
        $stmt->execute($params);

        $municipalities = array_map(static fn(array $r): array => [
            'code' => (string) $r['code'],
            'department_code' => (string) $r['department_code'],
            'name' => (string) $r['name'],
            'slug' => (string) $r['slug'],
            'places_count' => (int) $r['places_count'],
        ], $stmt->fetchAll());

        estela_json_response([
            'ok' => true,
            'count' => count($municipalities),
            'department_code' => $departmentCode !== '' ? $departmentCode : null,
            'only_with_places' => $onlyWithPlaces,
            'municipalities' => $municipalities,
        ]);
    }
}
