'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const kpiContainer = { innerHTML: '' };
const App = {
  views: {},
  request: async path => path.startsWith('/dashboard/kpis')
    ? { data: { tickets_total: 12, tickets_cerrados_periodo: 3 }, meta: { fecha_hasta: '2026-12-16' } }
    : { data: [{ estado: 'PENDIENTE', total: 4 }], meta: { tipo: 'TICKETS_POR_ESTADO' } },
  formatNumber: value => String(value),
};
const sandbox = {
  App,
  document: {
    getElementById: id => id === 'kpisContainer' ? kpiContainer : null,
  },
  console: { error: message => { throw new Error(String(message)); } },
};

const viewsPath = path.join(__dirname, '..', 'assets', 'js', 'views.js');
const source = fs.readFileSync(viewsPath, 'utf8');
vm.runInNewContext(source, sandbox, { filename: viewsPath });

async function run() {
  const dashboard = App.views.dashboard;
  dashboard.buildDateParams = () => '';
  let chartRows = null;
  dashboard.renderChart = (_canvasId, _type, rows) => { chartRows = rows; };

  await dashboard.loadChart('TICKETS_POR_ESTADO', 'chartTicketsEstado');
  assert.equal(JSON.stringify(chartRows), JSON.stringify([{ estado: 'PENDIENTE', total: 4 }]));

  await dashboard.loadKPIs();
  assert.match(kpiContainer.innerHTML, /Tickets Totales<\/div><div class="kpi-tile__value">12/);
  assert.match(kpiContainer.innerHTML, /Tickets Cerrados<\/div><div class="kpi-tile__value">3/);

  console.log('Dashboard payload checks passed.');
}

run().catch(error => {
  console.error(error);
  process.exitCode = 1;
});
