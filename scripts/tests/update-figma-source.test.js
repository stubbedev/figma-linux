const { test, before, after } = require('node:test');
const assert = require('node:assert/strict');
const { execFile } = require('node:child_process');
const { promisify } = require('node:util');
const crypto = require('node:crypto');
const fs = require('node:fs/promises');
const os = require('node:os');
const path = require('node:path');

const exec = promisify(execFile);
const script = path.resolve(__dirname, '../update-figma-source.sh');
const pinned = { version: '126.12.8', url: 'https://desktop.figma.com/win/build/Figma-126.12.8-full.nupkg',
  hash: 'sha256-zXC+uptU7qlCyrsg06S0BTY3lt6D5GvbwADDLLUJwe4=', electron: '44.11.5' };
let temp;

async function nupkg(name, exeContents) {
  const dir = await fs.mkdtemp(path.join(temp, 'pkg '));
  await fs.mkdir(path.join(dir, 'lib/net45'), { recursive: true });
  await fs.writeFile(path.join(dir, 'lib/net45/Figma.exe'), exeContents);
  const file = path.join(temp, name);
  await exec('7z', ['a', '-tzip', file, 'lib'], { cwd: dir });
  return file;
}

async function installer(version) {
  const dir = await fs.mkdtemp(path.join(temp, 'installer '));
  await fs.writeFile(path.join(dir, `Figma-${version}-full.nupkg`), 'nested package');
  const file = path.join(dir, 'FigmaSetup.exe');
  await exec('7z', ['a', '-tzip', file, `Figma-${version}-full.nupkg`], { cwd: dir });
  return file;
}

async function update(latest, fixture) {
  const dir = await fs.mkdtemp(path.join(temp, 'run '));
  const source = path.join(dir, 'source.json');
  await fs.writeFile(source, JSON.stringify(pinned, null, 2) + '\n');
  await fs.mkdir(path.join(dir, 'work'));
  const run = exec('bash', ['-c', `source "$1"
    figma_fetch_manifest_version() { echo 'The RELEASES manifest must not decide the version' >&2; return 1; }
    figma_download_installer() {
      case $1 in
        https://desktop.figma.com/win/FigmaSetup.exe) cp -- "$INSTALLER" "$2" ;;
        "https://desktop.figma.com/win/build/Figma-$LATEST-full.nupkg")
          [[ -n $FIXTURE ]] || { echo 'Unexpected package download' >&2; return 1; }
          cp -- "$FIXTURE" "$2" ;;
        *) echo "Unexpected download: $1" >&2; return 1 ;;
      esac
    }
    update_figma_source "$2" "$3"`, 'test', script, source, path.join(dir, 'work')],
  { env: { ...process.env, LATEST: latest, FIXTURE: fixture ?? '', INSTALLER: await installer(latest) } });
  return { run, read: async () => JSON.parse(await fs.readFile(source, 'utf8')) };
}

before(async () => { temp = await fs.mkdtemp(path.join(os.tmpdir(), 'figma source ')); });
after(async () => { await fs.rm(temp, { recursive: true, force: true }); });

test('the installer release pins its version, versioned URL, hash and embedded Electron', async () => {
  const fixture = await nupkg('Figma-127.0.0-full.nupkg', 'MZ... Chrome/150.0 Electron/45.1.2 Safari/537.36 ...');
  const { run, read } = await update('127.0.0', fixture);
  const { stdout } = await run;
  const digest = crypto.createHash('sha256').update(await fs.readFile(fixture)).digest('base64');
  assert.deepEqual(await read(), {
    version: '127.0.0', url: 'https://desktop.figma.com/win/build/Figma-127.0.0-full.nupkg',
    hash: `sha256-${digest}`, electron: '45.1.2',
  });
  assert.match(stdout, /Updated Figma 126\.12\.8 -> 127\.0\.0 \(Electron 45\.1\.2\)/);
});

test('the current release downloads no package and leaves the pin alone', async () => {
  const { run, read } = await update('126.12.8');
  await run;
  assert.deepEqual(await read(), pinned);
});

test('a release without a detectable Electron version fails and keeps the pin', async () => {
  const fixture = await nupkg('Figma-127.0.1-full.nupkg', 'no user agent here');
  const { run, read } = await update('127.0.1', fixture);
  await assert.rejects(run, /No Electron version found/);
  assert.deepEqual(await read(), pinned);
});
