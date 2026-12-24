// Times of the language server, as an editor sees them: from sending a message to
// having the answer.   node tools/bench_lsp.js [RUNS]      (default 15)
// Medians, with the fastest and the slowest run. docs/STAGE14_BENCH.txt has results.
'use strict';
const fs = require('fs');
const os = require('os');
const path = require('path');
const { execFileSync } = require('child_process');
const { Client, ROOT, SERVER } = require('../tests/lsp/client');

const RUNS = Number(process.argv[2] || 15);
const W = path.join(ROOT, 'build', 'lsp_bench');
const now = () => Number(process.hrtime.bigint()) / 1e6;
const init = { initializationOptions: { debounce: 0 } };

function line(what, times) {
  const s = times.slice().sort((a, b) => a - b);
  const m = s.length % 2 ? s[(s.length - 1) / 2] : (s[s.length / 2 - 1] + s[s.length / 2]) / 2;
  console.log(`  ${what.padEnd(46)}${m.toFixed(2).padStart(9)}${s[0].toFixed(2).padStart(9)}${s[s.length - 1].toFixed(2).padStart(9)}`);
}
function memory(c) {
  const o = execFileSync('powershell', ['-NoProfile', '-Command', `$p = Get-Process -Id ${c.child.pid}; "$($p.WorkingSet64) $($p.PrivateMemorySize64)"`]).toString().trim().split(' ');
  return o.map((x) => (Number(x) / 1048576).toFixed(1).padStart(7));
}

async function start(folders, server) {
  const t = now();
  const c = new Client(server ? { server } : {});
  await c.start(folders, init);
  return [c, now() - t];
}

// one program: `file` is open, `spot` a place with a member, `name` one with a function
async function program(title, folder, file, edit, spot, name) {
  const text = fs.readFileSync(file, 'utf8').replace(/\r\n/g, '\n');
  console.log(`\n${title}`);
  const first = [];
  for (let i = 0; i < Math.min(RUNS, 10); i++) {
    const [c] = await start([folder]);
    const t = now();
    c.open(file, text);
    await c.diagnosed(file);
    first.push(now() - t);
    await c.stop();
  }
  line('first diagnostics after opening', first);

  const [c] = await start([folder]);
  c.open(file, text);
  await c.diagnosed(file);
  await c.settle();
  let version = 2;
  const find = (s, more) => { const i = text.indexOf(s) + more; const before = text.slice(0, i).split('\n'); return { line: before.length - 1, character: before[before.length - 1].length }; };
  const type = (on) => c.change(file, version++, [{ range: { start: { line: edit, character: 0 }, end: { line: edit, character: on ? 0 : 2 } }, text: on ? 'zz' : '' }]);
  const edits = [];
  for (let i = 0; i < RUNS * 2; i++) {
    const t = now();
    type(i % 2 === 0);
    await c.diagnosed(file);
    edits.push(now() - t);
  }
  line('diagnostics after typing', edits);
  const ask = async (method, position, more) => {
    const t = now();
    await c.request(method, Object.assign({ textDocument: c.at(file, 0, 0).textDocument, position }, more));
    return now() - t;
  };
  const spots = { completion_member: find(spot, spot.length), completion_statement: { line: edit, character: 0 }, at: find(name, 1) };
  const requests = [
    ['completion after a dot', 'textDocument/completion', spots.completion_member],
    ['completion of a statement', 'textDocument/completion', spots.completion_statement],
    ['hover', 'textDocument/hover', spots.at],
    ['go to definition', 'textDocument/definition', spots.at],
    ['find references', 'textDocument/references', spots.at, { context: { includeDeclaration: true } }],
    ['outline', 'textDocument/documentSymbol', spots.at],
    ['semantic tokens', 'textDocument/semanticTokens/full', spots.at],
    ['rename (checked)', 'textDocument/rename', spots.at, { newName: 'zz_other_name' }],
    ['format document', 'textDocument/formatting', spots.at, { options: {} }],
  ];
  for (const [what, method, position, more] of requests) {
    const times = [];
    for (let i = 0; i < RUNS; i++) { times.push(await ask(method, position, more)); }
    line(what, times);
  }
  // the letter and the question about it, in one go: the analysis is part of the time
  const typed = [];
  for (let i = 0; i < RUNS * 2; i++) {
    const t = now();
    type(i % 2 === 0);
    await c.request('textDocument/completion', { textDocument: c.at(file, 0, 0).textDocument, position: spots.completion_member });
    typed.push(now() - t);
    await c.settle();
  }
  line('typing and completion together', typed);
  const symbols = [];
  let found = 0;
  for (let i = 0; i < RUNS; i++) { const t = now(); found = (await c.request('workspace/symbol', { query: '' })).length; symbols.push(now() - t); }
  line(`all symbols of the workspace (${found})`, symbols);
  console.log(`  memory: ${memory(c)[0]} MiB working set, ${memory(c)[1]} MiB private`);
  for (let i = 0; i < 1000; i++) { type(i % 2 === 0); if (i % 5 === 0) { await c.request('textDocument/documentSymbol', { textDocument: c.at(file, 0, 0).textDocument }); } }
  await c.settle();
  console.log(`  after 1000 more edits: ${memory(c)[0]} MiB working set, ${memory(c)[1]} MiB private`);
  await c.stop();
}

