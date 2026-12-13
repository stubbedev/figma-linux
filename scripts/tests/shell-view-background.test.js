const { test } = require('node:test');
const assert = require('node:assert/strict');
const { runPatchFunction } = require('./patch-function');

const patch = code => runPatchFunction('patch_shell_view_background', code);

const shell = [
  'function FN(){return vP[xs(O().themePreference)]}',
  'function jSe(t){let e={...CS,backgroundColor:FN(),title:V.name,show:!1,frame:true}}',
  'var kP=class{constructor(e){this.shellWindow=e;this.webContentsView=new Yd.WebContentsView({}),this.window=e,',
  'this.webContentsView.setBackgroundColor("#00000000"),this.log=k.create(`shell-app-${this.shellWindow.browserWindow.id}`)}}',
  'class Tab{load(){this.webContentsView.setBackgroundColor("#00000000"),this.log=k.create(`tab-${id}`)}}',
].join('');

test('shell view uses the window theme background instead of transparency', async () => {
  const { code } = await patch(shell);
  assert.ok(code.includes('this.webContentsView.setBackgroundColor(FN()),this.log=k.create(`shell-app-'));
  assert.ok(code.includes('class Tab{load(){this.webContentsView.setBackgroundColor("#00000000")'));
});

test('shell view background patch handles minified names containing $', async () => {
  const minified = shell.replaceAll('FN()', 'p$()').replace('function FN(', 'function p$(').replaceAll('k.create(', 'O$.create(');
  const { code } = await patch(minified);
  assert.ok(code.includes('this.webContentsView.setBackgroundColor(p$()),this.log=O$.create(`shell-app-'));
});

test('shell view background patch is idempotent', async () => {
  const once = await patch(shell);
  const twice = await patch(once.code);
  assert.equal(twice.code, once.code);
});

test('shell view background patch warns when Figma changes the shell view', async () => {
  const code = 'function jSe(t){let e={backgroundColor:FN(),title:V.name,show:!1}}';
  const patched = await patch(code);
  assert.equal(patched.code, code);
  assert.match(patched.stderr, /Transparent shell view pattern not found/);
});
