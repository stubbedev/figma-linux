const { test } = require('node:test');
const assert = require('node:assert/strict');
const { runPatchFunction } = require('./patch-function');

const patch = code => runPatchFunction('patch_command_line_args', code);

const handler = 'async handleCommandLineArgs(e){let n=e.slice(1),i=[],s=process.platform==="linux";for(let r=0;r<n.length;r++){let o=n[r];if(!(!Xt.app.isPackaged&&/(?:^|[/\\\\])electron\\.js$/.test(o))){if(s&&o.startsWith("-")){!o.includes("=")&&r+1<n.length&&!n[r+1].startsWith("-")&&r++;continue}i.push(o)}}for(let r of i)if(nr(r,{isExternalOpen:!0}))return!0;for(let r of i)if(eJ.default.statSync(r,{throwIfNoEntry:!1})&&await LA(r))return!0;return!1}';

function candidates(code, argv) {
  const cls = new Function('Xt', 'nr', 'eJ', 'LA', `return class{${code}}`);
  const seen = [];
  const instance = new (cls({ app: { isPackaged: true } }, arg => { seen.push(arg); return false; },
    { default: { statSync: () => false } }, async () => false))();
  return instance.handleCommandLineArgs(argv).then(() => seen);
}

test('app.asar in Electron argv is not opened as a file or URL', async () => {
  const { code } = await patch(handler);
  const argv = ['/opt/figma/electron', '--no-sandbox', '--disable-features=CustomTitlebar', '/opt/figma/resources/app.asar', 'figma://file/abc'];
  assert.deepEqual(await candidates(handler, argv), ['/opt/figma/resources/app.asar', 'figma://file/abc']);
  assert.deepEqual(await candidates(code, argv), ['figma://file/abc']);
});

test('command line patch is idempotent', async () => {
  const once = await patch(handler);
  const twice = await patch(once.code);
  assert.equal(twice.code, once.code);
});

test('command line patch fails the build when Figma changes the handler', async () => {
  await assert.rejects(patch('async handleCommandLineArgs(e){return!1}'), /handleCommandLineArgs pattern not found/);
});
