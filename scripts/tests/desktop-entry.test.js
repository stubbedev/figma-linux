const { test } = require('node:test');
const assert = require('node:assert/strict');
const { execFileSync } = require('node:child_process');
const path = require('node:path');

const root = path.resolve(__dirname, '../..');
const launcher = path.join(root, 'scripts/launcher-common.sh');

function entry(exec) {
  return execFileSync('bash', ['-c', 'source "$1"; figma_desktop_entry "$2"', 'test', launcher, exec],
    { encoding: 'utf8' });
}

function appId() {
  return execFileSync('bash', ['-c', 'source "$1"; printf %s "$FIGMA_APP_ID"', 'test', launcher],
    { encoding: 'utf8' });
}

test('the desktop entry matches the window and icon to the app id', () => {
  const id = appId();
  const text = entry('/usr/bin/figma-desktop');
  assert.match(text, new RegExp(`^StartupWMClass=${id}$`, 'm'));
  assert.match(text, new RegExp(`^Icon=${id}$`, 'm'));
  assert.match(text, /^Exec=\/usr\/bin\/figma-desktop %u$/m);
  assert.match(text, /^MimeType=x-scheme-handler\/figma;$/m);
});
