const { execFile } = require('node:child_process');
const { promisify } = require('node:util');
const fs = require('node:fs/promises');
const os = require('node:os');
const path = require('node:path');

const exec = promisify(execFile);
const root = path.resolve(__dirname, '../..');

async function runPatchFunction(name, code) {
  const temp = await fs.mkdtemp(path.join(os.tmpdir(), `figma ${name} `));
  try {
    const mainJs = path.join(temp, 'main.js');
    await fs.writeFile(mainJs, code);
    const result = await exec('bash', ['-e', '-c', 'source "$1/build.sh"; "$2" "$3"', name, root, name, mainJs]);
    return { ...result, code: await fs.readFile(mainJs, 'utf8') };
  } finally {
    await fs.rm(temp, { recursive: true, force: true });
  }
}

module.exports = { runPatchFunction };
