<?php
/**
 * api/routes/auditoria_usuarios.php
 * ----------------------------------------------------------------------------
 * Endpoint para auditar acciones por usuario.
 *
 * GET /auditoria_usuarios
 *   Parámetros:
 *     ?id_usuario=1        Filtra por ID de usuario
 *     ?correo=admin@...    Filtra por correo
 *     ?modulo=COTIZACIONES Filtra por módulo
 *     ?fecha_desde=2026-01-01
 *     ?fecha_hasta=2026-12-31
 *     ?export=csv           Exporta a CSV
 *     ?export=xlsx          Exporta a XLSX (requiere PhpSpreadsheet)
 *     ?page=1&per_page=50   Paginación
 *
 * Devuelve lista de acciones del usuario con detalles.
 */

Auth::requirePermission('SEGURIDAD', 'ver');

$method = $_SERVER['REQUEST_METHOD'];
$id = $segments[1] ?? null;

if (!in_array($method, ['GET', 'DELETE'], true)) {
    ApiResponse::error('method_not_allowed', 'Método no permitido', 405);
}
if ($method === 'DELETE') {
    Auth::requirePermission('SEGURIDAD', 'eliminar');
}

try {
    $pdo = Database::connection();

    if ($method === 'DELETE') {
        $auditId = filter_var($id, FILTER_VALIDATE_INT, ['options' => ['min_range' => 1]]);
        if ($auditId === false) {
            ApiResponse::validationError(['id' => 'Indique un ID de auditoría válido.']);
        }

        $stmtDelete = $pdo->prepare('DELETE FROM dbo.auditoria_accion WHERE id_auditoria_accion = ?');
        $stmtDelete->execute([$auditId]);
        if ($stmtDelete->rowCount() === 0) {
            ApiResponse::error('not_found', 'El registro de auditoría no existe.', 404);
        }

        Audit::log(
            'SEGURIDAD',
            'ELIMINAR',
            'Eliminó un registro de auditoría por usuario',
            'auditoria_accion',
            (string)$auditId
        );
        ApiResponse::success(['id_auditoria_accion' => $auditId], 200, 'Registro de auditoría eliminado.');
    }

    $idUsuario    = !empty($_GET['id_usuario']) ? (int)$_GET['id_usuario'] : null;
    $correo       = !empty($_GET['correo']) ? $_GET['correo'] : null;
    $modulo       = !empty($_GET['modulo']) ? $_GET['modulo'] : null;
    $fechaDesde   = !empty($_GET['fecha_desde']) ? $_GET['fecha_desde'] : null;
    $fechaHasta   = !empty($_GET['fecha_hasta']) ? $_GET['fecha_hasta'] : null;
    $export       = !empty($_GET['export']) ? $_GET['export'] : null;
    $page         = max(1, (int)($_GET['page'] ?? 1));
    $perPage      = min(500, max(10, (int)($_GET['per_page'] ?? 50)));
    $offset       = ($page - 1) * $perPage;

    /* Construir WHERE */
    $where  = " WHERE 1=1 ";
    $params = [];

    if ($idUsuario) {
        $where .= " AND a.id_usuario = ? ";
        $params[] = $idUsuario;
    }
    if ($correo) {
        $where .= " AND a.correo_usuario LIKE ? ";
        $params[] = '%' . $correo . '%';
    }
    if ($modulo) {
        $where .= " AND a.modulo = ? ";
        $params[] = $modulo;
    }
    if ($fechaDesde) {
        $where .= " AND a.fecha_hora >= ? ";
        $params[] = $fechaDesde . ' 00:00:00';
    }
    if ($fechaHasta) {
        $where .= " AND a.fecha_hora <= ? ";
        $params[] = $fechaHasta . ' 23:59:59';
    }

    /* Total */
    $sqlCount = "SELECT COUNT(*) FROM dbo.auditoria_accion a " . $where;
    $stmtC = $pdo->prepare($sqlCount);
    foreach ($params as $i => $v) {
        $stmtC->bindValue($i + 1, $v, is_int($v) ? PDO::PARAM_INT : PDO::PARAM_STR);
    }
    $stmtC->execute();
    $total = (int)$stmtC->fetchColumn();

    /* Datos */
    $sqlData = "SELECT a.id_auditoria_accion, a.id_usuario, a.correo_usuario,
                       a.modulo, a.accion, a.descripcion, a.tabla_afectada,
                       a.pk_registro, a.ip_address, a.hostname, a.resultado,
                       CONVERT(VARCHAR(19), a.fecha_hora, 120) AS fecha_hora,
                       p.nombres + ' ' + p.apellido_paterno AS nombre_completo
                FROM dbo.auditoria_accion a
                LEFT JOIN dbo.persona p ON a.id_usuario = p.id_persona "
             . $where . " ORDER BY a.fecha_hora DESC";

    /* Si es exportación, traer todos los registros (hasta 5000) */
    if ($export) {
        $sqlData .= " OFFSET 0 ROWS FETCH NEXT 5000 ROWS ONLY";
    } else {
        $sqlData .= " OFFSET {$offset} ROWS FETCH NEXT {$perPage} ROWS ONLY";
    }

    $stmtD = $pdo->prepare($sqlData);
    foreach ($params as $i => $v) {
        $stmtD->bindValue($i + 1, $v, is_int($v) ? PDO::PARAM_INT : PDO::PARAM_STR);
    }
    $stmtD->execute();
    $rows = $stmtD->fetchAll();

    /* Exportación CSV */
    if ($export === 'csv') {
        header('Content-Type: text/csv; charset=utf-8');
        header('Content-Disposition: attachment; filename="auditoria_usuarios_' . date('Y-m-d') . '.csv"');
        echo "\xEF\xBB\xBF"; // BOM UTF-8
        $out = fopen('php://output', 'w');
        fputcsv($out, ['ID','Fecha','Usuario','Correo','Módulo','Acción','Descripción','Tabla','PK','IP','Host','Resultado']);
        foreach ($rows as $r) {
            fputcsv($out, [
                $r['id_auditoria_accion'],
                $r['fecha_hora'],
                $r['nombre_completo'] ?? '—',
                $r['correo_usuario'] ?? '—',
                $r['modulo'] ?? '',
                $r['accion'] ?? '',
                $r['descripcion'] ?? '',
                $r['tabla_afectada'] ?? '',
                $r['pk_registro'] ?? '',
                $r['ip_address'] ?? '',
                $r['hostname'] ?? '',
                $r['resultado'] ?? '',
            ]);
        }
        fclose($out);
        exit;
    }

    /* Exportación XLSX */
    if ($export === 'xlsx') {
        $autoload = __DIR__ . '/../../vendor/autoload.php';
        if (is_file($autoload)) {
            require_once $autoload;
        }
        if (!class_exists(\PhpOffice\PhpSpreadsheet\Spreadsheet::class)) {
            ApiResponse::error('xlsx_unavailable', 'La exportación XLSX requiere PhpSpreadsheet.', 503);
        }

        require_once __DIR__ . '/../../includes/ExcelBranding.php';
        $spreadsheet = new \PhpOffice\PhpSpreadsheet\Spreadsheet();
        $sheet = $spreadsheet->getActiveSheet();
        $sheet->setTitle('Auditoría');
        $logoPath = ExcelBranding::addDiconLogo($sheet);
        if ($logoPath === null) {
            ApiResponse::error(
                'dicon_logo_unavailable',
                'Configure un logo PNG, JPG o GIF para DICON antes de exportar.',
                503
            );
        }

        $headers = ['ID','Fecha','Usuario','Correo','Módulo','Acción','Descripción','Tabla','PK','IP','Host','Resultado'];
        $lastColumn = \PhpOffice\PhpSpreadsheet\Cell\Coordinate::stringFromColumnIndex(count($headers));
        $sheet->mergeCells("A3:{$lastColumn}3");
        $sheet->mergeCells("A4:{$lastColumn}4");
        $sheet->setCellValue('A3', 'Auditoría por usuario');
        $sheet->getStyle('A3')->getFont()->setBold(true)->setSize(16);
        $sheet->setCellValue('A4', 'Generado: ' . date('Y-m-d H:i:s'));
        $headerRow = 6;
        $sheet->fromArray($headers, null, 'A' . $headerRow);
        $lastRow = $headerRow + count($rows);
        $headerRange = "A{$headerRow}:{$lastColumn}{$headerRow}";
        $sheet->getStyle($headerRange)->getFont()->setBold(true)->getColor()->setARGB('FFFFFFFF');
        $sheet->getStyle($headerRange)->getFill()
            ->setFillType(\PhpOffice\PhpSpreadsheet\Style\Fill::FILL_SOLID)
            ->getStartColor()->setARGB('FF244653');
        $sheet->freezePane('A7');
        $sheet->setAutoFilter("A{$headerRow}:{$lastColumn}{$lastRow}");

        foreach ($rows as $rowIndex => $row) {
            $values = [
                $row['id_auditoria_accion'],
                $row['fecha_hora'],
                $row['nombre_completo'] ?? '—',
                $row['correo_usuario'] ?? '—',
                $row['modulo'] ?? '',
                $row['accion'] ?? '',
                $row['descripcion'] ?? '',
                $row['tabla_afectada'] ?? '',
                $row['pk_registro'] ?? '',
                $row['ip_address'] ?? '',
                $row['hostname'] ?? '',
                $row['resultado'] ?? '',
            ];
            foreach ($values as $columnIndex => $value) {
                $cellAddress = \PhpOffice\PhpSpreadsheet\Cell\Coordinate::stringFromColumnIndex($columnIndex + 1)
                    . ($headerRow + $rowIndex + 1);
                $sheet->getCell($cellAddress)->setValueExplicit(
                    (string)$value,
                    \PhpOffice\PhpSpreadsheet\Cell\DataType::TYPE_STRING
                );
            }
        }

        $temporaryXlsx = tempnam(sys_get_temp_dir(), 'auditoria_xlsx_');
        if ($temporaryXlsx === false) {
            ExcelBranding::removeTemporaryFile($logoPath);
            ApiResponse::error('xlsx_write_failed', 'No se pudo preparar el archivo XLSX.', 500);
        }
        try {
            (new \PhpOffice\PhpSpreadsheet\Writer\Xlsx($spreadsheet))->save($temporaryXlsx);
        } catch (Throwable $e) {
            ExcelBranding::removeTemporaryFile($temporaryXlsx);
            ExcelBranding::removeTemporaryFile($logoPath);
            throw $e;
        }

        header('Content-Type: application/vnd.openxmlformats-officedocument.spreadsheetml.sheet');
        header('Content-Disposition: attachment; filename="auditoria_usuarios_' . date('Y-m-d') . '.xlsx"');
        header('Cache-Control: no-store, max-age=0');
        header('Content-Length: ' . filesize($temporaryXlsx));
        readfile($temporaryXlsx);
        ExcelBranding::removeTemporaryFile($temporaryXlsx);
        ExcelBranding::removeTemporaryFile($logoPath);
        exit;
    }

    /* Lista de usuarios para el filtro */
    $stmtU = $pdo->query("SELECT DISTINCT a.id_usuario, a.correo_usuario,
                                 p.nombres + ' ' + p.apellido_paterno AS nombre
                          FROM dbo.auditoria_accion a
                          LEFT JOIN dbo.persona p ON a.id_usuario = p.id_persona
                          WHERE a.id_usuario IS NOT NULL
                          ORDER BY nombre");
    $usuarios = $stmtU->fetchAll();

    /* Lista de módulos para el filtro */
    $stmtM = $pdo->query("SELECT DISTINCT modulo FROM dbo.auditoria_accion WHERE modulo IS NOT NULL ORDER BY modulo");
    $modulos = $stmtM->fetchAll(PDO::FETCH_COLUMN, 0);

    ApiResponse::success([
        'rows'      => $rows,
        'page'      => $page,
        'per_page'  => $perPage,
        'total'     => $total,
        'pages'     => $total > 0 ? (int)ceil($total / $perPage) : 0,
        'usuarios'  => $usuarios,
        'modulos'   => $modulos,
    ], 200);

} catch (Throwable $e) {
    ApiResponse::error('auditoria_failed', $e->getMessage(), 500);
}
