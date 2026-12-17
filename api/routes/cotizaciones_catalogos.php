<?php
/**
 * api/routes/cotizaciones_catalogos.php
 *
 * Catálogos del módulo de Cotizaciones.
 *
 * Endpoints:
 *   GET    /cotizaciones_catalogos                    Todos los catálogos en un solo request
 *   GET    /cotizaciones_catalogos/tipos              Tipos de cotización
 *   GET    /cotizaciones_catalogos/zonas             Zonas de pricing
 *   GET    /cotizaciones_catalogos/formas_pago       Formas de pago
 *   GET    /cotizaciones_catalogos/garantias        Garantías
 *   GET    /cotizaciones_catalogos/plazos            Plazos de entrega
 *   GET    /cotizaciones_catalogos/valideces        Valideces
 *   GET    /cotizaciones_catalogos/cuentas           Cuentas bancarias (por emisora si ?id_emisora=)
 *   GET    /cotizaciones_catalogos/productos         Productos del catálogo
 *
 * SPs usados:
 *   - sp_cotizacion_catalogos_listar (devuelve 8 result sets)
 *   - sp_cotizacion_producto_listar
 */

Auth::requirePermission('COTIZACIONES', 'ver');

$method = $_SERVER['REQUEST_METHOD'];
$id     = $segments[1] ?? null;   // tipo de catálogo
$action = $segments[2] ?? null;   // id del registro para PATCH/DELETE
$userId = (int)($user['id_persona'] ?? 0);

if ($id === 'tipos') {
    ApiResponse::error('catalogo_removed', 'El tipo de cotización fue retirado; administre los tipos de productos y servicios.', 404);
}

$pdo = Database::connection();

if ($id === null || $id === 'tipos_producto') {
    $tableExists = $pdo->query(
        "SELECT CASE WHEN OBJECT_ID(N'dbo.cotizacion_producto_tipo_catalogo', N'U') IS NULL THEN 0 ELSE 1 END"
    )->fetchColumn();
    if ((int)$tableExists !== 1) {
        ApiResponse::error(
            'migration_required',
            'Falta el catálogo de tipos de producto/servicio. Ejecute scripts_sql/v8/11_cotizaciones_codigos_y_catalogo_tipos.sql.',
            503
        );
    }
}

if (in_array($id, ['tipos', 'tipos_producto'], true) && $method === 'GET') {
    $incluirInactivos = !empty($_GET['incluir_inactivos']);
    if ($incluirInactivos) Auth::requirePermission('COTIZACIONES', 'modificar');

    try {
        if ($id === 'tipos') {
            $sql = 'SELECT id_tipo, codigo, nombre, titulo_documento, prefijo_codigo,
                           descripcion, orden, activo, codigo_por_empresa
                    FROM dbo.cotizacion_tipo_catalogo';
            if (!$incluirInactivos) $sql .= ' WHERE activo = 1';
            $sql .= ' ORDER BY orden, nombre';
        } else {
            $sql = 'SELECT codigo, nombre, orden, activo
                    FROM dbo.cotizacion_producto_tipo_catalogo';
            if (!$incluirInactivos) $sql .= ' WHERE activo = 1';
            $sql .= ' ORDER BY orden, nombre';
        }
        $rows = $pdo->query($sql)->fetchAll();
        if ($id === 'tipos') {
            $allowedTypeIds = CotizacionAreaAccess::allowedTypeIds($pdo, (int)($user['id_persona'] ?? 0));
            if ($allowedTypeIds !== null) {
                $rows = array_values(array_filter($rows, static function ($row) use ($allowedTypeIds) {
                    return in_array((int)$row['id_tipo'], $allowedTypeIds, true);
                }));
            }
        }
        ApiResponse::success($rows, 200);
    } catch (Throwable $e) {
        ApiResponse::error('catalogo_failed', $e->getMessage(), 500);
    }
}

