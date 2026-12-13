const { test } = require('node:test');
const assert = require('node:assert/strict');
const { execFileSync } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const launcher = path.resolve(__dirname, '../launcher-common.sh');

function withDataHome(run) {
  const dataHome = fs.mkdtempSync(path.join(os.tmpdir(), 'figma desktop '));
  try {
    return run(dataHome, path.join(dataHome, 'applications/figma-desktop-appimage.desktop'));
  } finally {
    fs.rmSync(dataHome, { recursive: true, force: true });
  }
}

function integrate(dataHome, appimage) {
  execFileSync('bash', ['-c', 'source "$1"; log_message() { :; }; integrate_appimage_desktop "$2" "$3"',
    'test', launcher, path.join(dataHome, 'appdir'), appimage], {
    stdio: 'ignore', env: { ...process.env, XDG_DATA_HOME: dataHome, XDG_CONFIG_HOME: dataHome },
  });
}

test('first launch writes the desktop entry for this AppImage', () => withDataHome((dataHome, desktop) => {
  integrate(dataHome, '/opt/Figma One.AppImage');
  assert.match(fs.readFileSync(desktop, 'utf8'), /^Exec="\/opt\/Figma One\.AppImage" %u$/m);
}));

test('user flags and environment in the desktop entry survive later launches', () => withDataHome((dataHome, desktop) => {
  integrate(dataHome, '/opt/Figma.AppImage');
  for (const exec of [
    'Exec="/opt/Figma.AppImage" --enable-features=Vulkan,WebGPU --enable-unsafe-webgpu %u',
    'Exec=env FIGMA_USE_WAYLAND=1 "/opt/Figma.AppImage" %u',
  ]) {
    const custom = fs.readFileSync(desktop, 'utf8').replace(/^Exec=.*$/m, exec);
    fs.writeFileSync(desktop, custom);
    integrate(dataHome, '/opt/Figma.AppImage');
    assert.equal(fs.readFileSync(desktop, 'utf8'), custom);
  }
}));

test('a moved AppImage rewrites the desktop entry', () => withDataHome((dataHome, desktop) => {
  integrate(dataHome, '/opt/old/Figma.AppImage');
  integrate(dataHome, '/opt/new/Figma.AppImage');
  assert.match(fs.readFileSync(desktop, 'utf8'), /^Exec="\/opt\/new\/Figma\.AppImage" %u$/m);
}));
