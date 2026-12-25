// The diagnostics of the server must be those of `astrac check`: the same codes, places
// and texts in the same order. One server for all files, so nothing may be left over
// from the file before. The only difference is E0106 (no main): the server says it for
// the entry of a project only.
//   node tests/lsp/compare.js [folder or file ...]
'use strict';
const { execFile } = require('child_process');
const fs = require('fs');
const path = require('path');
const { Client, ROOT, uriOf } = require('./client');

const ASTRAC = path.join(ROOT, 'build', 'self', 'astrac.exe');
const FOLDERS = ['tests/run', 'tests/runtime', 'tests/warnings', 'tests/diagnostics', 'tests/lifetime', 'tests/modules',
  'tests/std', 'selfhost', 'std', 'lsp'];

function* sources(p) {
  if (!fs.statSync(p).isDirectory()) { yield p; return; }
  for (const n of fs.readdirSync(p).sort()) {
    const f = path.join(p, n);
    if (fs.statSync(f).isDirectory()) { yield* sources(f); } else if (n.endsWith('.ast')) { yield f; }
  }
}

function check(file) {
  return new Promise((done) => {
    execFile(ASTRAC, ['check', path.relative(ROOT, file)], { cwd: ROOT, maxBuffer: 1 << 28 }, (_e, out, err) => {
      const list = [];
      const lines = (out + err).split(/\r?\n/);
      for (let i = 0; i < lines.length; i++) {
        const m = /^(error|warning)(?:\[([EW]\d+)\])?: (.*)$/.exec(lines[i]);
        const at = m && /^ +--> (.*):(\d+):(\d+)$/.exec(lines[i + 1] || '');
        if (!at) { continue; }
        const label = (/\^+ (.*)$/.exec(lines[i + 4] || '') || ['', ''])[1];
        const width = (/(\^+)/.exec(lines[i + 4] || '') || ['', ''])[1].length;
        list.push({ file: path.resolve(ROOT, at[1]), code: m[2], text: label ? `${m[3]}: ${label}` : m[3], line: Number(at[2]), col: Number(at[3]), width });
      }
      const kept = list.filter((d) => d.code !== 'E0106');
      // both stop after 100 errors; without E0106 the server has room for one more
      kept.one_more = kept.length < list.length && list.filter((d) => d.code[0] === 'E').length === 100;
      done(kept);
    });
  });
}

// characters, as the compiler counts them, from UTF-16 units
function column(lines, d) {
  const line = lines[d.range.start.line] || '';
  return [...line.slice(0, d.range.start.character)].length + 1;
}

async function main() {
  const args = process.argv.slice(2);
  const files = [];
  for (const f of args.length ? args : FOLDERS) { files.push(...sources(path.resolve(ROOT, f))); }
  const expected = new Map();
  let next = 0;
  await Promise.all(Array.from({ length: 8 }, async () => {
    while (next < files.length) { const f = files[next++]; expected.set(f, await check(f)); }
  }));
  const c = new Client();
  await c.start([]);
  let bad = 0;
  let total = 0;
  for (const f of files) {
    const text = fs.readFileSync(f);
    c.open(f, text.toString('utf8'));
    await c.diagnosed(f);
    await c.request('astra/status', {});
    const got = [];
    for (const [uri, p] of c.diagnostics) {
      if (!p.diagnostics.length) { continue; }
      const file = path.resolve(decodeURIComponent(uri.replace('file:///', '')));
      const src = fs.readFileSync(file, 'utf8').replace(/^\uFEFF/, '').split(/\r\n|\n|\r/);
      for (const d of p.diagnostics) {
        got.push({ file, code: d.code, text: d.message, line: d.range.start.line + 1, col: column(src, d) });
      }
    }
    // the server names files from the folder of the program
    const folder = path.relative(ROOT, path.dirname(f)) + path.sep;
    for (const d of expected.get(f)) { d.text = d.text.split(folder).join(''); }
    // the compiler reports in the order of modules, the server by file
    const show = (list) => list.map((d) => `${path.relative(ROOT, d.file).toLowerCase()}:${d.line}:${d.col} ${d.code} ${d.text}`);
    const want = show(expected.get(f)).sort();
    const have = show(got).sort();
    total += want.length;
    if (expected.get(f).one_more) {
      // the first error the compiler did not come to, and the warnings before it
      const more = have.filter((h) => !want.includes(h));
      if (more.filter((h) => / E\d+ /.test(h)).length === 1) { for (const h of more) { have.splice(have.indexOf(h), 1); } }
    }
    if (JSON.stringify(want) !== JSON.stringify(have)) {
      bad++;
      if (bad <= 10) {
        console.log(`DIFFERENT ${path.relative(ROOT, f)}`);
        for (const w of want) { if (!have.includes(w)) { console.log(`  only astrac: ${w}`); } }
        for (const h of have) { if (!want.includes(h)) { console.log(`  only server: ${h}`); } }
      }
    }
    c.close(f);
    await c.request('astra/status', {});
  }
  if (c.bad.length || c.logs.length) { bad++; console.log('unexpected output or logs:', c.bad.slice(0, 3), c.logs.slice(0, 3)); }
  const code = await c.stop();
  if (code !== 0) { bad++; console.log(`the server ended with ${code}`); }
  console.log(`compared: ${files.length} files, ${total} diagnostics, different: ${bad}`);
  process.exit(bad ? 1 : 0);
}
main().catch((e) => { console.log(e.stack); process.exit(1); });