if (in_array($id, ['tipos', 'tipos_producto'], true) && $method !== 'GET') {
    if (!in_array($method, ['POST', 'PATCH', 'DELETE'], true)) {
        ApiResponse::error('method_not_allowed', 'Método no permitido para este catálogo', 405);
    }
    Auth::requirePermission('COTIZACIONES', 'modificar');

    $body = json_decode(file_get_contents('php://input'), true) ?: [];
    $esTipoCotizacion = $id === 'tipos';

    if ($method === 'POST') {
        if ($esTipoCotizacion) {
            foreach (['codigo', 'nombre', 'titulo_documento', 'prefijo_codigo'] as $key) {
                if (empty($body[$key])) ApiResponse::validationError([$key => 'Requerido']);
            }
            $codigo = strtoupper(trim((string)$body['codigo']));
            $prefijo = strtoupper(trim((string)$body['prefijo_codigo']));
            if (mb_strlen(trim((string)$body['nombre'])) > 100 || mb_strlen(trim((string)$body['titulo_documento'])) > 200) {
                ApiResponse::validationError(['nombre' => 'El nombre o título supera el máximo permitido.']);
            }
            if (!preg_match('/^[A-Z0-9_-]{1,20}$/', $codigo) || !preg_match('/^[A-Z0-9_-]{1,10}$/', $prefijo)) {
                ApiResponse::validationError(['codigo' => 'El código admite hasta 20 caracteres y el prefijo hasta 10.']);
            }
            $duplicate = $pdo->prepare('SELECT COUNT(*) FROM dbo.cotizacion_tipo_catalogo WHERE codigo = ? OR prefijo_codigo = ?');
            $duplicate->execute([$codigo, $prefijo]);
            if ((int)$duplicate->fetchColumn() > 0) {
                ApiResponse::error('tipo_duplicado', 'Ya existe un tipo con ese código o prefijo.', 409);
            }
            $stmt = $pdo->prepare(
                'SET NOCOUNT ON;
                 INSERT INTO dbo.cotizacion_tipo_catalogo
                    (codigo, nombre, titulo_documento, prefijo_codigo, descripcion, orden, activo,
                     codigo_por_empresa, fecha_creacion, id_usuario_creacion)
                 VALUES (?, ?, ?, ?, ?, ?, 1, 1, SYSDATETIME(), ?);
                 SELECT CAST(SCOPE_IDENTITY() AS INT) AS id_tipo'
            );
            $stmt->execute([
                $codigo, trim($body['nombre']), trim($body['titulo_documento']), $prefijo,
                $body['descripcion'] ?? null, (int)($body['orden'] ?? 0), $userId
            ]);
            $row = $stmt->fetch();
            ApiResponse::success(['id_tipo' => (int)($row['id_tipo'] ?? 0)], 201, 'Tipo de cotización creado');
        }

        foreach (['codigo', 'nombre'] as $key) {
            if (empty($body[$key])) ApiResponse::validationError([$key => 'Requerido']);
        }
        $codigo = strtoupper(trim((string)$body['codigo']));
        if (!preg_match('/^[A-Z0-9_]{1,30}$/', $codigo)) {
            ApiResponse::validationError(['codigo' => 'Use hasta 30 letras, números o guiones bajos.']);
        }
        if (mb_strlen(trim((string)$body['nombre'])) > 120) {
            ApiResponse::validationError(['nombre' => 'El nombre no puede superar 120 caracteres.']);
        }
        $duplicate = $pdo->prepare('SELECT COUNT(*) FROM dbo.cotizacion_producto_tipo_catalogo WHERE codigo = ?');
        $duplicate->execute([$codigo]);
        if ((int)$duplicate->fetchColumn() > 0) {
            ApiResponse::error('tipo_duplicado', 'Ya existe ese tipo de producto/servicio.', 409);
        }
        $stmt = $pdo->prepare(
            'INSERT INTO dbo.cotizacion_producto_tipo_catalogo
                (codigo, nombre, orden, activo, fecha_creacion, id_usuario_creacion)
             VALUES (?, ?, ?, 1, SYSDATETIME(), ?)'
        );
        $stmt->execute([$codigo, trim($body['nombre']), (int)($body['orden'] ?? 0), $userId]);
        ApiResponse::success(['codigo' => $codigo], 201, 'Tipo de producto/servicio creado');
    }

    if ($esTipoCotizacion) {
        if (!is_numeric($action)) ApiResponse::validationError(['id_tipo' => 'Identificador inválido']);
        $idTipo = (int)$action;
        $typeExists = $pdo->prepare('SELECT COUNT(*) FROM dbo.cotizacion_tipo_catalogo WHERE id_tipo = ?');
        $typeExists->execute([$idTipo]);
        if ((int)$typeExists->fetchColumn() === 0) ApiResponse::error('not_found', 'Tipo de cotización no encontrado', 404);
        if ($method === 'DELETE') {
            $check = $pdo->prepare('SELECT COUNT(*) FROM dbo.cotizacion WHERE id_tipo = ?');
            $check->execute([$idTipo]);
            if ((int)$check->fetchColumn() > 0) {
                ApiResponse::error('tipo_en_uso', 'No se puede dar de baja un tipo que ya tiene cotizaciones.', 409);
            }
        }
        if ($method === 'DELETE') {
            $stmt = $pdo->prepare(
                'UPDATE dbo.cotizacion_tipo_catalogo
                 SET activo = 0, fecha_modificacion = SYSDATETIME(), id_usuario_modificacion = ?
                 WHERE id_tipo = ?'
            );
            $stmt->execute([$userId, $idTipo]);
            ApiResponse::success(['id_tipo' => $idTipo], 200, 'Tipo de cotización dado de baja');
        }

        foreach (['nombre', 'titulo_documento', 'prefijo_codigo'] as $key) {
            if (empty($body[$key])) ApiResponse::validationError([$key => 'Requerido']);
        }
        $prefijo = strtoupper(trim((string)$body['prefijo_codigo']));
        if (mb_strlen(trim((string)$body['nombre'])) > 100 || mb_strlen(trim((string)$body['titulo_documento'])) > 200) {
            ApiResponse::validationError(['nombre' => 'El nombre o título supera el máximo permitido.']);
        }
        if (!preg_match('/^[A-Z0-9_-]{1,10}$/', $prefijo)) {
            ApiResponse::validationError(['prefijo_codigo' => 'Use hasta 10 letras, números, guiones o guiones bajos.']);
        }
        $duplicate = $pdo->prepare('SELECT COUNT(*) FROM dbo.cotizacion_tipo_catalogo WHERE prefijo_codigo = ? AND id_tipo <> ?');
        $duplicate->execute([$prefijo, $idTipo]);
        if ((int)$duplicate->fetchColumn() > 0) {
            ApiResponse::error('prefijo_duplicado', 'Ya existe un tipo activo con ese prefijo.', 409);
        }
        $activo = !empty($body['activo']) ? 1 : 0;
        if (!$activo) {
            $check = $pdo->prepare('SELECT COUNT(*) FROM dbo.cotizacion WHERE id_tipo = ?');
            $check->execute([$idTipo]);
            if ((int)$check->fetchColumn() > 0) {
                ApiResponse::error('tipo_en_uso', 'No se puede dar de baja un tipo que ya tiene cotizaciones.', 409);
            }
        }
        $stmt = $pdo->prepare(
            'UPDATE dbo.cotizacion_tipo_catalogo
             SET nombre = ?, titulo_documento = ?, prefijo_codigo = ?, descripcion = ?,
                 orden = ?, activo = ?, fecha_modificacion = SYSDATETIME(), id_usuario_modificacion = ?
             WHERE id_tipo = ?'
        );
        $stmt->execute([
            trim($body['nombre']), trim($body['titulo_documento']), $prefijo,
            $body['descripcion'] ?? null, (int)($body['orden'] ?? 0),
            $activo, $userId, $idTipo
        ]);
        ApiResponse::success(['id_tipo' => $idTipo], 200, 'Tipo de cotización actualizado');
    }

    $codigo = strtoupper(trim((string)$action));
    if (!preg_match('/^[A-Z0-9_]{1,30}$/', $codigo)) {
        ApiResponse::validationError(['codigo' => 'Identificador inválido']);
    }
    if ($method === 'DELETE') {
        $used = $pdo->prepare('SELECT COUNT(*) FROM dbo.cotizacion_producto_catalogo WHERE id_tipo_producto = ? AND activo = 1');
        $used->execute([$codigo]);
        if ((int)$used->fetchColumn() > 0) {
            ApiResponse::error('tipo_en_uso', 'No se puede dar de baja un tipo que tiene productos activos.', 409);
        }
        $stmt = $pdo->prepare(
            'UPDATE dbo.cotizacion_producto_tipo_catalogo
             SET activo = 0, fecha_modificacion = SYSDATETIME(), id_usuario_modificacion = ?
             WHERE codigo = ?'
        );
        $stmt->execute([$userId, $codigo]);
        if ($stmt->rowCount() === 0) ApiResponse::error('not_found', 'Tipo de producto/servicio no encontrado', 404);
        ApiResponse::success(['codigo' => $codigo], 200, 'Tipo de producto/servicio dado de baja');
    }
    if (empty($body['nombre'])) ApiResponse::validationError(['nombre' => 'Requerido']);
    if (mb_strlen(trim((string)$body['nombre'])) > 120) {
        ApiResponse::validationError(['nombre' => 'El nombre no puede superar 120 caracteres.']);
    }
    $activo = !empty($body['activo']) ? 1 : 0;
    if (!$activo) {
        $used = $pdo->prepare('SELECT COUNT(*) FROM dbo.cotizacion_producto_catalogo WHERE id_tipo_producto = ? AND activo = 1');
        $used->execute([$codigo]);
        if ((int)$used->fetchColumn() > 0) {
            ApiResponse::error('tipo_en_uso', 'No se puede dar de baja un tipo que tiene productos activos.', 409);
        }
    }
    $stmt = $pdo->prepare(
        'UPDATE dbo.cotizacion_producto_tipo_catalogo
         SET nombre = ?, orden = ?, activo = ?, fecha_modificacion = SYSDATETIME(), id_usuario_modificacion = ?
         WHERE codigo = ?'
    );
    $stmt->execute([
        trim($body['nombre']), (int)($body['orden'] ?? 0),
        $activo, $userId, $codigo
    ]);
    if ($stmt->rowCount() === 0) ApiResponse::error('not_found', 'Tipo de producto/servicio no encontrado', 404);
    ApiResponse::success(['codigo' => $codigo], 200, 'Tipo de producto/servicio actualizado');
}

