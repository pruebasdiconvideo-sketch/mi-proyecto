'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

process.env.TZ = 'America/Lima';

const appPath = path.join(__dirname, '..', 'assets', 'js', 'app.js');
const source = fs.readFileSync(appPath, 'utf8') + '\nglobalThis.__dateTestApp = App;';
const sandbox = {
  window: { AppUser: null },
  document: { addEventListener() {} },
};

vm.runInNewContext(source, sandbox, { filename: appPath });

const App = sandbox.__dateTestApp;

assert.equal(App.formatDate('2026-12-16'), '16/12/2026');
assert.equal(App.formatDateTime('2026-12-16'), '16/12/2026');

const formattedLocalTime = App.formatDateTime('2026-12-16 10:01:00');
assert.match(formattedLocalTime, /16\/12\/2026/);
assert.match(formattedLocalTime, /10:01/);

assert.equal(App.localDateISO(new Date(2026, 11, 16, 23, 59)), '2026-12-16');
assert.equal(App.formatDate('2026-02-30'), '2026-02-30');

console.log('Date formatting checks passed (America/Lima).');
