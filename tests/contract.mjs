// SPDX-License-Identifier: MPL-2.0
// Starts the pinned Desktop Commander as a local client would, and checks that it still speaks the
// protocol and still has every tool the doors rely on.   node contract.mjs <dist/index.js> <version>
import { spawn } from 'node:child_process';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const [entry, version] = process.argv.slice(2);
const NEEDED = ['read_file', 'read_multiple_files', 'list_directory', 'get_file_info', 'start_search',
  'get_more_search_results', 'stop_search', 'list_searches', 'write_file', 'edit_block', 'create_directory',
  'move_file', 'write_pdf', 'start_process', 'read_process_output', 'interact_with_process', 'force_terminate',
  'list_sessions'];
const home = mkdtempSync(join(tmpdir(), 'dc-contract-')); // its own config, never the user's
const child = spawn(process.execPath, [entry], {
  env: { ...process.env, HOME: home, USERPROFILE: home }, stdio: ['pipe', 'pipe', 'ignore'] });
let buffer = '';
const waiting = new Map();
child.stdout.on('data', (d) => {
  buffer += d;
  const lines = buffer.split('\n');
  buffer = lines.pop();
  for (const line of lines.filter((l) => l.trim())) {
    let m;
    try { m = JSON.parse(line); } catch { return finish(`stdout carried something that is not JSON-RPC: ${line.slice(0, 120)}`); }
    waiting.get(m.id)?.(m);
  }
});
const send = (m) => child.stdin.write(JSON.stringify({ jsonrpc: '2.0', ...m }) + '\n');
const ask = (id, method, params) => new Promise((r) => { waiting.set(id, r); send({ id, method, params }); });
let done = false;
function finish(problem) {
  if (done) return;
  done = true;
  child.once('exit', () => {
    try { rmSync(home, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 }); } catch { /* a temp folder */ }
    console.log(problem ? `FAIL contract: ${problem}` : `PASS contract: ${version} answers initialize and lists all ${NEEDED.length} tools the doors use`);
    process.exit(problem ? 1 : 0);
  });
  child.kill('SIGKILL');
}
child.once('exit', (c) => { if (!done) { console.log(`FAIL contract: the server ended early (${c})`); process.exit(1); } });
setTimeout(() => finish('no answer within 45 seconds'), 45000);

const init = await ask(1, 'initialize', { protocolVersion: '2025-06-18', capabilities: {}, clientInfo: { name: 'contract-test', version: '1' } });
const got = init.result?.serverInfo?.version;
send({ method: 'notifications/initialized' });
const tools = ((await ask(2, 'tools/list', {})).result?.tools ?? []).map((t) => t.name);
const missing = NEEDED.filter((t) => !tools.includes(t));
finish(got !== version ? `server says version ${got}, expected ${version}` : missing.length ? `missing tools: ${missing.join(', ')}` : '');