async function main() {
  fs.rmSync(W, { recursive: true, force: true });
  fs.mkdirSync(path.join(W, 'many', 'src'), { recursive: true });
  fs.mkdirSync(path.join(W, 'small'), { recursive: true });
  fs.mkdirSync(path.join(W, 'large'), { recursive: true });
  console.log(`${os.cpus()[0].model.trim()}, ${os.cpus().length} threads, ${(os.totalmem() / 2 ** 30).toFixed(0)} GiB, Windows ${os.release()}, Node ${process.version}`);
  console.log(`${RUNS} runs. Milliseconds:`.padEnd(48) + '   median  fastest  slowest');

  console.log('\nstart (process, initialize, answer)');
  const cold = [];
  for (let i = 0; i < Math.min(RUNS, 10); i++) {          // a file Windows has never run before
    const dir = path.join(W, `cold${i}`, 'self');
    fs.mkdirSync(dir, { recursive: true });
    fs.cpSync(path.join(ROOT, 'std'), path.join(W, `cold${i}`, 'std'), { recursive: true });
    const exe = path.join(dir, 'astra-lsp.exe');
    fs.copyFileSync(SERVER, exe);
    const [c, t] = await start([], exe);
    cold.push(t);
    await c.stop();
  }
  line('a program file that never ran before', cold);
  const warm = [];
  for (let i = 0; i < RUNS; i++) { const [c, t] = await start([]); warm.push(t); await c.stop(); }
  line('again', warm);

  const small = path.join(W, 'small', 'main.ast');
  fs.writeFileSync(small, `#use std.math\nstruct Point { Int x; Int y; }\nprocess length(Point p) -> Float { return math.sqrt(p.x * p.x + p.y * p.y + 0.0); }\nprocess main() {\n    Point p;\n    p.x = 3;\n\n    io.println(length(p));\n}\n`);
  await program('small: 9 lines and std.math', path.join(W, 'small'), small, 6, 'p.', 'length(Point');

  // 60 modules that import each other, 10,000 lines
  for (let m = 0; m < 60; m++) {
    let t = m > 0 ? `#use "m${m - 1}.ast"\n` : '';
    if (m > 9) { t += `#use "m${m - 10}.ast"\n`; }
    for (let f = 0; f < 18; f++) {
      const call = m > 0 && f % 3 === 0 ? `m${m - 1}.f${m - 1}_${f}(a, b)` : 'a * b';
      t += `// Adds things up, number ${f}.\npub process f${m}_${f}(Int a, Int b) -> Int {\n    Int sum = ${call};\n    for (Int i = 0; i < b; i++) {\n        if (i % 3 == 0) { sum += i; }\n        else { sum -= a; }\n    }\n    return sum;\n}\n`;
    }
    fs.writeFileSync(path.join(W, 'many', 'src', `m${m}.ast`), t);
  }
  fs.writeFileSync(path.join(W, 'many', 'astra.toml'), '[package]\nname = "many"\n');
  const many = path.join(W, 'many', 'src', 'main.ast');
  fs.writeFileSync(many, '#use "m59.ast"\nstruct P { Int x; }\nprocess main() {\n    P p;\n    p.x = 1;\n\n    io.println(m59.f59_0(p.x, 2));\n}\n');
  await program('project: 61 modules, 10,000 lines', path.join(W, 'many'), many, 5, 'p.', 'f59_0(');

  const large = path.join(W, 'large', 'compiler.ast');
  const text = fs.readdirSync(path.join(ROOT, 'selfhost')).filter((n) => n.endsWith('.ast')).sort().map((n) => fs.readFileSync(path.join(ROOT, 'selfhost', n), 'utf8')).join('').replace(/\r/g, '');
  fs.writeFileSync(large, text);
  const n = text.split('\n').length;
  await program(`one file: the compiler written in Astra, ${n} lines`, path.join(W, 'large'), large, text.split('\n').findIndex((l) => l.startsWith('process ')), 'FNS[f].', 'intern(String');
}
main().catch((e) => { console.error(e); process.exit(1); });
