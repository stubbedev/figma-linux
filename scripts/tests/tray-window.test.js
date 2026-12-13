const { test } = require('node:test');
const assert = require('node:assert/strict');
const { runPatchFunction } = require('./patch-function');

const patch = code => runPatchFunction('patch_tray_window', code);

const trayWindow = 'se||e.setAlwaysOnTop(!0,"pop-up-menu"),e.webContents.on("will-navigate",this.onWillNavigate)';

test('tray window gets the Linux CSS fixes and debug DevTools', async () => {
  const { code } = await patch(trayWindow);
  assert.ok(code.startsWith('se||e.setAlwaysOnTop(!0,"pop-up-menu"),e.webContents.on("dom-ready",()=>{e.webContents.insertCSS("'));
  assert.ok(code.includes('process.env.FIGMA_DEBUG==="1"&&e.webContents.on("dom-ready",()=>{e.webContents.openDevTools({mode:"detach"})})'));
  assert.ok(code.endsWith(',e.webContents.on("will-navigate",this.onWillNavigate)'));
  assert.ok(code.includes('[class*=\\"desktop_dropdown_container--scrollContainer\\"]'));
});

test('tray window injection is valid JavaScript', async () => {
  const { code } = await patch(trayWindow);
  assert.doesNotThrow(() => new Function('se', 'e', code));
});

test('tray window patch is idempotent', async () => {
  const once = await patch(trayWindow);
  const twice = await patch(once.code);
  assert.equal(twice.code, once.code);
});

test('tray window patch warns when Figma changes the tray window', async () => {
  const code = 'e.setAlwaysOnTop(!0,"floating")';
  const patched = await patch(code);
  assert.equal(patched.code, code);
  assert.match(patched.stderr, /Tray window pattern not found/);
});
