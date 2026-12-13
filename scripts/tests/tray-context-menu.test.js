const { test } = require('node:test');
const assert = require('node:assert/strict');
const { runPatchFunction } = require('./patch-function');

const patch = code => runPatchFunction('patch_tray_context_menu', code);

const trayInit = {
  legacy: 'this.electronTray.setToolTip(N.name),this.electronTray.on("right-click",()=>{var V;(V=this.electronTray)==null||V.popUpContextMenu(bZe())}),this.electronTray.on("click",()=>{})',
  optionalChaining: 'this.electronTray.setToolTip(N.name),this.electronTray.on("right-click",()=>{this.electronTray?.popUpContextMenu(bZe())}),this.electronTray.on("click",()=>{})',
};

for (const [form, code] of Object.entries(trayInit)) {
  test(`tray context menu is attached for ${form} right-click handler`, async () => {
    const patched = await patch(code);
    assert.equal(patched.code, code.replace(
      'this.electronTray.on("right-click"',
      'this.electronTray.setContextMenu(bZe()),this.electronTray.on("right-click"',
    ));
  });
}

test('tray context menu patch is idempotent', async () => {
  const once = await patch(trayInit.optionalChaining);
  const twice = await patch(once.code);
  assert.equal(twice.code, once.code);
});

test('tray context menu patch warns when Figma changes the tray init', async () => {
  const code = 'this.electronTray.on("middle-click",()=>{})';
  const patched = await patch(code);
  assert.equal(patched.code, code);
  assert.match(patched.stderr, /Tray context menu pattern not found/);
});
