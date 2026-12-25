// SPDX-License-Identifier: MPL-2.0
// Every place that names the pinned version must agree, and the lockfile must be complete: each package from
// the npm registry, with a hash.   node tests/pins.mjs [--advisories]
// --advisories also asks npm for known advisories (network) and compares them with tests/advisories.json.
import { execSync } from 'node:child_process';
import { cpSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const root = join(import.meta.dirname, '..');
const read = (f) => readFileSync(join(root, f), 'utf8');
const find = (f, re) => read(f).match(re)?.[1] ?? `(not found in ${f})`;
let bad = 0;
const t = (what, got, want) => { const ok = got === want; bad += !ok; console.log(`${ok ? 'PASS' : 'FAIL'} ${what}${ok ? '' : `: got ${got}, want ${want}`}`); };

const version = find('windows/Start-DesktopCommander.ps1', /\$Version = '([^']+)'/);
const integrity = find('windows/Start-DesktopCommander.ps1', /\$Integrity = '([^']+)'/);
t('sandbox pins the same version', find('sandbox/start-dc.sh', /^VERSION=(\S+)/m), version);
t('sandbox pins the same hash', find('sandbox/start-dc.sh', /^INTEGRITY=(\S+)/m), integrity);
t('doors pin the same version', find('gateway/install.sh', /^DC=(\S+)/m), version);
t('the README says that version was tested', find('README.adoc', /Desktop Commander (\d+\.\d+\.\d+) \(Node/), version);
// A lockfile left from an older version is used by nothing, and GitHub goes on reporting its advisories.
t('the only lockfile kept is the one for that version', readdirSync(join(root, 'windows/locks')).join(' '), version);
const lock = JSON.parse(read(`windows/locks/${version}/package-lock.json`));
const dc = lock.packages['node_modules/@wonderwhy-er/desktop-commander'];
t('the lockfile holds the pin', `${dc?.version} ${dc?.integrity}`, `${version} ${integrity}`);
const loose = Object.entries(lock.packages).filter(([k, p]) => k && !(p.integrity?.startsWith('sha512-') && p.resolved?.startsWith('https://registry.npmjs.org/'))).map(([k]) => k);
t(`all ${Object.keys(lock.packages).length - 1} locked packages have a sha512 hash and come from npm`, loose.join(' '), '');

if (process.argv.includes('--advisories')) {
  const dir = mkdtempSync(join(tmpdir(), 'dc-audit-'));
  let out;
  try {
    cpSync(join(root, `windows/locks/${version}/package-lock.json`), join(dir, 'package-lock.json'));
    writeFileSync(join(dir, 'package.json'), JSON.stringify({ private: true, ...lock.packages[''] }));
    // npm audit exits 1 when it finds anything, which is expected here.
    try { out = execSync('npm audit --package-lock-only --json', { cwd: dir, stdio: ['ignore', 'pipe', 'ignore'] }); } catch (e) { out = e.stdout; }
  } finally { rmSync(dir, { recursive: true, force: true }); }
  const now = Object.values(JSON.parse(out).vulnerabilities).map((v) => `${v.name} ${v.severity}`).sort();
  const known = JSON.parse(read('tests/advisories.json')).known;
  t('no advisory that is not already written down', now.filter((a) => !known.includes(a)).join(', '), '');
  const gone = known.filter((a) => !now.includes(a));
  if (gone.length) console.log(`INFO no longer reported, take it off the list: ${gone.join(', ')}`);
}
process.exit(bad ? 1 : 0);
