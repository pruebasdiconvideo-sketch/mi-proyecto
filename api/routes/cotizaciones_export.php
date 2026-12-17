<?php
/**
 * api/routes/cotizaciones_export.php
 *
 * Exportación directa (síncrona) del listado de cotizaciones.
 *
 * Endpoints:
 *   GET  /cotizaciones_export/csv            Exporta listado a CSV
 *   GET  /cotizaciones_export/xlsx           Exporta listado a XLSX real con logo DICON
 *   POST /cotizaciones_export                Crea job asíncrono (para listados grandes)
 *   GET  /cotizaciones_export/{id_cot}/pdf   Genera PDF de UNA cotización (HTML → impresión)
 *
 * NOTA: para exportaciones pesadas (>5000 filas), usa el job asíncrono
 *       que ya existe en /api/v1/exportaciones (worker en CLI).
 *
 * Filtros aceptados (query string):
 *   estado, id_empresa, id_usuario, id_vendedor,
 *   fecha_desde, fecha_hasta, search, anio
 */

Auth::requirePermission('COTIZACIONES', 'exportar');

$method = $_SERVER['REQUEST_METHOD'];
$id     = $segments[1] ?? null;
$action = $segments[2] ?? null;

/* =====================================================================
 *  GET /cotizaciones_export/{csv|xlsx|html} — Exportación sincrónica
 *
 *  Genera el archivo en memoria y lo envía al cliente directamente.
 *  Aprovecha sp_ticket_export para máxima velocidad en el motor SQL.
 * ===================================================================== */
