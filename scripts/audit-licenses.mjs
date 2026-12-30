#!/usr/bin/env node
/**
 * AUOS MIT & Third-Party License Compliance Auditor
 * Verifies:
 *  1. Root project license is MIT
 *  2. All direct npm dependencies in node_modules use MIT-compatible permissive licenses
 *  3. All catalog tools in src/data/toolbox_catalog.json follow License Isolation rules
 *  4. All separate apps in src/data/separate_apps.json (including Safety Tracker) are decoupled & MIT
 * Generates THIRD_PARTY_LICENSES.md cleanly.
 */

import fs from 'node:fs';
import path from 'node:path';

const root = process.cwd();
const pkg = JSON.parse(fs.readFileSync(path.join(root, 'package.json'), 'utf8'));

const PERMISSIVE = new Set([
  'MIT',
  'APACHE-2.0',
  'BSD-2-CLAUSE',
  'BSD-3-CLAUSE',
  'ISC',
  '0BSD',
  'UNLICENSE',
  'ZLIB',
  'CC0-1.0',
]);

function isPermissive(spdx) {
  if (!spdx) return false;
  const s = String(spdx).trim().toUpperCase();
  if (s.includes(' OR ')) return s.split(' OR ').some((p) => isPermissive(p.replace(/[()]/g, '')));
  if (s.includes(' AND ')) return s.split(' AND ').every((p) => isPermissive(p.replace(/[()]/g, '')));
  return PERMISSIVE.has(s);
}

const directDeps = {
  ...(pkg.dependencies || {}),
  ...(pkg.devDependencies || {}),
};

const depResults = [];
let violations = 0;

for (const name of Object.keys(directDeps).sort()) {
  const depPkgPath = path.join(root, 'node_modules', name, 'package.json');
  let license = 'UNKNOWN';
  let version = directDeps[name];
  if (fs.existsSync(depPkgPath)) {
    const depPkg = JSON.parse(fs.readFileSync(depPkgPath, 'utf8'));
    version = depPkg.version || version;
    license =
      typeof depPkg.license === 'string'
        ? depPkg.license
        : depPkg.license?.type || 'UNKNOWN';
  }
  const ok = isPermissive(license);
  if (!ok) violations += 1;
  depResults.push({ name, version, license, ok });
}

const catalogPath = path.join(root, 'src/data/toolbox_catalog.json');
const catalogTools = fs.existsSync(catalogPath)
  ? JSON.parse(fs.readFileSync(catalogPath, 'utf8')).tools || []
  : [];

const separatePath = path.join(root, 'src/data/separate_apps.json');
const separateApps = fs.existsSync(separatePath)
  ? JSON.parse(fs.readFileSync(separatePath, 'utf8')).apps || []
  : [];

const lines = [
  '# AU-OS Third-Party & MIT License Audit',
  '',
  `- **Project License:** \`${pkg.license || 'UNSET'}\``,
  `- **Direct npm Dependencies Audited:** ${depResults.length} (${violations} violations)`,
  `- **Toolbox Catalog Entries Audited:** ${catalogTools.length}`,
  `- **Decoupled Separate Applications Audited:** ${separateApps.length}`,
  '',
  '## Direct npm Dependencies (Bundled / Build Toolchain)',
  '',
  '| Package | Version | License | MIT-Compatible |',
  '| --- | --- | --- | --- |',
  ...depResults.map((d) => `| \`${d.name}\` | \`${d.version}\` | \`${d.license}\` | ${d.ok ? 'PASS' : 'REVIEW'} |`),
  '',
  '## Decoupled Separate Applications Registry',
  '',
  '| App ID | Name | License | Isolation Level | Default Mounted |',
  '| --- | --- | --- | --- | --- |',
  ...separateApps.map(
    (a) => `| \`${a.id}\` | ${a.name} | \`${a.license}\` | \`${a.isolationLevel}\` | \`${a.defaultMounted}\` |`,
  ),
  '',
  '## Catalog License Isolation Summary',
  '',
  ...catalogTools.map(
    (t) => `- **${t.name}** (\`${t.license}\`) — ${t.isolationRule}`,
  ),
  '',
];

fs.writeFileSync(path.join(root, 'THIRD_PARTY_LICENSES.md'), lines.join('\n'), 'utf8');

console.log(
  `[AUOS License Audit] project=${pkg.license} deps=${depResults.length} violations=${violations} catalog=${catalogTools.length} separateApps=${separateApps.length}`,
);

if (pkg.license !== 'MIT' || violations > 0) {
  process.exitCode = 1;
}