if ($method !== 'GET') {
    ApiResponse::error('method_not_allowed', 'Método no permitido', 405);
}

/* =====================================================================
 *  GET /cotizaciones_catalogos — Todos los catálogos vigentes
 * ===================================================================== */
if ($id === null) {
    try {
        $stmt = $pdo->prepare("EXEC dbo.sp_cotizacion_catalogos_listar");
        $stmt->execute();

        $stmt->nextRowset();
        $emisoras     = $stmt->fetchAll();
        $stmt->nextRowset();
        $zonas        = $stmt->fetchAll();
        $stmt->nextRowset();
        $formasPago   = $stmt->fetchAll();
        $stmt->nextRowset();
        $garantias    = $stmt->fetchAll();
        $stmt->nextRowset();
        $plazos       = $stmt->fetchAll();
        $stmt->nextRowset();
        $valideces    = $stmt->fetchAll();
        $stmt->nextRowset();
        $cuentas      = $stmt->fetchAll();
        $stmt->closeCursor();

        $tiposProducto = $pdo->query(
            'SELECT codigo, nombre, orden, activo
             FROM dbo.cotizacion_producto_tipo_catalogo
             WHERE activo = 1
             ORDER BY orden, nombre'
        )->fetchAll();
        $tipos = $pdo->query(
            "SELECT id_tipo, codigo, nombre, titulo_documento, prefijo_codigo
             FROM dbo.cotizacion_tipo_catalogo
             WHERE activo = 1 AND codigo IN (N'VENTAS', N'SOPORTE')
             ORDER BY orden, id_tipo"
        )->fetchAll();

        ApiResponse::success([

            'tipos_producto'=> $tiposProducto,
            'tipos'         => $tipos,
            'emisoras'      => $emisoras,
            'zonas'         => $zonas,
            'formas_pago'   => $formasPago,
            'garantias'     => $garantias,
            'plazos'        => $plazos,
            'valideces'     => $valideces,
            'cuentas'       => $cuentas,
        ], 200);
    } catch (Throwable $e) {
        ApiResponse::error('catalogos_failed', $e->getMessage(), 500);
    }
}

