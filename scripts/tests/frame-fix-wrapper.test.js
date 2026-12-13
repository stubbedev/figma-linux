const { test } = require('node:test');
const assert = require('node:assert/strict');
const { execFileSync } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const wrapper = path.resolve(__dirname, '../frame-fix-wrapper.js');
const fakeElectron = path.resolve(__dirname, 'fixtures/fake-electron.js');

function inWrapper(body, argv = [], env = process.env) {
  const program = `
    const Module = require('node:module');
    const load = Module._load;
    Module._load = function(request, ...rest) {
      return request === 'electron' ? load.call(this, ${JSON.stringify(fakeElectron)}, ...rest) : load.call(this, request, ...rest);
    };
    console.log = () => {};
    require(${JSON.stringify(wrapper)});
    const electron = require('electron');
    Promise.resolve((() => { ${body} })()).then(result => process.stdout.write(JSON.stringify(result)));
  `;
  return JSON.parse(execFileSync(process.execPath, ['-e', program, '--', ...argv], { encoding: 'utf8', env }));
}

test('app.asar is removed from argv so Figma never imports it', () => {
  const argv = inWrapper('return process.argv.slice(1);', ['--no-sandbox', '/opt/figma/resources/app.asar', 'figma://file/abc']);
  assert.deepEqual(argv, ['--no-sandbox', 'figma://file/abc']);
});

test('the tab strip follows the window background instead of staying transparent', () => {
  const colors = inWrapper(`
    const win = new electron.BrowserWindow({ backgroundColor: '#383838' });
    const shell = new electron.WebContentsView({ webPreferences: { preload: '/app/shell_app_binding_renderer.js' } });
    const tab = new electron.WebContentsView({ webPreferences: { preload: '/app/web_app_binding_renderer.js' } });
    shell.setBackgroundColor('#00000000');
    tab.setBackgroundColor('#00000000');
    win.contentView.addChildView(shell);
    win.contentView.addChildView(tab);
    const attached = shell.background;
    shell.setBackgroundColor('#00000000');
    const reset = shell.background;
    win.setBackgroundColor('#e9e9e9');
    return { attached, reset, themed: shell.background, tab: tab.background };
  `);
  assert.deepEqual(colors, { attached: '#383838', reset: '#383838', themed: '#e9e9e9', tab: '#00000000' });
});

test('the tray menu is attached even though appindicator never emits right-click', () => {
  const tray = inWrapper(`
    const tray = new electron.Tray('/app/assets/tray/iconLight.png');
    const figma = { electronTray: tray };
    tray.on('right-click', () => { figma.electronTray?.popUpContextMenu({ items: ['Show App'] }); });
    return { menu: tray.contextMenu, popups: tray.popups, ownPopUp: Object.hasOwn(tray, 'popUpContextMenu') };
  `);
  assert.deepEqual(tray, { menu: { items: ['Show App'] }, popups: 0, ownPopUp: false });
});

test('the tray icon follows the system theme', () => {
  const images = inWrapper(`
    const tray = new electron.Tray('/app/assets/tray/iconLight.png');
    const dark = tray.image;
    tray.setImage('/app/assets/tray/iconWithIndicatorLight.png');
    const indicator = tray.image;
    electron.nativeTheme.shouldUseDarkColors = false;
    electron.nativeTheme.emit('updated');
    const light = tray.image;
    tray.destroy();
    return { dark, indicator, light, listeners: electron.nativeTheme.listenerCount('updated') };
  `);
  assert.deepEqual(images, {
    dark: '/app/assets/tray/iconDark.png',
    indicator: '/app/assets/tray/iconWithIndicatorDark.png',
    light: '/app/assets/tray/iconWithIndicatorLight.png',
    listeners: 0,
  });
});

test('the tray notification window gets the scrolling and corner fixes', () => {
  const injected = inWrapper(`
    const win = new electron.BrowserWindow({ webPreferences: { preload: '/app/tray/tray_binding_renderer.js' } });
    win.webContents.emit('dom-ready');
    return { css: win.webContents.css.length, scripts: win.webContents.scripts.length, scroll: win.webContents.css[0].includes('desktop_dropdown_container--scrollContainer') };
  `);
  assert.deepEqual(injected, { css: 1, scripts: 1, scroll: true });
});

test('links open through xdg-open without the variables that make the browser pass for Figma', () => {
  const bin = fs.mkdtempSync(path.join(os.tmpdir(), 'figma open external '));
  try {
    const record = path.join(bin, 'opened');
    fs.writeFileSync(path.join(bin, 'xdg-open'),
      `#!/bin/sh\n{ printf '%s\\n' "$1"; env; } > "${record}"\n`, { mode: 0o755 });
    const env = {
      ...process.env,
      PATH: `${bin}:${process.env.PATH}`,
      CHROME_DESKTOP: 'figma-desktop.desktop',
      CHROME_DEVEL_SANDBOX: '/electron/chrome-sandbox',
      ELECTRON_FORCE_IS_PACKAGED: 'true',
      ELECTRON_USE_SYSTEM_TITLE_BAR: '1',
      KEPT_FOR_BROWSER: 'yes',
    };
    const result = inWrapper(`
      return electron.shell.openExternal('https://www.figma.com/login?a=1&b=2')
        .then(() => ({ openPath: electron.shell.openPath() }));
    `, [], env);
    assert.deepEqual(result, { openPath: 'kept' });
    const [url, ...vars] = fs.readFileSync(record, 'utf8').trim().split('\n');
    assert.equal(url, 'https://www.figma.com/login?a=1&b=2');
    const names = vars.map(line => line.split('=')[0]);
    assert.ok(names.includes('KEPT_FOR_BROWSER'));
    for (const name of ['CHROME_DESKTOP', 'CHROME_DEVEL_SANDBOX', 'ELECTRON_FORCE_IS_PACKAGED', 'ELECTRON_USE_SYSTEM_TITLE_BAR']) {
      assert.ok(!names.includes(name), `${name} reached the browser`);
    }
  } finally {
    fs.rmSync(bin, { recursive: true, force: true });
  }
});

test('a failing xdg-open rejects instead of pretending the link opened', () => {
  const bin = fs.mkdtempSync(path.join(os.tmpdir(), 'figma open external '));
  try {
    fs.writeFileSync(path.join(bin, 'xdg-open'), '#!/bin/sh\nexit 4\n', { mode: 0o755 });
    const result = inWrapper(`
      return electron.shell.openExternal('figma://x').then(() => 'resolved', error => error.message);
    `, [], { ...process.env, PATH: `${bin}:${process.env.PATH}` });
    assert.equal(result, 'Failed to open figma://x: xdg-open exited with code 4');
  } finally {
    fs.rmSync(bin, { recursive: true, force: true });
  }
});

