const { test } = require('node:test');
const assert = require('node:assert/strict');
const { execFile } = require('node:child_process');
const { promisify } = require('node:util');
const fs = require('node:fs/promises');
const os = require('node:os');
const path = require('node:path');

const exec = promisify(execFile);
const root = path.resolve(__dirname, '../..');

async function report(records) {
  const temp = await fs.mkdtemp(path.join(os.tmpdir(), 'figma patch report '));
  const file = path.join(temp, 'missing.txt');
  const calls = records.map(r => `record_patch ${r}`).join('\n');
  try {
    const run = exec('bash', ['-c', `source "$1/build.sh"\n${calls}\nreport_patches`, 'test', root],
      { env: { ...process.env, PATCH_REPORT: file } });
    const outcome = await run.then(r => ({ ok: true, ...r }), e => ({ ok: false, stdout: e.stdout, stderr: e.stderr }));
    const missing = await fs.readFile(file, 'utf8').catch(() => '');
    return { ...outcome, missing };
  } finally {
    await fs.rm(temp, { recursive: true, force: true });
  }
}

test('a build with every patch applied passes and reports nothing missing', async () => {
  const result = await report(['duplicate-tabs optional applied', 'linux-bindings-gate required applied']);
  assert.equal(result.ok, true);
  assert.equal(result.missing, '');
  assert.match(result.stdout, /duplicate-tabs\s+optional\s+applied/);
});

test('a missing optional patch is reported but the build goes on', async () => {
  const result = await report(['duplicate-tabs optional missing', 'linux-bindings-gate required applied']);
  assert.equal(result.ok, true);
  assert.equal(result.missing, 'duplicate-tabs optional\n');
  assert.match(result.stderr, /patch duplicate-tabs \(optional\) did not apply/);
});

test('a missing required patch fails the build and is reported', async () => {
  const result = await report(['duplicate-tabs optional missing', 'linux-bindings-gate required missing']);
  assert.equal(result.ok, false);
  assert.equal(result.missing, 'duplicate-tabs optional\nlinux-bindings-gate required\n');
  assert.match(result.stderr, /Required patches did not apply/);
});
