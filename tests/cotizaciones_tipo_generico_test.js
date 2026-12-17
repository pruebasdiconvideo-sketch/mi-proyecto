'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const requestedPaths = [];
let modalHtml = '';
const preview = { value: '' };
const App = {
  views: {},
  can: () => false,
  escapeHtml: value => String(value ?? ''),
  openModal: html => { modalHtml = html; },
  request: async requestPath => {
    requestedPaths.push(requestPath);
    if (requestPath === '/cotizaciones/catalogos') {
      return {
        emisoras: [{ id_emisora: 1, razon_social: 'Emisora' }],
        tipos: [
          { id_tipo: 1, codigo: 'VENTAS', nombre: 'Cotización de Ventas', prefijo_codigo: 'VENT' },
          { id_tipo: 2, codigo: 'SOPORTE', nombre: 'Cotización de Soporte', prefijo_codigo: 'SERV' },
        ],
      };
    }
    if (requestPath === '/cotizaciones/preview_codigo?id_tipo=2&id_empresa=31') {
      return { codigo_proximo: 'SERV-2026-0006.1' };
    }
    if (requestPath.startsWith('/cotizaciones_catalogos/tipos_producto')) {
      return [{ codigo: 'SERVICIO', nombre: 'Servicio', activo: 1 }];
    }
    throw new Error('Unexpected request: ' + requestPath);
  },
};

const document = {
  getElementById: id => {
    if (id === 'preview-codigo') return preview;
    if (id === 'id_empresa') return { value: '31' };
    if (id === 'id_tipo') return { value: '2', disabled: false };
    return null;
  },
  querySelectorAll: () => [],
};
const viewsPath = path.join(__dirname, '..', 'assets', 'js', 'views.js');
const activePatchPath = path.join(__dirname, '..', 'assets', 'js', 'spa_patch_v9.js');
const apiRoutePath = path.join(__dirname, '..', 'api', 'routes', 'cotizaciones.php');
const fallbackRoutePath = path.join(__dirname, '..', 'api', 'routes', 'spa_patch_v9.php');
vm.runInNewContext(fs.readFileSync(viewsPath, 'utf8'), {
  App,
  document,
  console,
  setTimeout: () => 0,
});
App.openModal = html => { modalHtml = html; };
App.toast = message => { throw new Error(String(message)); };

