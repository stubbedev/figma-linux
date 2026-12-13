const { test, before, after } = require('node:test');
const assert = require('node:assert/strict');
const { execFile } = require('node:child_process');
const { promisify } = require('node:util');
const crypto = require('node:crypto');
const fs = require('node:fs/promises');
const http = require('node:http');
const os = require('node:os');
const path = require('node:path');

const exec = promisify(execFile);
const script = path.resolve(__dirname, '../fetch-figma-source.sh');
const payload = Buffer.from('figma release fixture');
const sri = `sha256-${crypto.createHash('sha256').update(payload).digest('base64')}`;
let temp, server, base;

before(async () => {
  temp = await fs.mkdtemp(path.join(os.tmpdir(), 'figma fetch '));
  server = http.createServer((req, res) => res.end(payload));
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  base = `http://127.0.0.1:${server.address().port}`;
});
after(async () => {
  await new Promise(resolve => server.close(resolve));
  await fs.rm(temp, { recursive: true, force: true });
});

async function fetchPinned(hash) {
  const dir = await fs.mkdtemp(path.join(temp, 'run '));
  const source = path.join(dir, 'source.json');
  await fs.writeFile(source, JSON.stringify({ version: '126.12.8', url: `${base}/Figma-126.12.8-full.nupkg`, hash, electron: '44.11.5' }));
  return { dir, run: exec(script, [dir, source]) };
}

test('the pinned package is downloaded under its versioned name when the hash matches', async () => {
  const { dir, run } = await fetchPinned(sri);
  const { stdout } = await run;
  const nupkg = path.join(dir, 'Figma-126.12.8-full.nupkg');
  assert.equal(stdout.trim(), nupkg);
  assert.deepEqual(await fs.readFile(nupkg), payload);
});

test('a package that does not match the pinned hash is rejected and removed', async () => {
  const { dir, run } = await fetchPinned('sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=');
  await assert.rejects(run, /Hash mismatch/);
  await assert.rejects(fs.access(path.join(dir, 'Figma-126.12.8-full.nupkg')));
});