/* =====================================================================
 *  GET /cotizaciones_catalogos/productos — Listado de productos
 * ===================================================================== */
if ($id === 'productos') {
    try {
        $search = $_GET['search'] ?? null;
        $tipoProd = $_GET['id_tipo_producto'] ?? null;
        $incluirInactivos = !empty($_GET['incluir_inactivos']) ? 1 : 0;
        $limite = (int)($_GET['limite'] ?? 500);

        $stmt = $pdo->prepare(
            "EXEC dbo.sp_cotizacion_producto_listar
                @id_tipo_producto = ?, @search_term = ?,
                @incluir_inactivos = ?, @limite = ?"
        );
        $stmt->bindValue(1, $tipoProd, PDO::PARAM_STR);
        $stmt->bindValue(2, $search,   PDO::PARAM_STR);
        $stmt->bindValue(3, $incluirInactivos, PDO::PARAM_INT);
        $stmt->bindValue(4, $limite,   PDO::PARAM_INT);
        $stmt->execute();
        $rows = $stmt->fetchAll();

        ApiResponse::success($rows, 200);
    } catch (Throwable $e) {
        ApiResponse::error('productos_failed', $e->getMessage(), 500);
    }
}

/* =====================================================================
 *  GET /cotizaciones_catalogos/cuentas — Cuentas bancarias por emisora
 * ===================================================================== */