async function run() {
  const container = { innerHTML: '' };
  await App.views.cotizaciones.renderForm(container, null);
  assert.match(container.innerHTML, /Área de cotización/);
  assert.match(container.innerHTML, /Cotización de Ventas \(VENT\)/);
  assert.match(container.innerHTML, /Cotización de Soporte \(SERV\)/);

  await App.views.cotizaciones.actualizarTituloYCodigoPreview();
  assert.equal(preview.value, 'SERV-2026-0006.1');
  assert.ok(requestedPaths.includes('/cotizaciones/preview_codigo?id_tipo=2&id_empresa=31'));

  await App.views.cotizaciones_productos.showTypesModal();
  assert.ok(requestedPaths.includes('/cotizaciones_catalogos/tipos_producto?incluir_inactivos=1'));
  assert.match(modalHtml, /Tipos de productos y servicios/);
  assert.doesNotMatch(modalHtml, /Tipos de cotización/);

  const activePatch = fs.readFileSync(activePatchPath, 'utf8');
  assert.match(activePatch, /id="id_tipo"/);
  assert.match(activePatch, /preview_codigo\?id_tipo=.*id_empresa=/);
  assert.match(activePatch, /id_tipo:\s*idTipo/);
  assert.match(activePatch, /tipo\.titulo_documento/);
  assert.match(activePatch, /Cotizaciones por tipo de producto\/servicio/);

  const apiRoute = fs.readFileSync(apiRoutePath, 'utf8');
  const createHandler = apiRoute.split('POST /cotizaciones — Crear cotización')[1]
    .split('POST /cotizaciones/formas-pago')[0];
  assert.match(createHandler, /sp_cotizacion_create_v6/);
  const createCall = createHandler.split('EXEC dbo.sp_cotizacion_create_v6')[1].split(");")[0];
  assert.match(createCall, /@id_tipo\s*=\s*\?/);
  assert.match(createHandler, /sys\.parameters/);
  assert.match(createHandler, /18_cotizaciones_por_empresa_y_area\.sql/);
  assert.match(createHandler, /while \(\$stmt->nextRowset\(\)\)/);
  assert.match(createHandler, /\$stmt->closeCursor\(\)/);

  const fallbackRoute = fs.readFileSync(fallbackRoutePath, 'utf8');
  assert.match(fallbackRoute, /sp_cotizacion_preview_codigo_v2/);
  assert.match(fallbackRoute, /body\['id_tipo'\]/);
  assert.match(fallbackRoute, /@id_tipo\s*=\s*\?/);
  assert.match(fallbackRoute, /@id_empresa\s*=\s*\?/);

  const catalogRoute = fs.readFileSync(path.join(__dirname, '..', 'api', 'routes', 'cotizaciones_catalogos.php'), 'utf8');
  assert.match(catalogRoute, /codigo IN \(N'VENTAS', N'SOPORTE'\)/);
  assert.match(catalogRoute, /'tipos'\s*=>\s*\$tipos/);

  const areaMigration = fs.readFileSync(path.join(__dirname, '..', 'scripts_sql', 'cotizaciones', '18_cotizaciones_por_empresa_y_area.sql'), 'utf8');
  assert.match(areaMigration, /WHEN N'VENTAS' THEN N'VENT'/);
  assert.match(areaMigration, /WHEN N'SOPORTE' THEN N'SERV'/);
  assert.match(areaMigration, /SET codigo_empresa = generated\.codigo_empresa/);
  assert.match(areaMigration, /tr_empresa_codigo_automatico/);
  assert.match(areaMigration, /REPLICATE\(N'0'/);
  assert.match(areaMigration, /PRIMARY KEY \(id_tipo, id_empresa, anio\)/);
  assert.match(areaMigration, /@codigo_empresa \+ N'\.' \+ CONVERT\(NVARCHAR\(10\), @correlativo\)/);
  assert.match(areaMigration, /sp_cotizacion_update_legacy/);

  const deletedListHandler = apiRoute.split('GET /cotizaciones — Listado paginado')[1]
    .split('POST /cotizaciones — Crear cotización')[0];
  assert.match(deletedListHandler, /bindValue\(count\(\$params\) \+ 2, \$perPage, PDO::PARAM_INT\)/);
  assert.doesNotMatch(deletedListHandler, /execute\(array_merge\(\$params, \[\(\$page - 1\) \* \$perPage, \$perPage\]\)\)/);
  assert.match(apiRoute, /quote_locked/);

  const areaAccess = fs.readFileSync(path.join(__dirname, '..', 'includes', 'CotizacionAreaAccess.php'), 'utf8');
  assert.match(areaAccess, /Auth::isSuperAdmin/);
  assert.match(areaAccess, /forbidden_area/);
  assert.match(areaAccess, /saveForUser/);

  const updateRoute = apiRoute.split('PATCH /cotizaciones/{id} — Actualizar cabecera + detalle')[1]
    .split('PATCH /cotizaciones/{id}/status')[0];
  assert.match(updateRoute, /duplicate key/);
  assert.match(updateRoute, /dbo\.@ids/);
  assert.match(updateRoute, /16_fix_trigger_cotizacion_detalle_recalc_duplicate_ids\.sql/);
  assert.doesNotMatch(updateRoute, /sp_cotizacion_update instalado está desactualizado/);

  const updateMigrationPath = path.join(__dirname, '..', 'scripts_sql', 'cotizaciones', '14_cotizacion_update_no_duplicate_ids.sql');
  const updateMigration = fs.readFileSync(updateMigrationPath, 'utf8');
  assert.match(updateMigration, /CREATE OR ALTER PROCEDURE dbo\.sp_cotizacion_update/);
  assert.match(updateMigration, /ROW_NUMBER\(\) OVER \(ORDER BY TRY_CONVERT\(INT, d\.\[key\]\)\)/);
  assert.doesNotMatch(updateMigration, /@ids\s+TABLE/i);

  const pdfHandler = apiRoute.split('GET /cotizaciones/{id}/export/pdf')[1]
    .split('GET /cotizaciones/{id}/export/xlsx')[0];
  assert.match(pdfHandler, /getCode\(\) === 404/);
  assert.match(pdfHandler, /ApiResponse::error\('not_found'/);

  const diagnosticPath = path.join(__dirname, '..', 'scripts_sql', 'cotizaciones', '15_diagnosticar_update_ids.sql');
  const diagnostic = fs.readFileSync(diagnosticPath, 'utf8');
  assert.match(diagnostic, /DB_NAME\(\)/);
  assert.match(diagnostic, /sys\.sql_modules/);
  assert.match(diagnostic, /@ids/);

  const triggerMigrationPath = path.join(__dirname, '..', 'scripts_sql', 'cotizaciones', '16_fix_trigger_cotizacion_detalle_recalc_duplicate_ids.sql');
  const triggerMigration = fs.readFileSync(triggerMigrationPath, 'utf8');
  assert.match(triggerMigration, /CREATE OR ALTER TRIGGER dbo\.tr_cotizacion_detalle_recalc/);
  assert.match(triggerMigration, /SELECT id_cotizacion FROM inserted\s+UNION\s+SELECT id_cotizacion FROM deleted/i);
  assert.equal((triggerMigration.match(/INSERT INTO @ids/g) || []).length, 1);
  assert.match(triggerMigration, /IF XACT_STATE\(\) = -1\s+THROW;/);

  console.log('Quote area-code UI checks passed.');
}

run().catch(error => {
  console.error(error);
  process.exitCode = 1;
});
