<?php

final class CotizacionAreaAccess
{
    public static function allowedTypeIds(PDO $pdo, int $idPersona): ?array
    {
        if (Auth::isSuperAdmin($idPersona)) {
            return null;
        }

        self::ensureTable($pdo);

        $stmt = $pdo->prepare(
            'SELECT id_tipo FROM dbo.cotizacion_usuario_area WHERE id_persona = ? ORDER BY id_tipo'
        );
        $stmt->bindValue(1, $idPersona, PDO::PARAM_INT);
        $stmt->execute();
        $ids = array_map('intval', $stmt->fetchAll(PDO::FETCH_COLUMN));
        if ($ids) {
            return $ids;
        }

        $defaults = $pdo->query(
            "SELECT id_tipo
             FROM dbo.cotizacion_tipo_catalogo
             WHERE activo = 1 AND codigo IN (N'VENTAS', N'SOPORTE')
             ORDER BY id_tipo"
        );
        return array_map('intval', $defaults->fetchAll(PDO::FETCH_COLUMN));
    }

    public static function requireType(PDO $pdo, int $idPersona, int $idTipo): void
    {
        $allowed = self::allowedTypeIds($pdo, $idPersona);
        if ($allowed !== null && !in_array($idTipo, $allowed, true)) {
            ApiResponse::error('forbidden_area', 'No tiene acceso a esta área de cotizaciones.', 403);
        }
    }

    public static function requireQuote(PDO $pdo, int $idPersona, int $idCotizacion): void
    {
        if (Auth::isSuperAdmin($idPersona)) {
            return;
        }

        $stmt = $pdo->prepare(
            'SELECT id_tipo FROM dbo.cotizacion WHERE id_cotizacion = ?'
        );
        $stmt->bindValue(1, $idCotizacion, PDO::PARAM_INT);
        $stmt->execute();
        $idTipo = $stmt->fetchColumn();
        if ($idTipo === false) {
            ApiResponse::error('not_found', 'Cotización no encontrada', 404);
        }

        $allowed = self::allowedTypeIds($pdo, $idPersona);
        if ($idTipo === null && $allowed !== null && count($allowed) > 1) {
            return;
        }
        if ($allowed !== null && !in_array((int)$idTipo, $allowed, true)) {
            ApiResponse::error('forbidden_area', 'No tiene acceso a esta cotización.', 403);
        }
    }

    public static function configuredCodes(PDO $pdo, int $idPersona): array
    {
        self::ensureTable($pdo);
        $stmt = $pdo->prepare(
            "SELECT tc.codigo
             FROM dbo.cotizacion_usuario_area ua
             INNER JOIN dbo.cotizacion_tipo_catalogo tc ON tc.id_tipo = ua.id_tipo
             WHERE ua.id_persona = ? AND tc.activo = 1
             ORDER BY tc.id_tipo"
        );
        $stmt->bindValue(1, $idPersona, PDO::PARAM_INT);
        $stmt->execute();
        $codes = $stmt->fetchAll(PDO::FETCH_COLUMN);
        if ($codes) {
            return $codes;
        }

        $defaults = $pdo->query(
            "SELECT codigo FROM dbo.cotizacion_tipo_catalogo
             WHERE activo = 1 AND codigo IN (N'VENTAS', N'SOPORTE')
             ORDER BY id_tipo"
        );
        return $defaults->fetchAll(PDO::FETCH_COLUMN);
    }

    public static function saveForUser(PDO $pdo, int $idPersona, array $codes, int $assignedBy): void
    {
        self::ensureTable($pdo);
        $codes = array_values(array_unique(array_map(
            static function ($code) {
                return strtoupper(trim((string)$code));
            },
            $codes
        )));
        if (!$codes || array_diff($codes, ['VENTAS', 'SOPORTE'])) {
            ApiResponse::validationError([
                'areas_cotizacion' => 'Seleccione Ventas, Soporte o ambas áreas.'
            ]);
        }

        $placeholders = implode(',', array_fill(0, count($codes), '?'));
        $typeStmt = $pdo->prepare(
            "SELECT id_tipo FROM dbo.cotizacion_tipo_catalogo
             WHERE activo = 1 AND codigo IN ($placeholders)"
        );
        foreach ($codes as $index => $code) {
            $typeStmt->bindValue($index + 1, $code, PDO::PARAM_STR);
        }
        $typeStmt->execute();
        $typeIds = array_map('intval', $typeStmt->fetchAll(PDO::FETCH_COLUMN));
        if (count($typeIds) !== count($codes)) {
            ApiResponse::error('area_catalog_unavailable', 'No están configuradas las áreas Ventas y Soporte.', 503);
        }

        $ownsTransaction = !$pdo->inTransaction();
        if ($ownsTransaction) {
            $pdo->beginTransaction();
        }
        try {
            $delete = $pdo->prepare('DELETE FROM dbo.cotizacion_usuario_area WHERE id_persona = ?');
            $delete->bindValue(1, $idPersona, PDO::PARAM_INT);
            $delete->execute();

            $insert = $pdo->prepare(
                'INSERT INTO dbo.cotizacion_usuario_area
                    (id_persona, id_tipo, id_usuario_asignacion, fecha_asignacion)
                 VALUES (?, ?, ?, SYSDATETIME())'
            );
            foreach ($typeIds as $idTipo) {
                $insert->bindValue(1, $idPersona, PDO::PARAM_INT);
                $insert->bindValue(2, $idTipo, PDO::PARAM_INT);
                $insert->bindValue(3, $assignedBy, PDO::PARAM_INT);
                $insert->execute();
            }
            if ($ownsTransaction) {
                $pdo->commit();
            }
        } catch (Throwable $e) {
            if ($ownsTransaction && $pdo->inTransaction()) {
                $pdo->rollBack();
            }
            throw $e;
        }
    }

    private static function ensureTable(PDO $pdo): void
    {
        $tableExists = $pdo->query(
            "SELECT CASE WHEN OBJECT_ID(N'dbo.cotizacion_usuario_area', N'U') IS NULL THEN 0 ELSE 1 END"
        );
        if ((int)$tableExists->fetchColumn() !== 1) {
            ApiResponse::error(
                'migration_required',
                'Ejecute scripts_sql/cotizaciones/18_cotizaciones_por_empresa_y_area.sql para configurar los accesos por área.',
                503
            );
        }
    }
}