if ($method === 'GET' && ($id === 'csv' || $id === 'xlsx' || $id === 'html')) {

    $formato = strtoupper($id);

    try {
        $pdo = Database::connection();
        $allowedTypeIds = CotizacionAreaAccess::allowedTypeIds($pdo, (int)($user['id_persona'] ?? 0));
        $stmt = $pdo->prepare(
            "EXEC dbo.sp_cotizacion_list_paged
                @estado = ?, @id_empresa = ?, @id_tipo = ?,
                @id_usuario_creador = ?, @id_vendedor = ?,
                @fecha_desde = ?, @fecha_hasta = ?,
                @search_term = ?, @incluir_eliminados = ?,
                @anio = ?, @page = 1, @per_page = 5000,
                @area_tipo_1 = ?, @area_tipo_2 = ?, @filtrar_areas = ?"
        );

        $incluirEliminados = (!empty($_GET['incluir_eliminados']) && Auth::hasPermission('COTIZACIONES', 'eliminar')) ? 1 : 0;

        $stmt->bindValue(1,  $_GET['estado']           ?? null, PDO::PARAM_STR);
        $stmt->bindValue(2,  isset($_GET['id_empresa']) ? (int)$_GET['id_empresa'] : null, PDO::PARAM_INT);
        $stmt->bindValue(3, null, PDO::PARAM_NULL);
        $stmt->bindValue(4,  isset($_GET['id_usuario']) ? (int)$_GET['id_usuario'] : null, PDO::PARAM_INT);
        $stmt->bindValue(5,  isset($_GET['id_vendedor'])? (int)$_GET['id_vendedor']: null, PDO::PARAM_INT);
        $stmt->bindValue(6,  $_GET['fecha_desde']      ?? null, PDO::PARAM_STR);
        $stmt->bindValue(7,  $_GET['fecha_hasta']      ?? null, PDO::PARAM_STR);
        $stmt->bindValue(8,  $_GET['search']           ?? null, PDO::PARAM_STR);
        $stmt->bindValue(9,  $incluirEliminados, PDO::PARAM_INT);
        $stmt->bindValue(10, isset($_GET['anio'])       ? (int)$_GET['anio']       : null, PDO::PARAM_INT);
        $areaIds = $allowedTypeIds === null
            ? [null, null]
            : array_pad(array_slice($allowedTypeIds, 0, 2), 2, 0);
        $stmt->bindValue(11, $areaIds[0], $areaIds[0] === null ? PDO::PARAM_NULL : PDO::PARAM_INT);
        $stmt->bindValue(12, $areaIds[1], PDO::PARAM_INT);
        $stmt->bindValue(13, $allowedTypeIds === null ? 0 : 1, PDO::PARAM_INT);
        $stmt->execute();
        $rows = $stmt->fetchAll();

        if (empty($rows)) {
            ApiResponse::error('no_data', 'No hay datos para exportar con los filtros indicados.', 404);
        }

        $fecha = date('Y-m-d_His');
        $nombreArchivo = "cotizaciones_{$fecha}";

        /* ---------- CSV ---------- */
        if ($formato === 'CSV') {
            // BOM UTF-8 para que Excel lo abra correctamente con acentos
            $out = "\xEF\xBB\xBF";
            $cols = ['ID','Codigo','Version','Estado','Fecha Creacion',
                     'Fecha Envio','Fecha Aprobacion','Titulo','Empresa',
                     'Total','Moneda','Vendedor','Creador','N° Comunicaciones'];
            $out .= implode(';', $cols) . "\r\n";
            foreach ($rows as $r) {
                $line = [
                    $r['id_cotizacion'],
                    $r['codigo'],
                    $r['version_numero'],
                    $r['estado'],
                    $r['fecha_creacion'],
                    $r['fecha_envio'] ?? '',
                    $r['fecha_aprobacion'] ?? '',
                    $r['titulo_documento'] ?? '',
                    $r['empresa_razon_social'] ?? '',
                    $r['total'] ?? 0,
                    $r['moneda'] ?? 'PEN',
                    $r['vendedor_nombre'] ?? '',
                    $r['creador_nombre'] ?? '',
                    $r['total_comunicaciones'] ?? 0,
                ];
                // Escapar comas/semicolon dentro de valores
                $line = array_map(function($v) {
                    $v = (string)$v;
                    if (strpos($v, ';') !== false || strpos($v, '"') !== false || strpos($v, "\n") !== false) {
                        return '"' . str_replace('"', '""', $v) . '"';
                    }
                    return $v;
                }, $line);
                $out .= implode(';', $line) . "\r\n";
            }

            header('Content-Type: text/csv; charset=utf-8');
            header('Content-Disposition: attachment; filename="' . $nombreArchivo . '.csv"');
            header('Content-Length: ' . strlen($out));
            header('Cache-Control: private, no-cache');
            http_response_code(200);
            echo $out;
            exit;
        }

        /* ---------- XLSX real ---------- */
        if ($formato === 'XLSX') {
            $autoload = dirname(__DIR__, 2) . '/vendor/autoload.php';
            if (is_file($autoload)) {
                require_once $autoload;
            }
            if (!class_exists(\PhpOffice\PhpSpreadsheet\Spreadsheet::class)) {
                ApiResponse::error('xlsx_unavailable', 'La exportación XLSX requiere PhpSpreadsheet.', 503);
            }

            require_once dirname(__DIR__, 2) . '/includes/ExcelBranding.php';
            $spreadsheet = new \PhpOffice\PhpSpreadsheet\Spreadsheet();
            $sheet = $spreadsheet->getActiveSheet();
            $sheet->setTitle('Cotizaciones');
            $logoPath = ExcelBranding::addDiconLogo($sheet);
            if ($logoPath === null) {
                ApiResponse::error(
                    'dicon_logo_unavailable',
                    'Configure un logo PNG, JPG o GIF para DICON antes de exportar.',
                    503
                );
            }

            $headers = [
                'id_cotizacion' => 'ID',
                'codigo' => 'Código',
                'version_numero' => 'Versión',
                'estado' => 'Estado',
                'fecha_creacion' => 'Fecha de creación',
                'fecha_envio' => 'Fecha de envío',
                'fecha_aprobacion' => 'Fecha de aprobación',
                'titulo_documento' => 'Título',
                'empresa_razon_social' => 'Empresa',
                'total' => 'Total',
                'moneda' => 'Moneda',
                'vendedor_nombre' => 'Vendedor',
                'creador_nombre' => 'Creador',
                'total_comunicaciones' => 'N° comunicaciones',
            ];
            $lastColumn = \PhpOffice\PhpSpreadsheet\Cell\Coordinate::stringFromColumnIndex(count($headers));
            $sheet->mergeCells("A3:{$lastColumn}3");
            $sheet->mergeCells("A4:{$lastColumn}4");
            $sheet->setCellValue('A3', 'Listado de cotizaciones');
            $sheet->getStyle('A3')->getFont()->setBold(true)->setSize(16);
            $filterSummary = 'Generado: ' . date('Y-m-d H:i:s');
            if (!empty($_GET['estado'])) $filterSummary .= ' | Estado: ' . $_GET['estado'];
            if (!empty($_GET['search'])) $filterSummary .= ' | Búsqueda: ' . $_GET['search'];
            if (!empty($_GET['anio'])) $filterSummary .= ' | Año: ' . (int)$_GET['anio'];
            if ($incluirEliminados) $filterSummary .= ' | Incluye cotizaciones de baja';
            $sheet->getCell('A4')->setValueExplicit(
                $filterSummary,
                \PhpOffice\PhpSpreadsheet\Cell\DataType::TYPE_STRING
            );

            $headerRow = 6;
            $sheet->fromArray(array_values($headers), null, 'A' . $headerRow);
            $lastRow = $headerRow + count($rows);
            $headerRange = "A{$headerRow}:{$lastColumn}{$headerRow}";
            $sheet->getStyle($headerRange)->getFont()->setBold(true)->getColor()->setARGB('FFFFFFFF');
            $sheet->getStyle($headerRange)->getFill()
                ->setFillType(\PhpOffice\PhpSpreadsheet\Style\Fill::FILL_SOLID)
                ->getStartColor()->setARGB('FF244653');
            $sheet->getRowDimension($headerRow)->setRowHeight(26);
            $sheet->freezePane('A7');
            $sheet->setAutoFilter("A{$headerRow}:{$lastColumn}{$lastRow}");

            foreach ($rows as $rowIndex => $row) {
                foreach (array_keys($headers) as $columnIndex => $field) {
                    $cellAddress = \PhpOffice\PhpSpreadsheet\Cell\Coordinate::stringFromColumnIndex($columnIndex + 1)
                        . ($headerRow + $rowIndex + 1);
                    $sheet->getCell($cellAddress)->setValueExplicit(
                        (string)($row[$field] ?? ''),
                        \PhpOffice\PhpSpreadsheet\Cell\DataType::TYPE_STRING
                    );
                }
            }

            $widths = [14, 24, 12, 22, 22, 22, 22, 40, 36, 18, 12, 30, 30, 20];
            foreach ($widths as $index => $width) {
                $column = \PhpOffice\PhpSpreadsheet\Cell\Coordinate::stringFromColumnIndex($index + 1);
                $sheet->getColumnDimension($column)->setWidth($width);
            }

            $temporaryXlsx = tempnam(sys_get_temp_dir(), 'cotizaciones_xlsx_');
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
            header('Content-Disposition: attachment; filename="' . $nombreArchivo . '.xlsx"');
            header('Cache-Control: no-store, max-age=0');
            header('Content-Length: ' . filesize($temporaryXlsx));
            readfile($temporaryXlsx);
            ExcelBranding::removeTemporaryFile($temporaryXlsx);
            ExcelBranding::removeTemporaryFile($logoPath);
            exit;
        }

        /* ---------- HTML (tabla para imprimir o abrir en Excel) ---------- */
        if ($formato === 'HTML') {
            $out = '<!DOCTYPE html><html lang="es"><head><meta charset="UTF-8">';
            $out .= '<title>Exportación de Cotizaciones</title>';
            $out .= '<style>
                body { font-family: "Segoe UI", Arial, sans-serif; padding: 24px; color: #222; }
                h1 { color: #2c3e50; }
                table { border-collapse: collapse; width: 100%; font-size: 12px; }
                th, td { border: 1px solid #ccc; padding: 6px 8px; text-align: left; }
                th { background: #4472C4; color: #fff; font-weight: 600; }
                tr:nth-child(even) td { background: #f9f9f9; }
                .total { font-weight: bold; color: #2c3e50; }
                @media print { body { padding: 0; } }
            </style></head><body>';
            $out .= '<h1>Listado de Cotizaciones</h1>';
            $out .= '<p>Generado: ' . date('d/m/Y H:i:s') . ' · Total: ' . count($rows) . ' registros</p>';
            $out .= '<table>';
            $cols = ['ID','Código','Versión','Estado','Fecha Creación',
                     'Fecha Envío','Fecha Aprobación','Título','Empresa',
                     'Total','Moneda','Vendedor','Creador'];
            $out .= '<thead><tr>';
            foreach ($cols as $c) $out .= '<th>' . htmlspecialchars($c, ENT_QUOTES) . '</th>';
            $out .= '</tr></thead><tbody>';
            foreach ($rows as $r) {
                $out .= '<tr>';
                $out .= '<td>' . (int)$r['id_cotizacion'] . '</td>';
                $out .= '<td>' . htmlspecialchars($r['codigo'] ?? '', ENT_QUOTES) . '</td>';
                $out .= '<td>' . (int)$r['version_numero'] . '</td>';
                $estadoColor = [
                    'BORRADOR'        => '#6c757d',
                    'PENDIENTE_ENVIO' => '#17a2b8',
                    'ENVIADA'         => '#007bff',
                    'EN_SEGUIMIENTO'  => '#ffc107',
                    'EN_NEGOCIACION'  => '#fd7e14',
                    'APROBADA'        => '#28a745',
                    'RECHAZADA'       => '#dc3545',
                    'CANCELADA'       => '#343a40',
                    'CERRADA'         => '#198754',
                ];
                $color = $estadoColor[$r['estado']] ?? '#6c757d';
                $out .= '<td><span style="background:'.$color.';color:#fff;padding:2px 6px;border-radius:3px;font-size:11px;">' . htmlspecialchars($r['estado'], ENT_QUOTES) . '</span></td>';
                $out .= '<td>' . htmlspecialchars($r['fecha_creacion'] ?? '', ENT_QUOTES) . '</td>';
                $out .= '<td>' . htmlspecialchars($r['fecha_envio'] ?? '', ENT_QUOTES) . '</td>';
                $out .= '<td>' . htmlspecialchars($r['fecha_aprobacion'] ?? '', ENT_QUOTES) . '</td>';
                $out .= '<td>' . htmlspecialchars($r['titulo_documento'] ?? '', ENT_QUOTES) . '</td>';
                $out .= '<td>' . htmlspecialchars($r['empresa_razon_social'] ?? '', ENT_QUOTES) . '</td>';
                $out .= '<td class="total">' . number_format((float)($r['total'] ?? 0), 2) . '</td>';
                $out .= '<td>' . htmlspecialchars($r['moneda'] ?? 'PEN', ENT_QUOTES) . '</td>';
                $out .= '<td>' . htmlspecialchars($r['vendedor_nombre'] ?? '', ENT_QUOTES) . '</td>';
                $out .= '<td>' . htmlspecialchars($r['creador_nombre'] ?? '', ENT_QUOTES) . '</td>';
                $out .= '</tr>';
            }
            $out .= '</tbody></table>';
            $out .= '</body></html>';

            header('Content-Type: text/html; charset=utf-8');
            header('Content-Disposition: attachment; filename="' . $nombreArchivo . '.html"');
            header('Content-Length: ' . strlen($out));
            http_response_code(200);
            echo $out;
            exit;
        }

    } catch (Throwable $e) {
        error_log('[Cotizaciones Export GET] error: ' . $e->getMessage());
        ApiResponse::error('export_failed', $e->getMessage(), 500);
    }
}

/* =====================================================================
 *  POST /cotizaciones_export — Crear job asíncrono (para listados grandes)
 *  Reusa sp_exportacion_crear existente.
 * ===================================================================== */
if ($method === 'POST' && $id === null) {
    Auth::requirePermission('COTIZACIONES', 'exportar');

    $body = json_decode(file_get_contents('php://input'), true) ?: $_POST;
    $formato = strtoupper($body['formato'] ?? 'CSV');
    $allowed = ['XLSX','CSV','PDF','JSON'];
    if (!in_array($formato, $allowed, true)) {
        ApiResponse::validationError(['formato' => 'Formato inválido. Use: ' . implode(',', $allowed)]);
    }

    $filtros = [
        'estado'      => $body['estado'] ?? null,
        'id_empresa'   => $body['id_empresa'] ?? null,
        'fecha_desde'  => $body['fecha_desde'] ?? null,
        'fecha_hasta'  => $body['fecha_hasta'] ?? null,
        'search'       => $body['search'] ?? null,
    ];
    $filtrosJson = json_encode(array_filter($filtros), JSON_UNESCAPED_UNICODE);

    try {
        $rows = Database::callSP('sp_exportacion_crear', [
            $user['id_persona'], 'COTIZACIONES', $formato, $filtrosJson
        ]);
        $idJob = (int)($rows[0]['id_job'] ?? 0);

        Audit::log('COTIZACIONES', 'EXPORTAR',
            'Job de exportación creado #' . $idJob . ' (formato ' . $formato . ')',
            'exportacion_job', (string)$idJob,
            ['formato' => $formato, 'filtros' => $filtros]);

        ApiResponse::success(['id_job' => $idJob, 'estado' => 'PENDIENTE'],
            202, 'Job de exportación creado. Será procesado por el worker en segundo plano.');
    } catch (Throwable $e) {
        ApiResponse::error('job_create_failed', $e->getMessage(), 500);
    }
}

ApiResponse::error('not_found',
    "Endpoint no encontrado. Method=$method, resource=cotizaciones_export, id=$id, action=$action",
    404
);