if ($id === 'cuentas') {
    try {
        $idEmisora = isset($_GET['id_emisora']) ? (int)$_GET['id_emisora'] : null;

        $sql = "SELECT id_cuenta, id_emisora, banco, numero_cuenta, cci,
                       moneda, titular, acepta_tarjeta, orden, activo,
                       CONVERT(VARCHAR(19), fecha_creacion, 120) AS fecha_creacion
                FROM dbo.cotizacion_cuenta_bancaria
                WHERE activo = 1";
        $params = [];
        if ($idEmisora !== null) {
            $sql .= " AND id_emisora = ?";
            $params[] = $idEmisora;
        }
        $sql .= " ORDER BY id_emisora, orden";

        $stmt = $pdo->prepare($sql);
        $stmt->execute($params);
        $rows = $stmt->fetchAll();

        ApiResponse::success($rows, 200);
    } catch (Throwable $e) {
        ApiResponse::error('cuentas_failed', $e->getMessage(), 500);
    }
}

/* =====================================================================
 *  GET /cotizaciones_catalogos/{tipo} — Catálogo individual
 * ===================================================================== */
$catalogosIndividuales = [
    'tipos'       => ['tabla' => 'dbo.cotizacion_tipo_catalogo',
                      'campos' => 'id_tipo, codigo, nombre, titulo_documento, prefijo_codigo, descripcion, orden, activo, codigo_por_empresa',
                      'orden'  => 'orden'],
    'zonas'       => ['tabla' => 'dbo.cotizacion_zona_pricing',
                      'campos' => 'id_zona, codigo, nombre, descripcion, orden, activo',
                      'orden'  => 'orden'],
    'formas_pago' => ['tabla' => 'dbo.cotizacion_forma_pago',
                      'campos' => 'id_forma_pago, descripcion, descuento_pct, orden, activo',
                      'orden'  => 'orden'],
    'garantias'   => ['tabla' => 'dbo.cotizacion_garantia',
                      'campos' => 'id_garantia, descripcion, orden, activo',
                      'orden'  => 'orden'],
    'plazos'      => ['tabla' => 'dbo.cotizacion_plazo_entrega',
                      'campos' => 'id_plazo, descripcion, orden, activo',
                      'orden'  => 'orden'],
    'valideces'   => ['tabla' => 'dbo.cotizacion_validez',
                      'campos' => 'id_validez, descripcion, dias, orden, activo',
                      'orden'  => 'orden'],
];

if (isset($catalogosIndividuales[$id])) {
    try {
        $cfg = $catalogosIndividuales[$id];
        $sql = "SELECT {$cfg['campos']},
                       CONVERT(VARCHAR(19), fecha_creacion, 120) AS fecha_creacion
                FROM {$cfg['tabla']}
                WHERE activo = 1
                ORDER BY {$cfg['orden']}";
        $stmt = $pdo->query($sql);
        $rows = $stmt->fetchAll();
        ApiResponse::success($rows, 200);
    } catch (Throwable $e) {
        ApiResponse::error('catalogo_failed', $e->getMessage(), 500);
    }
}

ApiResponse::error('not_found',
    "Catálogo no reconocido. Disponibles: tipos, zonas, formas_pago, garantias, plazos, valideces, cuentas, productos",
    404
);
