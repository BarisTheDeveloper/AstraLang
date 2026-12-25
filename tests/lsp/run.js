// Tests of the language server (docs/LSP.md), over its real protocol.
//   node tests/lsp/run.js [--verbose] [name ...]
// Everything happens in build/lsp_tmp/. Nothing needs a network or another package.
// In sources `$1` to `$9` and `$A` to `$F` mark a position; the marks are taken out before use.
'use strict';
const fs = require('fs');
const path = require('path');
const { execFileSync, spawnSync } = require('child_process');
const { Client, ROOT, SERVER, uriOf, pathOf } = require('./client');

const W = path.join(ROOT, 'build', 'lsp_tmp');
const ASTRA = path.join(ROOT, 'build', 'astra.exe');
const verbose = process.argv.includes('--verbose');
const only = process.argv.slice(2).filter((a) => !a.startsWith('--'));
let pass = 0;
let fail = 0;

function ok(name, good, detail) {
  if (good) { pass++; if (verbose) { console.log(`ok   lsp/${name}`); } return; }
  fail++;
  console.log(`FAIL lsp/${name}`);
  if (detail !== undefined) { console.log('     ' + (typeof detail === 'string' ? detail : JSON.stringify(detail)).slice(0, 1200)); }
}
function same(name, got, want) {
  ok(name, JSON.stringify(got) === JSON.stringify(want), `want ${JSON.stringify(want)}\n     got  ${JSON.stringify(got)}`);
}

// write a file whose text has marks; -> { file, text, at: { 1: {line, character} } }
function source(name, marked) {
  const at = {};
  let text = '';
  let rest = marked;
  let m;
  while ((m = /\$([\dA-F])/.exec(rest))) {
    text += rest.slice(0, m.index);
    const lines = text.split('\n');
    at[m[1]] = { line: lines.length - 1, character: lines[lines.length - 1].length };
    rest = rest.slice(m.index + 2);
  }
  text += rest;
  const file = path.join(W, name);
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, text);
  return { file, text, at, uri: uriOf(file) };
}
const doc = (s, mark, more) => Object.assign({ textDocument: { uri: s.uri }, position: s.at[mark] }, more || {});
const codes = (d) => d.diagnostics.map((x) => x.code);
const labels = (r) => r.items.map((i) => i.label);
const span = (r) => `${r.start.line}:${r.start.character}-${r.end.line}:${r.end.character}`;
function apply(text, edits) {
  const lines = [0];
  for (let i = 0; i < text.length; i++) { if (text[i] === '\n') { lines.push(i + 1); } }
  const off = (p) => lines[p.line] + p.character;
  for (const e of edits.slice().sort((a, b) => off(b.range.start) - off(a.range.start))) {
    text = text.slice(0, off(e.range.start)) + e.newText + text.slice(off(e.range.end));
  }
  return text;
}
async function session(folders, run, extra) {
  const c = new Client(extra && extra.client);
  await c.start(folders, extra && extra.init);
  try { await run(c); } finally {
    const code = await c.stop().catch(() => -1);
    ok(`${current}/clean_exit`, code === 0 && c.bad.length === 0 && c.stderr === '' && !c.strays, { code, bad: c.bad, stderr: c.stderr, strays: c.strays });
    ok(`${current}/no_failures_logged`, !c.logs.some((l) => /could not be handled|failed/.test(l)), c.logs);
  }
}

const tests = {};
let current = '';

// ----------------------------------------------------------------- protocol ---
tests.protocol = async () => {
  let c = new Client();
  let r = await c.ask('textDocument/hover', {});
  same('protocol/before_initialize', r.error && r.error.code, -32002);
  c.notify('textDocument/didOpen', { textDocument: { uri: 'file:///c%3A/x.ast', version: 1, text: 'x' } });
  r = await c.start([W]);
  ok('protocol/capabilities', r.capabilities.hoverProvider && r.capabilities.renameProvider.prepareProvider && r.capabilities.textDocumentSync.change === 2
    && r.capabilities.semanticTokensProvider.full && r.serverInfo.name === 'astra-lsp', r);
  r = await c.ask('initialize', {});
  same('protocol/initialize_twice', r.error && r.error.code, -32600);
  r = await c.ask('astra/nothing', {});
  same('protocol/unknown_method', r.error && r.error.code, -32601);
  r = await c.ask('textDocument/foldingRange', {});
  same('protocol/unknown_document_method', r.error && r.error.code, -32601);
  r = await c.ask('textDocument/hover', { textDocument: { uri: 'file:///c%3A/not/open.ast' }, position: { line: 0, character: 0 } });
  same('protocol/document_not_open', r.result, null);
  same('protocol/string_id', (await c.ask('astra/status', {}, 'a "b" \u00e9')).id, 'a "b" \u00e9');
  c.notify('$/unknownNotification', {});
  c.notify('textDocument/didChange', {});
  c.notify('textDocument/didOpen', { textDocument: {} });
  c.notify('textDocument/didOpen', null);
  const a = source('protocol/a.ast', 'process main() { Int x = 1; io.println(x); }\n');
  c.open(a.file);
  r = await c.ask('textDocument/hover', { textDocument: { uri: a.uri } });
  same('protocol/position_missing', r.error && r.error.code, -32602);
  r = await c.request('textDocument/hover', { textDocument: { uri: a.uri }, position: { line: 99999, character: 99999 } });
  same('protocol/position_outside', r, null);
  r = await c.request('textDocument/hover', { textDocument: { uri: a.uri }, position: { line: -3, character: -3 } });
  ok('protocol/position_negative', r === null || r.contents, r);
  // framing: other headers, any case, parts, several at once
  const seen = [];
  c.listeners.push((m) => { if (m.id !== undefined) { seen.push(m); } });
  const body = (id) => JSON.stringify({ jsonrpc: '2.0', id, method: 'astra/status', params: {} });
  c.raw(`content-length: ${body(901).length}\r\nContent-Type: application/vscode-jsonrpc; charset=utf-8\r\n\r\n${body(901).slice(0, 10)}`);
  await new Promise((d) => setTimeout(d, 80));
  c.raw(body(901).slice(10) + `Content-Length: ${body(902).length}\r\n\r\n${body(902)}Content-Length: ${body(903).length}\r\n\r\n${body(903)}`);
  // nonsense in a message: an error each, and the server goes on
  const bad = ['{"jsonrpc":', 'no json', '[1,2]', '{"id":5}', '{"id":6,"method":7}', '"text"', '{"jsonrpc":"2.0","id":7,"method":"astra/status","params":{"a":[1,2,}', '{}', '', '[' .repeat(5000)];
  for (const b of bad) { c.raw(`Content-Length: ${Buffer.byteLength(b)}\r\n\r\n${b}`); }
  c.raw('Garbage: 1\r\nContent-Length: twelve\r\n\r\n');
  c.raw(`Content-Length: ${body(904).length}\r\n\r\n${body(904)}`);
  await new Promise((d) => { const t = setInterval(() => { if (seen.some((m) => m.id === 904)) { clearInterval(t); d(); } }, 20); });
  same('protocol/framing', [901, 902, 903, 904].map((i) => seen.some((m) => m.id === i && m.result)), [true, true, true, true]);
  const errors = seen.filter((m) => m.error).map((m) => m.error.code).sort();
  same('protocol/malformed', errors, [-32600, -32600, -32600, -32600, -32700, -32700, -32700, -32700]);
  c.strays = undefined;
  r = await c.ask('shutdown', null);
  same('protocol/shutdown', r.result, null);
  r = await c.ask('textDocument/hover', doc(a, 1));
  same('protocol/after_shutdown', r.error && r.error.code, -32600);
  c.notify('exit');
  same('protocol/exit_code', await c.closed, 0);
  same('protocol/only_messages_on_stdout', [c.bad, c.stderr], [[], '']);

  c = new Client();
  await c.start([]);
  c.notify('exit');
  same('protocol/exit_without_shutdown', await c.closed, 1);
  c = new Client();
  await c.start([]);
  c.child.stdin.end();
  same('protocol/end_of_input', await c.closed, 1);
  c = new Client();
  c.raw('Content-Length: 1000\r\n\r\n{');
  c.child.stdin.end();
  same('protocol/end_inside_message', await c.closed, 1);
};

tests.cancel = async () => session([W], async (c) => {
  const s = source('cancel/a.ast', 'process f$1() {}\nprocess main() { f(); }\n');
  c.open(s.file);
  // all in one write: the cancellation is there before the request is looked at
  const frame = (m) => { const b = JSON.stringify(Object.assign({ jsonrpc: '2.0' }, m)); return `Content-Length: ${Buffer.byteLength(b)}\r\n\r\n${b}`; };
  const wait = (id) => new Promise((d) => c.waiting.set(id, d));
  const answers = [wait(801), wait(802)];
  c.raw(frame({ id: 801, method: 'textDocument/references', params: doc(s, 1, { context: { includeDeclaration: true } }) })
    + frame({ id: 802, method: 'textDocument/hover', params: doc(s, 1) }) + frame({ method: '$/cancelRequest', params: { id: 801 } }));
  const [r1, r2] = await Promise.all(answers);
  same('cancel/cancelled', r1.error && r1.error.code, -32800);
  ok('cancel/others_answered', r2.result && r2.result.contents, r2);
});

// --------------------------------------------------------------- documents ---
tests.documents = async () => session([W], async (c) => {
  const s = source('documents/a.ast', 'process main() {\n    Int x = 1;\n    io.println(x);\n}\n');
  c.open(s.file, s.text, 5);
  let d = await c.diagnosed(s.file);
  same('documents/valid', [d.version, d.diagnostics], [5, []]);
  c.change(s.file, 6, [{ range: { start: { line: 2, character: 15 }, end: { line: 2, character: 16 } }, text: 'yy' }]);
  d = await c.diagnosed(s.file);
  same('documents/incremental', [d.version, codes(d), span(d.diagnostics[0].range)], [6, ['E0102', 'W0001'], '2:15-2:17']);
  same('documents/fields', [d.diagnostics[0].severity, d.diagnostics[0].source, d.diagnostics[1].severity], [1, 'Astra', 2]);
  // an older version is ignored
  c.change(s.file, 4, 'nonsense');
  c.change(s.file, 6, 'nonsense');
  await c.settle();
  same('documents/stale', codes(c.diagnostics.get(s.uri)), ['E0102', 'W0001']);
  ok('documents/stale_logged', c.logs.length === 2, c.logs);
  // several changes in one message, each on the result of the one before
  c.change(s.file, 7, [
    { range: { start: { line: 2, character: 15 }, end: { line: 2, character: 17 } }, text: 'x' },
    { range: { start: { line: 1, character: 0 }, end: { line: 1, character: 0 } }, text: '    // \u00e4\u20ac\ud83d\ude00\n' },
    { range: { start: { line: 1, character: 11 }, end: { line: 1, character: 11 } }, text: '!' },
    { range: { start: { line: 3, character: 15 }, end: { line: 3, character: 16 } }, text: 'x + z' },
  ]);
  d = await c.diagnosed(s.file);
  same('documents/several_changes', [codes(d), span(d.diagnostics[0].range)], [['E0102'], '3:19-3:20']);
  // full text again: the errors go away
  c.change(s.file, 8, s.text);
  d = await c.diagnosed(s.file);
  same('documents/cleared', d.diagnostics, []);
  // UTF-16 columns behind characters of several bytes, CRLF and lone CR
  const u = 'process main() {\r\n    io.println("\u00e4\u20ac\ud83d\ude00", 1); io.println(q);\r    io.println(r);\r\n}\r\n';
  c.change(s.file, 9, u);
  d = await c.diagnosed(s.file);
  const line = u.split(/\r\n|\r/)[1];
  same('documents/utf16', [d.diagnostics.filter((x) => x.code === 'E0102').map((x) => span(x.range))],
    [[`1:${line.indexOf('q)')}-1:${line.indexOf('q)') + 1}`, '2:15-2:16']]);
  // deleting everything
  c.change(s.file, 10, '');
  d = await c.diagnosed(s.file);
  same('documents/empty', d.diagnostics, []);
  // closing goes back to the file and takes the diagnostics away
  c.change(s.file, 11, 'process main() { x = 1; }');
  await c.diagnosed(s.file, (p) => p.diagnostics.length === 1);
  c.close(s.file);
  d = await c.diagnosed(s.file);
  same('documents/close', d.diagnostics, []);

  // two documents: the one that is not saved counts for the other
  const lib = source('documents/lib.ast', 'pub process one() -> Int { return 1; }\n');
  const use = source('documents/use.ast', '#use "lib.ast"\nprocess main() { io.println(one()); }\n');
  c.open(use.file);
  d = await c.diagnosed(use.file);
  same('documents/imports', d.diagnostics, []);
  c.open(lib.file);
  await c.diagnosed(lib.file);
  c.change(lib.file, 2, 'pub process uno() -> Int { return 1; }\n');
  d = await c.diagnosed(use.file);
  same('documents/unsaved_import', codes(d), ['E0103']);
  c.close(lib.file);
  d = await c.diagnosed(use.file);
  same('documents/closed_import', d.diagnostics, []);
  // the file changes on the disk
  fs.writeFileSync(lib.file, 'process one() -> Int { return 1; }\n');
  c.notify('workspace/didChangeWatchedFiles', { changes: [{ uri: lib.uri, type: 2 }] });
  d = await c.diagnosed(use.file);
  same('documents/changed_on_disk', codes(d), ['E0128']);
  fs.unlinkSync(lib.file);
  c.notify('workspace/didChangeWatchedFiles', { changes: [{ uri: lib.uri, type: 3 }] });
  d = await c.diagnosed(use.file, (p) => p.diagnostics[0].code === 'E0127');
  ok('documents/deleted_import', d.diagnostics[0].message.includes("cannot read 'lib.ast'"), d);
  // a document that was never saved
  c.notify('textDocument/didOpen', { textDocument: { uri: 'untitled:Untitled-1', languageId: 'astra', version: 1, text: 'process main() { Int a = "x"; }' } });
  await c.settle();
  same('documents/untitled', c.diagnostics.get('untitled:Untitled-1').diagnostics.map((x) => x.code), ['E0101', 'W0001']);
  const fresh = path.join(W, 'documents', 'never saved \u00e4 #1.ast');
  c.open(fresh, 'process main() { b = 1; }');
  d = await c.diagnosed(fresh);
  same('documents/new_file', codes(d), ['E0102']);
  fs.writeFileSync(fresh, 'process main() { b = 1; }');
  c.notify('textDocument/didSave', { textDocument: { uri: uriOf(fresh) } });
  c.change(fresh, 2, 'process main() { }');
  d = await c.diagnosed(fresh);
  same('documents/new_file_saved', d.diagnostics, []);
});

tests.diagnostics = async () => session([W], async (c) => {
  const cases = {
    lexical: ['process main() { Int a = 1 @ 2; }', 'E0001'],
    unterminated: ['process main() { io.println("abc); }', 'E0002'],
    comment: ['process main() { } /* no end', 'E0003'],
    syntax: ['process main() { Int = 5; }', 'E0100'],
    missing_brace: ['process main() { if (true) { io.println(1); }', 'E0100'],
    type: ['process main() { Int _a = "x"; }', 'E0101'],
    variable: ['process main() { io.println(a); }', 'E0102'],
    function: ['process main() { f(); }', 'E0103'],
    constant: ['const Int A = 1; process main() { A = 2; }', 'E0104'],
    duplicate: ['process main() { Int _a; Int _a; }', 'E0105'],
    condition: ['process main() { if (1) { } }', 'E0107'],
    return_type: ['process f() -> Int { return "x"; } process main() { f(); }', 'E0108'],
    arguments: ['process f(Int a) -> Int { return a; } process main() { f(1, 2); }', 'E0109'],
    unknown_type: ['process main() { Foo _a; }', 'E0111'],
    field: ['struct P { Int x; } process main() { P p; p.y = 1; }', 'E0112'],
    escape: ['process f() -> Ptr[Int] { Int a; return &a; } process main() { f(); }', 'E0120'],
    module: ['#use "none.ast"\nprocess main() { }', 'E0127'],
    std_module: ['#use std.nothing\nprocess main() { }', 'E0127'],
    package_without_project: ['#use json\nprocess main() { }', 'E0127'],
    visibility: ['#use "vis.ast"\nprocess main() { hidden(); }', 'E0128'],
    itself: ['#use "diag.ast"\nprocess main() { }', 'E0129'],
    unused: ['process main() { Int a = 1; }', 'W0001'],
    missing_return: ['process f(Int a) -> Int { if (a > 1) { return 2; } } process main() { f(1); }', 'W0002'],
  };
  source('diag/vis.ast', 'process hidden() { }\n');
  const s = source('diag/diag.ast', 'process main() { }\n');
  c.open(s.file);
  await c.diagnosed(s.file);
  let v = 2;
  for (const [name, [text, code]] of Object.entries(cases)) {
    c.change(s.file, v++, text);
    const d = await c.diagnosed(s.file);
    same(`diagnostics/${name}`, [...new Set(codes(d))], [code]);
  }
  // a missing return is no unused code: it is not shown faded
  c.change(s.file, v++, 'process f() -> Int { }\nprocess main() { Int a = f(); }');
  const w = (await c.diagnosed(s.file)).diagnostics;
  same('diagnostics/warnings', w.map((x) => [x.code, x.severity, x.tags, x.message.split(':')[0], span(x.range)]),
    [['W0002', 2, undefined, 'missing return', '0:8-0:9'], ['W0001', 2, [1], 'unused variable', '1:21-1:22']]);
  // what is said is not said again, and goes when it is right
  c.change(s.file, v++, 'process main() { }');
  await c.diagnosed(s.file, (d) => d.diagnostics.length === 0);
  // nothing is built
  same('diagnostics/no_output', fs.readdirSync(path.join(W, 'diag')).sort(), ['diag.ast', 'vis.ast']);
  // errors inside an imported file are shown there, and taken back
  const lib = source('diag/inner.ast', 'pub process f() -> Int { return x; }\n');
  c.change(s.file, v++, '#use "inner.ast"\nprocess main() { f(); }');
  let d = await c.diagnosed(lib.file);
  same('diagnostics/in_import', [codes(d), codes(c.diagnostics.get(s.uri))], [['E0102'], []]);
  c.change(s.file, v++, 'process main() { }');
  d = await c.diagnosed(lib.file);
  same('diagnostics/import_gone', d.diagnostics, []);
  // a ring of imports
  const r1 = source('diag/r1.ast', '#use "r2.ast"\nprocess main() { }\n');
  const r2 = source('diag/r2.ast', '#use "r1.ast"\n');
  c.open(r1.file);
  d = await c.diagnosed(r2.file);
  ok('diagnostics/ring', codes(d)[0] === 'E0129' && d.diagnostics[0].message.includes('r1.ast:1 -> r2.ast:1 -> r1.ast'), d);
});

// --------------------------------------------------------------------- let ---
tests.let = async () => session([W], async (c) => {
  const s = source('let/main.ast', `struct P { Int left; }
const LIMIT = 3;
process make() -> P { P p; return p; }
process main() {
    let $1count = LIMIT * 2;
    let $2p = make();
    p.$3left = $4count;
    let $5
}
`);
  c.open(s.file);
  const hover = async (n) => JSON.stringify(await c.request('textDocument/hover', doc(s, n)));
  ok('let/hover', (await hover(1)).includes('Int count') && (await hover(2)).includes('P p') && (await hover(4)).includes('Int count'), [await hover(1), await hover(2)]);
  same('let/members', labels(await c.request('textDocument/completion', doc(s, 3))), ['left']);
  same('let/new_name', labels((await c.request('textDocument/completion', doc(s, 5))) || { items: [] }), []);
  same('let/references', (await c.request('textDocument/references', doc(s, 1, { context: { includeDeclaration: true } }))).length, 2);
});

// ---------------------------------------------------------------- for each ---
tests.for_each = async () => session([W], async (c) => {
  const s = source('each/main.ast', `struct P { Int left; }
struct Q { P[2] ps; Int n; }
process main() {
    Q q;
    Int k = 0;
    for each ($1one, $2at in $6q.ps) {
        io.println(one.$3left, $4at);
    }
    for each (c in "ab") { io.println($5c); }
    for each (y in q.$7ps[k].left) { }
    $8
}
`);
  c.open(s.file);
  await c.diagnosed(s.file, (d) => codes(d).includes('E0113'));
  const hover = async (n) => JSON.stringify(await c.request('textDocument/hover', doc(s, n)));
  const found = async (n) => (await c.request('textDocument/references', doc(s, n, { context: { includeDeclaration: true } }))).length;
  ok('for_each/hover', (await hover(1)).includes('P one') && (await hover(2)).includes('Int at') && (await hover(4)).includes('Int at') && (await hover(5)).includes('Char c')
    && (await hover(6)).includes('Q q'), [await hover(1), await hover(2), await hover(4), await hover(5), await hover(6)]);
  same('for_each/members', labels(await c.request('textDocument/completion', doc(s, 3))), ['left']);
  same('for_each/values', labels(await c.request('textDocument/completion', doc(s, 7))), ['ps', 'n']);
  same('for_each/references', [await found(1), await found(2), await found(6), await found(5)], [2, 2, 3, 2]);
  const names = labels(await c.request('textDocument/completion', doc(s, 8)));
  ok('for_each/scope', names.includes('q') && names.includes('for each') && !names.includes('one') && !names.some((x) => x.startsWith('_')), names);
  // unfinished
  for (const [i, t] of ['for each (', 'for each (x', 'for each (x in', 'for each (x in q.$1', 'for each (x, ', 'for each (x, i in q.ps', 'for each (x in q.ps) {', 'for each (x in q.ps) { io.println(x.$1', 'for each (Int x in ) { x'].entries()) {
    const h = source(`each/half${i}.ast`, `struct P { Int left; }\nstruct Q { P[2] ps; Int n; }\nprocess main() {\n    Q q;\n    ${t}\n}\n`);
    c.open(h.file);
    const d = await c.diagnosed(h.file, (x) => x.diagnostics.length > 0);
    ok(`for_each/half_${i}`, codes(d)[0] === 'E0100', d);
    if (h.at[1]) { same(`for_each/half_members_${i}`, labels(await c.request('textDocument/completion', doc(h, 1))), i === 3 ? ['ps', 'n'] : ['left']); }
  }
});

// ----------------------------------------------------------- lists of values ---
tests.arrays = async () => session([W], async (c) => {
  const s = source('arrays/main.ast', `struct P { Int left; }
const DAYS = [31, 28];
process add(Int[2] v, Int n) -> Int { return v[0] + n; }
process main() {
    P p;
    let $1all = [p, p];
    io.println(add([p.$2left, 2], $3DAYS[0]), all[1].left);
}
`);
  c.open(s.file);
  const hover = async (n) => JSON.stringify(await c.request('textDocument/hover', doc(s, n)));
  ok('arrays/hover', (await hover(1)).includes('P[2] all') && (await hover(2)).includes('Int left') && (await hover(3)).includes('DAYS = [31, 28]'), [await hover(1), await hover(2), await hover(3)]);
  same('arrays/members', labels(await c.request('textDocument/completion', doc(s, 2))), ['left']);
  same('arrays/signature', (await c.request('textDocument/signatureHelp', doc(s, 3))).activeParameter, 1);
  same('arrays/references', (await c.request('textDocument/references', doc(s, 2, { context: { includeDeclaration: true } }))).length, 3);
});

// ------------------------------------------------------------- joining text ---
tests.text_join = async () => session([W], async (c) => {
  const s = source('join/main.ast', `process main() {
    String who = "Ada";
    String $1line = "Hi " + who + 1 + 2.5 + true + 'c';
    $2line += $3who + 1;
    io.println(line);$4
}
`);
  const seen = c.diagnosed(s.file);
  c.open(s.file);
  same('text_join/no_problems', codes(await seen), []);
  // what the checker puts in for + is nobody's to see
  const l = labels(await c.request('textDocument/completion', doc(s, 4)));
  ok('text_join/completion', l.includes('line') && l.includes('main') && !l.some((x) => x.startsWith('__')), l);
  same('text_join/symbols', (await c.request('textDocument/documentSymbol', { textDocument: { uri: s.uri } })).map((x) => x.name), ['main']);
  ok('text_join/hover', /String line/.test(JSON.stringify(await c.request('textDocument/hover', doc(s, 2)))));
  ok('text_join/hover_operand', /String who/.test(JSON.stringify(await c.request('textDocument/hover', doc(s, 3)))));
  // inside `${}` everything works as outside; in the text nothing is offered
  const v = source('join/values.ast', `struct P { Int left; }
process main() {
    String who = "Ada"; P p;
    io.println("a $1b \${$2who} c$3 \${p.$4left}"$5);
}
`);
  const clean = c.diagnosed(v.file);
  c.open(v.file);
  same('text_values/no_problems', codes(await clean), []);
  const offered = async (n) => labels((await c.request('textDocument/completion', doc(v, n))) || { items: [] });
  same('text_values/in_the_text', [await offered(1), await offered(3)], [[], []]);
  ok('text_values/value', (await offered(2)).includes('who') && !(await offered(2)).includes('if'), await offered(2));
  same('text_values/member', await offered(4), ['left']);
  ok('text_values/hover', /String who/.test(JSON.stringify(await c.request('textDocument/hover', doc(v, 2)))));
  same('text_values/references', (await c.request('textDocument/references', doc(v, 2, { context: { includeDeclaration: true } }))).length, 2);
  // half typed
  const h = source('join/half.ast', 'process main() {\n    String who = "Ada";\n    io.println("a ${wh$1}");\n    io.println("b ${wh$2");\n    Int n = 1; io.println(n$3);\n}\n');
  c.open(h.file);
  for (const n of [1, 2]) { const l2 = labels(await c.request('textDocument/completion', doc(h, n))); ok(`text_values/half_${n}`, l2.includes('who'), l2); }
  ok('text_values/behind_half', labels(await c.request('textDocument/completion', doc(h, 3))).includes('n'));
  same('text_join/references', (await c.request('textDocument/references', doc(s, 1, { context: { includeDeclaration: true } }))).length, 3);
});

// --------------------------------------------------------- enum and switch ---
tests.enums = async () => session([W], async (c) => {
  source('enums/paint.ast', `// What is painted.
pub enum Ink { Black, White = 9 }
enum Hidden { One }
pub process next(Ink i) -> Ink { return i; }
`);
  const s = source('enums/main.ast', `#use "paint.ast"
// A colour.
enum $1Color {
    // Like blood.
    $2Red,
    Green = 5,  // Like grass.
    Blue
}
struct P { Color ink; }
process main() {
    Color c = $3Color.$4Red;
    P p;
    p.ink = Color.Blue;
    paint.Ink i = paint.$5Ink.$6White;
    switch (p.$7ink) {
        case Red: Int one = 1; io.println(one);
        case $8Green, Blue: $9io.println(c);
    }
    io.println(Color.Red, paint.next(i), "\${p.ink}");
}
`);
  c.open(s.file);
  same('enums/no_problems', codes(await c.diagnosed(s.file, () => true)), []);
  const hover = async (n) => (await c.request('textDocument/hover', doc(s, n))).contents.value;
  const list = async (n) => labels(await c.request('textDocument/completion', doc(s, n)));
  const found = async (n) => (await c.request('textDocument/references', doc(s, n, { context: { includeDeclaration: true } }))).length;
  const h = [await hover(1), await hover(2), await hover(8), await hover(6)];
  ok('enums/hover', h[0].includes('enum Color {') && h[0].includes('enum in') && h[0].includes('A colour.'), h[0]);
  ok('enums/hover_value', h[1].includes('Color.Red = 0') && h[1].includes('value of Color') && h[1].includes('Like blood.') && !h[1].includes('grass'), h[1]);
  ok('enums/hover_case', h[2].includes('Color.Green = 5') && h[2].includes('Like grass.'), h[2]);
  ok('enums/hover_module', h[3].includes('Ink.White = 9'), h[3]);
  same('enums/references', [await found(1), await found(4), await found(8)], [6, 4, 2]);
  same('enums/definition', (await c.request('textDocument/definition', doc(s, 8))).range.start.line, 5);
  same('enums/values', await list(4), ['Red', 'Green', 'Blue']);
  same('enums/values_of_a_module', await list(6), ['Black', 'White']);
  same('enums/module', (await list(5)).sort(), ['Ink', 'next']);
  let l = await list(8);
  same('enums/case', l.slice(0, 3), ['Red', 'Green', 'Blue']);
  l = await list(9);
  ok('enums/statement', ['switch', 'case', 'default', 'c', 'p'].every((x) => l.includes(x)) && !l.includes('one') && !l.some((x) => x.startsWith('_') || x.includes('.')), l);
  const o = await c.request('textDocument/documentSymbol', { textDocument: { uri: s.uri } });
  same('enums/outline', o.map((x) => [x.name, x.kind]), [['paint.ast', 2], ['Color', 10], ['P', 23], ['main', 12]]);
  same('enums/outline_values', o[1].children.map((x) => [x.name, x.kind, x.detail]), [['Red', 22, '0'], ['Green', 22, '5'], ['Blue', 22, '6']]);
  const r = await c.request('textDocument/rename', doc(s, 2, { newName: 'Crimson' }));
  const text = apply(s.text, r.documentChanges[0].edits);
  ok('enums/rename', text.includes('case Crimson:') && text.includes('Color.Crimson;') && text.includes('Color.Crimson,') && !text.includes('Red'), text);
  ok('enums/rename_taken', !!(await c.ask('textDocument/rename', doc(s, 2, { newName: 'Blue' }))).error);
  const half = ['Color a = Color.$1', 'Color a = Color.$1;', 'io.println(Color.$1', 'switch (c) { case $1', 'switch (c) { case $1 }', 'switch (c) { case Red, $1', 'switch (c) { case Color.$1', 'switch (c) { case Red: io.println(1); case $1\n        case Blue: }',
    'switch (', 'switch (c', 'switch (c) ', 'switch (c) {', 'switch (c) { case Red', 'switch (c) { default', 'switch (c) { case Red: ', 'switch (c) { io', 'if (c == Color.$1'];
  for (let i = 0; i < half.length; i++) {
    const f = source(`enums/half${i}.ast`, `enum Color { Red, Blue }\nprocess main() {\n    Color c;\n    ${half[i]}\n}\n`);
    c.open(f.file);
    const d = await c.diagnosed(f.file, (x) => x.diagnostics.length > 0);
    ok(`enums/half_${i}`, d.diagnostics.length > 0, d);
    if (f.at[1]) { l = labels(await c.request('textDocument/completion', doc(f, 1))); same(`enums/half_values_${i}`, l.slice(0, 2), ['Red', 'Blue']); }
  }
  for (const t of ['enum', 'enum $1', 'enum E', 'enum E {', 'enum E { A', 'enum E { A =', 'enum E { A, ', 'enum E { A = 1 B }', 'enum E { }']) {
    const f = source(`enums/top${half.length++}.ast`, `${t}\nprocess main() { io.println(1); }\n`);
    c.open(f.file);
    const d = await c.diagnosed(f.file, (x) => x.diagnostics.length > 0);
    ok(`enums/top_${t}`, codes(d)[0] === 'E0100', d);
    if (f.at[1]) { same('enums/new_name', labels((await c.request('textDocument/completion', doc(f, 1))) || { items: [] }), []); }
    ok(`enums/top_outline_${t}`, Array.isArray(await c.request('textDocument/documentSymbol', { textDocument: { uri: f.uri } })));
  }
});

// ---------------------------------------------------------------- generics ---
tests.generics = async () => session([W], async (c) => {
  const s = source('generics/main.ast', `#use std.collections
// Two things.
struct $1Pair[A, B] {
    A $2first;
    B second;
    // The other way round.
    process $3swap(self) -> Pair[B, A] { return Pair[B, A].$4make(self.second, self.first); }
    process make(A a, B b) -> Pair[A, B] { Pair[A, B] p; p.first = a; p.second = b; return p; }
}
struct Point { Int x; Int y; process sum(self) -> Int { return self.x + self.y; } }
// Of two values.
process $5larger[T](T a, T b) -> T { if (a > b) { return a; } return b; }
process main() {
    $6Pair[Int, String] p = Pair[Int, String].$7make(1, "a");
    p.$9first = 2;
    Pair[String, Int] r = p.$8swap();
    io.println($Alarger[Int](1, $B2), r.first);
    collections.List[Point] ps;
    ps.$Dpush(ps[0]);
    io.println(ps[0].$Esum());
    for each (q in ps) { io.println(q.$Fx); }
    collections.List[Pair[Int, Point]] deep;
    deep[0].second.$Cx = 3;
}
`);
  c.open(s.file);
  same('generics/no_problems', codes(await c.diagnosed(s.file, () => true)), []);
  const hover = async (n) => (await c.request('textDocument/hover', doc(s, n))).contents.value;
  const list = async (n) => labels(await c.request('textDocument/completion', doc(s, n)));
  let h = await hover(6);
  ok('generics/hover_struct', h.includes('struct Pair[A, B]') && h.includes('Two things.') && h.split('process make').length === 2 && h.split('process swap').length === 2, h);
  h = await hover(8);
  ok('generics/hover_method', h.includes('process swap(self) -> Pair[B, A]\n') && h.includes('The other way round.') && h.includes('method of Pair'), h);
  h = await hover('A');
  ok('generics/hover_function', h.includes('process larger[T](T a, T b) -> T\n') && h.includes('Of two values.') && h.includes('private function in'), h);
  h = await hover(9);
  ok('generics/hover_field', h.includes('A first') && h.includes('field of Pair'), h);
  h = await hover('D');
  ok('generics/hover_library', h.includes('pub process push(self, T value)') && h.includes('method of List'), h);
  const at = { 1: 2, 6: 2, 2: 3, 9: 3, 3: 6, 8: 6, 4: 7, 7: 7, 5: 11, A: 11, E: 9, F: 9, C: 9 };
  for (const n of Object.keys(at)) same(`generics/definition_${n}`, (await c.request('textDocument/definition', doc(s, n))).range.start.line, at[n]);
  const uses = async (n) => (await c.request('textDocument/references', doc(s, n, { context: { includeDeclaration: true } }))).map((x) => x.range.start.line);
  const lines = { 1: [2, 6, 6, 7, 7, 13, 13, 15, 21], 2: [3, 6, 7, 14, 16], 3: [6, 15], 4: [6, 7, 13], 5: [11, 16] };
  for (const n of Object.keys(lines)) same(`generics/references_${n}`, await uses(n), lines[n]);
  same('generics/references_use', await uses('A'), lines[5]);
  for (const n of [8, 9]) same(`generics/members_${n}`, await list(n), ['first', 'second', 'swap']);
  for (const n of ['E', 'F', 'C']) same(`generics/members_${n}`, await list(n), ['x', 'y', 'sum']);
  same('generics/statics', await list(7), ['make']);
  let l = await list('D');
  ok('generics/members_library', l.includes('push') && l.includes('count') && l.includes('sort') && l.filter((x) => x === 'push').length === 1, l);
  l = await list(6);
  ok('generics/offered_once', l.filter((x) => x === 'Pair').length === 1 && l.filter((x) => x === 'larger').length === 1 && l.filter((x) => x === 'List').length === 1 && !l.some((x) => /[\[#~@]/.test(x)), l);
  const help = await c.request('textDocument/signatureHelp', doc(s, 'B'));
  same('generics/signature', [help.signatures[0].label, help.activeParameter], ['process larger[T](T a, T b) -> T', 1]);
  const [from, to] = help.signatures[0].parameters[1].label;
  same('generics/signature_parameter', help.signatures[0].label.slice(from, to), 'T b');
  const o = await c.request('textDocument/documentSymbol', { textDocument: { uri: s.uri } });
  same('generics/outline', o.map((x) => x.name), ['std.collections', 'Pair', 'Point', 'larger', 'main']);
  same('generics/outline_children', o[1].children.map((x) => x.name), ['first', 'second', 'swap', 'make']);
  for (const [n, old, name, count] of [[1, 'Pair', 'Couple', 9], ['A', 'larger', 'biggest', 2], [8, 'swap', 'turn', 2], [9, 'first', 'head', 5], [7, 'make', 'of', 3]]) {
    const r = await c.request('textDocument/rename', doc(s, n, { newName: name }));
    const text = apply(s.text, r.documentChanges[0].edits);
    const words = (w) => (text.match(new RegExp(`\\b${w}\\b`, 'g')) || []).length;
    same(`generics/rename_${old}`, [words(name), words(old)], [count, 0]);
  }
  ok('generics/rename_library', !!(await c.ask('textDocument/rename', doc(s, 'D', { newName: 'add2' }))).error);
  // unfinished
  const u = source('generics/unfinished.ast', `#use std.collections
struct Item { Int price; process show(self) { } }
process pick[T](T a, T b) -> T { return a; }
process main() {
    collections.List[Item] items;
    Int n = pick[Int](1, $1;
    items[0].$2
}
`);
  c.open(u.file);
  await c.diagnosed(u.file, () => true);
  same('generics/unfinished_members', labels(await c.request('textDocument/completion', doc(u, 2))), ['price', 'show']);
  const half = await c.request('textDocument/signatureHelp', doc(u, 1));
  same('generics/unfinished_signature', half && [half.signatures[0].label, half.activeParameter], ['process pick[T](T a, T b) -> T', 1]);
});

// ----------------------------------------------------------------- methods ---
tests.methods = async () => session([W], async (c) => {
  source('methods/shape.ast', `pub struct Box {
    Int size;
    pub process make(Int size) -> Box { Box b; b.size = size; return b; }
    pub process show(self) -> String { return "[\${self.size}]"; }
    process secret(self) { }
}
pub process area(Box b) -> Int { return b.size; }
`);
  const s = source('methods/main.ast', `#use "shape.ast"
// A place.
struct $1Point {
    Int x;
    Int y;
    // Goes there.
    process $2move(self, Int dx, Int dy) {
        self.$3x += dx;
        $4self.y += dy;
    }
    process make(Int x) -> Point { Point p; p.x = x; return p; }
    process at(self) -> Ptr[Point] { return &self; }
    $5process sum(self) -> Int { return self.x + self.y; }
}
struct Line { Point a; Point[2] ends; Ptr[Point] far; }
process main() {
    Point p = Point.$6make(1);
    p.$7move(1, $82);
    Ptr[Point] q = &p;
    q.$9move(3, 4);
    Line l;
    l.ends[1].$Amove(1, 1);
    p.at().$Bat().move(1, 1);
    shape.Box b = shape.Box.$Cmake(1);
    io.println(b.$Dshow(), p.sum(), q.x);
    $Eio.println(l.a.$Fx);
}
`);
  c.open(s.file);
  same('methods/no_problems', codes(await c.diagnosed(s.file, () => true)), []);
  const hover = async (n) => (await c.request('textDocument/hover', doc(s, n))).contents.value;
  const list = async (n) => labels(await c.request('textDocument/completion', doc(s, n)));
  const h = [await hover(1), await hover(7), await hover(4), await hover('D')];
  ok('methods/hover_struct', h[0].includes('A place.') && h[0].includes('process move(self, Int dx, Int dy) { ... }') && !h[0].includes('+='), h[0]);
  ok('methods/hover', h[1].includes('process move(self, Int dx, Int dy)') && h[1].includes('Goes there.') && h[1].includes('method of Point'), h[1]);
  ok('methods/hover_self', h[2].includes('Point self') && !h[2].includes('Ptr'), h[2]);
  ok('methods/hover_module', h[3].includes('pub process show(self) -> String') && h[3].includes('method of Box'), h[3]);
  for (const n of [2, 7, 9, 'A']) same(`methods/definition_${n}`, (await c.request('textDocument/definition', doc(s, n))).range.start.line, 6);
  same('methods/definition_static', (await c.request('textDocument/definition', doc(s, 6))).range.start.line, 10);
  same('methods/references', (await c.request('textDocument/references', doc(s, 9, { context: { includeDeclaration: true } }))).length, 5);
  const members = ['x', 'y', 'move', 'at', 'sum'];
  for (const n of [3, 7, 9, 'A', 'B', 'F']) same(`methods/members_${n}`, await list(n), members);
  same('methods/statics', await list(6), ['make']);
  same('methods/statics_module', await list('C'), ['make']);
  same('methods/members_module', await list('D'), ['size', 'show']);
  let l = await list('E');
  ok('methods/not_functions', l.includes('main') && l.includes('Point') && !l.includes('move') && !l.includes('area2') && !l.some((x) => x.includes('.')), l);
  l = await list(4);
  ok('methods/self_offered', l[0] === 'self' || l.includes('self'), l);
  l = await list(5);
  ok('methods/in_a_struct', l.includes('process') && l.includes('pub') && l.includes('Int') && !l.includes('struct') && !l.includes('global'), l);
  const help = await c.request('textDocument/signatureHelp', doc(s, 8));
  same('methods/signature', [help.signatures[0].label, help.activeParameter], ['process move(self, Int dx, Int dy)', 2]);
  const o = await c.request('textDocument/documentSymbol', { textDocument: { uri: s.uri } });
  same('methods/outline', o.map((x) => [x.name, x.kind]), [['shape.ast', 2], ['Point', 23], ['Line', 23], ['main', 12]]);
  same('methods/outline_children', o[1].children.map((x) => [x.name, x.kind]), [['x', 8], ['y', 8], ['move', 6], ['make', 6], ['at', 6], ['sum', 6]]);
  same('methods/outline_range', o[1].range.end.line, 13);
  // errors of generics come before the pass for unfinished code, which must not take their texts
  const names = Array.from({ length: 30 }, (_, i) => `Lost${i}`);
  const lost = source('methods/lost.ast', 'process id[T](T a) -> T { return a; }\nprocess main() {\n' + names.map((n) => `    id[${n}](1);\n`).join('') + '}\n' + 'process pad(Int a) -> Int { return a; }\n'.repeat(60));
  c.open(lost.file, lost.text);
  await c.settle();
  const said = c.of(lost.file).map((x) => x.message);
  ok('methods/messages_kept', names.every((n, i) => (said[i] || '').includes(`'${n}'`)), said);
  const bare = source('methods/bare.ast', 'struct Tools {\n    process one() -> Int { return 1; }\n    process two() -> Int { return 2; }\n    process three() -> Int { return 3; }\n}\nprocess main() { io.println(Tools.one() + Tools.two() + Tools.three()); }\n');
  c.open(bare.file, bare.text);
  const b = await c.request('textDocument/documentSymbol', { textDocument: { uri: bare.uri } });
  same('methods/outline_without_fields', b[0].children.map((x) => x.name), ['one', 'two', 'three']);
  let r = await c.request('textDocument/rename', doc(s, 9, { newName: 'shift' }));
  let text = apply(s.text, r.documentChanges[0].edits);
  ok('methods/rename', text.split('shift(').length === 6 && !text.includes('move'), text);
  r = await c.request('textDocument/rename', doc(s, 1, { newName: 'Spot' }));
  text = apply(s.text, r.documentChanges[0].edits);
  ok('methods/rename_struct', text.includes('Spot.make(1)') && text.includes('Ptr[Spot]') && !text.includes('Point'), text);
  ok('methods/rename_to_field', !!(await c.ask('textDocument/rename', doc(s, 2, { newName: 'x' }))).error);
  ok('methods/rename_self', !!(await c.ask('textDocument/rename', doc(s, 4, { newName: 'me' }))).error);
  // unfinished
  const all = ['a', 'b', 'f'];
  const half = [['p.$1', all], ['p.$1;', all], ['p.f$1', all], ['q.$1', all], ['io.println(p.$1', all], ['P.$1', ['g']], ['P.$1;', ['g']], ['Int n = q.$1', all], ['ps[0].$1', all], ['P.g(1).$1', all], ['P.g(1).f().$1', all], ['p.f(', 0], ['p.f(1', 0], ['p.', 0], ['p.f', 0], ['P.g', 0], ['(*q).$1', 0], ['p.f().', 0], ['p.nope(1).x', 0]];
  for (let i = 0; i < half.length; i++) {
    const f = source(`methods/half${i}.ast`, `struct P {\n    Int a; Int b;\n    process f(self) -> Ptr[P] { return &self; }\n    process g(Int n) -> P { P p; p.a = n; return p; }\n}\nprocess main() {\n    P p; Ptr[P] q = &p; P[2] ps;\n    ${half[i][0]}\n}\n`);
    c.open(f.file);
    const d = await c.diagnosed(f.file, (x) => x.diagnostics.length > 0);
    ok(`methods/half_${i}`, d.diagnostics.length > 0, d);
    if (half[i][1]) same(`methods/half_members_${i}`, labels(await c.request('textDocument/completion', doc(f, 1))), half[i][1]);
  }
  const inside = ['self.$1', 'self.$1;', 'if (self.$1', 'return self.$1', 'self.f().$1', 'Int n = self.a + self.$1'];
  for (let i = 0; i < inside.length; i++) {
    const f = source(`methods/inside${i}.ast`, `struct P {\n    Int a; Int b;\n    process f(self) -> Ptr[P] {\n        ${inside[i]}\n    }\n}\nprocess main() { }\n`);
    c.open(f.file);
    await c.diagnosed(f.file, (x) => x.diagnostics.length > 0);
    same(`methods/inside_members_${i}`, labels(await c.request('textDocument/completion', doc(f, 1))), all);
  }
  const f = source('methods/help.ast', 'struct P {\n    Int a;\n    process f(self, Int n, Int m) { }\n    process g(Int n, Int m) { }\n}\nprocess main() {\n    P p;\n    P.g(1, $1\n    p.f(1, $2\n}\n');
  c.open(f.file);
  same('methods/help_static', (await c.request('textDocument/signatureHelp', doc(f, 1))).activeParameter, 1);
  for (const t of ['process', 'process f', 'process f(', 'process f(self', 'process f(self)', 'process f(self) {', 'pub', 'pub Int c;', 'process f(self) { self. }']) {
    const g = source(`methods/decl${half.length++}.ast`, `struct S {\n    Int a;\n    ${t}\n}\nprocess main() { io.println(1); }\n`);
    c.open(g.file);
    const d = await c.diagnosed(g.file, (x) => x.diagnostics.length > 0);
    ok(`methods/decl_${t}`, codes(d)[0] === 'E0100', d);
    ok(`methods/decl_outline_${t}`, Array.isArray(await c.request('textDocument/documentSymbol', { textDocument: { uri: g.uri } })));
  }
});

// -------------------------------------------------------------- completion ---
tests.completion = async () => session([W], async (c) => {
  source('comp/shapes.ast', '// Shapes.\npub struct Box { Int w; Int h; }\nstruct Secret { Int s; }\n// The area.\npub process area(Box b) -> Int { return b.w * b.h; }\nprocess helper() { }\npub const Int SIDES = 4;\nInt hidden_counter;\n');
  source('comp/sub/deep.ast', 'pub process deep() { }\n');
  const s = source('comp/main.ast', `#use std.math
#use "shapes.ast"

struct Point { Int x; Int y; Box box; }
global Int total = 0;
const Int LIMIT = 10;

// Adds.
process add(Int left, Int right) -> Int {
    Int sum = left + right;
    return $1sum;
}

process main() {
    Point p;
    p.$2x = 1;
    p.box.$3w = 2;
    for (Int i = 0; i < 3; i++) { Int inside = i; io.$4println(inside);$5 }
    math.$6abs(1);
    shapes.$7area(p.box);
    std.$8math.$9max(1, 2);
    Int later = 1; io.println(later);
}
`);
  c.open(s.file);
  const at = async (n) => c.request('textDocument/completion', doc(s, n));
  const has = (name, l, want, not) => {
    ok(name, want.every((w) => l.includes(w)) && not.every((w) => !l.includes(w)) && new Set(l).size === l.length,
      { missing: want.filter((w) => !l.includes(w)), unwanted: not.filter((w) => l.includes(w)), twice: l.filter((x, i) => l.indexOf(x) !== i) });
  };
  let r = await at(1);
  has('completion/scope', labels(r), ['left', 'right', 'sum', 'add', 'main', 'total', 'LIMIT', 'Point', 'Box', 'area', 'SIDES', 'math', 'shapes', 'std', 'io', 'Int', 'Ptr', 'true', 'new', 'abs'],
    ['p', 'inside', 'later', 'i', 'helper', 'Secret', 'hidden_counter', 'class', 'async', 'process', 'x', 'w', 'if']);
  const add = r.items.find((i) => i.label === 'add');
  same('completion/detail', [add.detail, add.kind, add.documentation.value], ['process add(Int left, Int right) -> Int', 3, 'Adds.']);
  same('completion/type_detail', r.items.filter((i) => ['sum', 'LIMIT', 'Point'].includes(i.label)).map((i) => [i.label, i.kind, i.detail]),
    [['sum', 6, 'Int'], ['Point', 22, 'struct in main.ast'], ['LIMIT', 21, 'Int']]);
  same('completion/fields', labels(await at(2)), ['x', 'y', 'box']);
  same('completion/nested_fields', labels(await at(3)), ['w', 'h']);
  same('completion/io', labels(await at(4)), ['print', 'println', 'eprint', 'eprintln']);
  has('completion/statement', labels(await at(5)), ['if', 'while', 'for', 'return', 'i', 'inside', 'p', 'delete'], ['later', 'left', 'process', 'struct']);
  has('completion/std_module', labels(await at(6)), ['abs', 'max', 'min', 'sqrt'], ['area', 'p']);
  same('completion/module_public_only', labels(await at(7)).sort(), ['Box', 'SIDES', 'area']);
  same('completion/std_namespace', labels(await at(8)), ['math']);
  has('completion/std_qualified', labels(await at(9)), ['abs', 'max'], ['area']);

  // unfinished code: every text is tried in place of the main function's body
  const head = s.text.slice(0, s.text.indexOf('process main()'));
  let v = 2;
  const typed = async (body, tail = '\n}\n') => {
    const m = source('comp/main.ast', `${head}process main() {\n    Point p;\n    ${body}${tail}`);
    c.change(s.file, v++, m.text);
    return labels(await c.request('textDocument/completion', { textDocument: { uri: s.uri }, position: m.at[1] }));
  };
  same('completion/dot_alone', await typed('p.$1'), ['x', 'y', 'box']);
  same('completion/dot_no_end', await typed('p.$1', ''), ['x', 'y', 'box']);
  same('completion/dot_then_statement', await typed('p.$1\n    io.println(1);'), ['x', 'y', 'box']);
  same('completion/dot_nested', await typed('Int a = add(p.box.$1'), ['w', 'h']);
  same('completion/dot_in_condition', await typed('if (p.x > 0 && p.$1'), ['x', 'y', 'box']);
  has('completion/module_dot', await typed('Int a = math.$1'), ['abs'], ['area']);
  same('completion/module_dot_alone', (await typed('shapes.$1')).sort(), ['Box', 'SIDES', 'area']);
  has('completion/word', await typed('Int a = to$1'), ['total', 'p'], ['later']);
  has('completion/unfinished_call', await typed('add(1, $1'), ['p', 'total'], ['if']);
  same('completion/new_name', await typed('Int $1'), []);
  same('completion/new_name_struct', await typed('Point $1'), []);
  same('completion/new_name_array', await typed('Int[3] $1'), []);
  same('completion/in_comment', await typed('// p.$1'), []);
  same('completion/in_block_comment', await typed('/* to$1 */'), []);
  same('completion/in_string', await typed('io.println("p.$1");'), []);
  same('completion/in_open_string', await typed('io.println("p.$1'), []);
  same('completion/after_number', await typed('Int a = 12$1'), []);
  same('completion/dot_of_a_number', await typed('Int a = p.x.$1'), []);
  same('completion/dot_of_nothing', await typed('nothing.$1'), []);

  // a dot with nothing in front of it, at the start of the file
  for (const [name, text] of [['dot_first', '.$1'], ['dotted_first', '.std.$1'], ['call_first', '.f($1']]) {
    const m = source('comp/main.ast', text);
    c.change(s.file, v++, m.text);
    for (const method of ['completion', 'signatureHelp', 'hover', 'definition']) {
      const a = await c.ask('textDocument/' + method, { textDocument: { uri: s.uri }, position: m.at[1] });
      ok(`completion/${name}/${method}`, !a.error, a);
    }
  }

  // at the top level and in imports
  const top = async (text) => {
    const m = source('comp/main.ast', text);
    c.change(s.file, v++, m.text);
    return labels(await c.request('textDocument/completion', { textDocument: { uri: s.uri }, position: m.at[1] }));
  };
  has('completion/top', await top('struct Own { Int a; }\n$1\nprocess main() { }\n'), ['process', 'struct', 'global', 'const', 'pub', '#use', 'Int', 'Own'], ['if', 'main', 'while', 'io']);
  has('completion/top_after_pub', await top('pub $1\nprocess main() { }\n'), ['process', 'struct', 'const', 'global'], ['pub', '#use']);
  has('completion/parameter_type', await top('struct Own { Int a; }\nprocess f($1) { }\nprocess main() { }\n'), ['Int', 'Own', 'Ptr'], ['main', 'process']);
  same('completion/use', await top('#$1\nprocess main() { }\n'), ['use']);
  same('completion/use_name', await top('#use $1\nprocess main() { }\n'), ['std']);
  has('completion/use_std', await top('#use std.$1\nprocess main() { }\n'), ['io', 'math', 'string', 'collections'], ['std', 'http']);
  same('completion/use_file', (await top('#use "$1"\nprocess main() { }\n')).sort(), ['shapes.ast', 'sub']);
  same('completion/use_folder', await top('#use "sub/$1"\nprocess main() { }\n'), ['deep.ast']);
  same('completion/use_folder_open', await top('#use "sub/$1\nprocess main() { }\n'), ['deep.ast']);
});

// -------------------------------------------------------------- navigation ---
tests.navigation = async () => session([W], async (c) => {
  const lib = source('nav/lib.ast', `// Tools for tests.
// More about them.

#use std.string

/* A pair
   of numbers. */
pub struct Pair {
    Int a;      // the first
    Int b;
}

/// Doubles n.
///   indented
pub process twice(Int n) -> Int { return 2 * n; }

// ---------------- a ruler
pub Int shared;     // counts
process local_only() { }
`);
  const s = source('nav/main.ast', `#use std.math
#use "lib$1.ast"

struct Point { Int x; Int y; }
global Int total = 0;

process add(Int left, Int right) -> Int {
    return left + ri$2ght;
}

process main() {
    Pair pair;
    pair.b$3 = tw$4ice(a$5dd(1, 2));
    Int x = math.a$6bs(-3);
    to$7tal += x$8 + pair.a + lib.shared;
    io.pri$9ntln(total);
    Ptr[Pair] _q = new Pair;
}
`);
  c.open(s.file);
  const hover = async (n, d = s) => { const r = await c.request('textDocument/hover', doc(d, n)); return r && r.contents.value; };
  same('hover/parameter', await hover(2), '```astra\nInt right\n```\n*parameter*');
  same('hover/field', await hover(3), '```astra\nInt b\n```\n*field of Pair, in lib.ast*');
  same('hover/function', await hover(4), '```astra\npub process twice(Int n) -> Int\n```\nDoubles n.\n  indented\n\n*public function in lib.ast*');
  same('hover/private_function', await hover(5), '```astra\nprocess add(Int left, Int right) -> Int\n```\n*private function in main.ast*');
  const abs = await hover(6);
  ok('hover/std', abs.startsWith('```astra\npub process abs(Int x) -> Int\n```\n') && abs.endsWith('*public function in std.math*'), abs);
  same('hover/global', await hover(7), '```astra\nglobal Int total = 0\n```\n*private global variable in main.ast*');
  same('hover/local', await hover(8), '```astra\nInt x\n```\n*local variable*');
  ok('hover/io', (await hover(9)).includes('io.println(value, ...)'), await hover(9));
  same('hover/module', await hover(1), '```astra\nmodule lib.ast\n```\nTools for tests.\nMore about them.\n\n*module*');
  const hoverAt = async (line, character) => { const r = await c.request('textDocument/hover', { textDocument: { uri: s.uri }, position: { line, character } }); return r && r.contents.value; };
  same('hover/struct_comment', await hoverAt(11, 6), '```astra\npub struct Pair {\n    Int a;      // the first\n    Int b;\n}\n```\nA pair\n   of numbers.\n\n*public struct in lib.ast*');
  same('hover/variable_comment', await hoverAt(14, 34), '```astra\npub Int shared\n```\ncounts\n\n*public global variable in lib.ast*');
  same('hover/field_comment', await hoverAt(14, 22), '```astra\nInt a\n```\nthe first\n\n*field of Pair, in lib.ast*');
  same('hover/nothing', [await hoverAt(2, 0), await hoverAt(10, 2), await hoverAt(12, 24)], [null, null, null]);

  const def = async (n) => { const r = await c.request('textDocument/definition', doc(s, n)); return r && [path.basename(path.dirname(pathOf(r.uri))) + '/' + path.basename(pathOf(r.uri)), span(r.range)]; };
  same('definition/parameter', await def(2), ['nav/main.ast', '6:26-6:31']);
  same('definition/field', await def(3), ['nav/lib.ast', '9:8-9:9']);
  same('definition/imported', await def(4), ['nav/lib.ast', '14:12-14:17']);
  same('definition/function', await def(5), ['nav/main.ast', '6:8-6:11']);
  same('definition/std', (await def(6))[0], 'math/mod.ast');
  same('definition/global', await def(7), ['nav/main.ast', '4:11-4:16']);
  same('definition/local', await def(8), ['nav/main.ast', '13:8-13:9']);
  same('definition/io', await def(9), null);
  same('definition/module', await def(1), ['nav/lib.ast', '0:0-0:0']);
  // in text that is not saved
  c.change(s.file, 2, '\n\n' + s.text);
  const moved = await c.request('textDocument/definition', { textDocument: { uri: s.uri }, position: { line: s.at[5].line + 2, character: s.at[5].character } });
  same('definition/unsaved', span(moved.range), '8:8-8:11');
  c.change(s.file, 3, s.text);

  const refs = async (n, d, declaration) => {
    const r = await c.request('textDocument/references', doc(d, n, { context: { includeDeclaration: declaration } }));
    return r.map((x) => `${path.basename(pathOf(x.uri))} ${x.range.start.line}:${x.range.start.character}`);
  };
  same('references/global', await refs(7, s, true), ['main.ast 4:11', 'main.ast 14:4', 'main.ast 15:15']);
  same('references/without_declaration', await refs(7, s, false), ['main.ast 14:4', 'main.ast 15:15']);
  same('references/field_not_local', await refs(8, s, true), ['main.ast 13:8', 'main.ast 14:13']);
  const other = source('nav/other.ast', '#use "lib.ast"\nprocess main() { io.println(twice(2)); Int twice2 = 1; io.println(twice2); }\n');
  source('nav/unrelated.ast', 'process twice(Int n) -> Int { return n; }\nprocess main() { io.println(twice(1)); }\n');
  same('references/other_files', (await refs(4, s, true)).sort(), ['lib.ast 14:12', 'main.ast 12:13', 'other.ast 1:28']);
  c.open(lib.file);
  const fromLib = await c.request('textDocument/references', { textDocument: { uri: lib.uri }, position: { line: 14, character: 13 }, context: { includeDeclaration: true } });
  same('references/from_the_declaration', fromLib.length, 3);
  const high = await c.request('textDocument/documentHighlight', doc(s, 7));
  same('highlight', high.map((h) => span(h.range)), ['4:11-4:16', '14:4-14:9', '15:15-15:20']);

  const outline = await c.request('textDocument/documentSymbol', { textDocument: { uri: s.uri } });
  same('outline/names', outline.map((o) => [o.name, o.kind]), [['std.math', 2], ['lib.ast', 2], ['Point', 23], ['total', 13], ['add', 12], ['main', 12]]);
  same('outline/children', outline[2].children.map((o) => [o.name, o.detail, span(o.range)]), [['x', 'Int', '3:15-3:21'], ['y', 'Int', '3:22-3:28']]);
  same('outline/range', [span(outline[4].range), span(outline[4].selectionRange), outline[4].detail], ['6:0-8:1', '6:8-6:11', 'process add(Int left, Int right) -> Int']);
  const inside = (a, b) => a.start.line > b.start.line || (a.start.line === b.start.line && a.start.character >= b.start.character);
  ok('outline/selection_inside', outline.every((o) => inside(o.selectionRange, o.range)));
  const ws = await c.request('workspace/symbol', { query: 'twi' });
  ok('workspace_symbol/found', ws.some((x) => x.name === 'twice' && x.location.uri === lib.uri), ws);
  ok('workspace_symbol/none', (await c.request('workspace/symbol', { query: 'zzzqqq' })).length === 0);
  // what a search over all files leaves in the tables is still known by its name
  for (const q of ['', 'twice']) {
    await c.request('workspace/symbol', { query: q });
    await c.request('textDocument/rangeFormatting', { textDocument: { uri: s.uri }, range: { start: { line: 0, character: 0 }, end: { line: 1, character: 0 } }, options: {} });
    ok(`workspace_symbol/tables_stay_good_${q}`, (await c.request('textDocument/semanticTokens/full', { textDocument: { uri: lib.uri } })).data.length > 0);
    ok(`workspace_symbol/tables_stay_good_${q}_here`, (await c.request('textDocument/semanticTokens/full', { textDocument: { uri: s.uri } })).data.length > 0);
  }

  // signature help
  const help = async (body) => {
    const m = source('nav/sig.ast', `#use std.math\nprocess three(Int a, Ptr[Int] b, Float[2] c) -> Bool { return true; }\nprocess none() { }\nprocess main() {\n    ${body}\n}\n`);
    c.open(m.file, m.text, sig++);
    const r = await c.request('textDocument/signatureHelp', { textDocument: { uri: m.uri }, position: m.at[1] });
    return r && [r.signatures[0].label, r.signatures[0].parameters.map((p) => r.signatures[0].label.slice(p.label[0], p.label[1])), r.activeParameter];
  };
  let sig = 1;
  const three = ['process three(Int a, Ptr[Int] b, Float[2] c) -> Bool', ['Int a', 'Ptr[Int] b', 'Float[2] c']];
  same('signature/first', await help('three($1'), [...three, 0]);
  same('signature/second', await help('three(1, $1);'), [...three, 1]);
  same('signature/third', await help('three(1, null, x$1'), [...three, 2]);
  same('signature/nested', await help('three(math.max(1, 2), $1'), [...three, 1]);
  same('signature/inner', (await help('three(math.max(1, $1'))[2], 1);
  same('signature/brackets', await help('three(a[1, 2], (3), $1'), [...three, 2]);
  same('signature/no_parameters', await help('none($1)'), ['process none()', [], 0]);
  same('signature/io', await help('io.print($1'), ['io.print(value, ...)', ['value'], 0]);
  same('signature/io_second', await help('io.print(1, $1'), ['io.print(value, ...)', ['value'], 0]);
  same('signature/outside', [await help('three(1); $1'), await help('$1'), await help('if ($1')], [null, null, null]);
});

// ------------------------------------------------------------------ rename ---
tests.rename = async () => session([W], async (c) => {
  const lib = source('ren/lib.ast', 'pub struct Pair { Int a; Int b; }\npub process twice(Int n) -> Int { return 2 * n; }\npub Int shared;\n');
  const s = source('ren/main.ast', `#use "lib.ast"
#use std.math
Int total = 0;
process add(Int left, Int right) -> Int { return left + right; }
process use_it() { Int total2 = 1; total = total2; }
process main() {
    Pair pair;
    pa$1ir.a$2 = twi$3ce(ad$4d(1, 2));
    Int value$5 = math.ab$6s(-3);
    to$7tal = value;
    { Int inner$8 = 1; total += inner; }
    lib.shared$9 = pair.b;
}
`);
  const other = source('ren/other.ast', '#use "lib.ast"\nprocess main() {\n    // twice is a comment, "twice" too\n    io.println("twice");\n    Pair p; p.a = lib.twice(2);\n}\n');
  c.open(s.file);
  c.open(other.file);
  const files = { [s.uri]: s.text, [lib.uri]: lib.text, [other.uri]: other.text };
  const rename = async (n, name, d = s) => c.ask('textDocument/rename', doc(d, n, { newName: name }));
  const done = (r) => {
    if (r.error) { throw new Error(r.error.message); }
    const out = {};
    for (const e of r.result.documentChanges) { out[path.basename(pathOf(e.textDocument.uri))] = apply(files[e.textDocument.uri], e.edits); }
    return out;
  };
  let r = done(await rename(5, 'result'));
  same('rename/local', [Object.keys(r), r['main.ast'].includes('Int result = math.abs(-3);\n    total = result;')], [['main.ast'], true]);
  r = done(await rename(3, 'double_it'));
  same('rename/across_files', [Object.keys(r).sort(), r['lib.ast'].split('\n')[1], r['other.ast'].split('\n').slice(2, 5)],
    [['lib.ast', 'main.ast', 'other.ast'], 'pub process double_it(Int n) -> Int { return 2 * n; }', ['    // twice is a comment, "twice" too', '    io.println("twice");', '    Pair p; p.a = lib.double_it(2);']]);
  r = done(await rename(2, 'first'));
  same('rename/field', [r['lib.ast'].split('\n')[0], r['other.ast'].includes('p.first = lib'), r['main.ast'].includes('pair.first = twice')], ['pub struct Pair { Int first; Int b; }', true, true]);
  r = done(await rename(9, 'common'));
  same('rename/global', [r['lib.ast'].includes('pub Int common;'), r['main.ast'].includes('lib.common = pair.b')], [true, true]);
  // the result compiles
  fs.mkdirSync(path.join(W, 'ren2'), { recursive: true });
  for (const [f, t] of Object.entries(Object.assign({ 'main.ast': s.text }, done(await rename(3, 'x2'))))) { fs.writeFileSync(path.join(W, 'ren2', f), t); }
  same('rename/compiles', spawnSync(ASTRA, ['check', 'build\\lsp_tmp\\ren2\\main.ast'], { cwd: ROOT }).status, 0);

  const no = async (label, n, name, part) => { const x = await rename(n, name); ok(`rename/${label}`, x.error && x.error.code === -32803 && x.error.message.includes(part), x); };
  await no('duplicate_local', 5, 'pair', 'duplicate declaration');
  await no('duplicate_function', 4, 'use_it', 'duplicate declaration');
  await no('hides_a_global', 8, 'total', 'something else');
  await no('is_hidden_by_a_local', 7, 'total2', 'something else');
  ok('rename/functions_and_variables_are_apart', !(await rename(9, 'twice')).error);
  await no('duplicate_field', 2, 'b', 'duplicate');
  await no('keyword', 5, 'while', 'keyword');
  await no('unused_keyword', 5, 'class', 'keyword');
  await no('not_a_name', 5, '2x', 'cannot be a name');
  await no('with_space', 5, 'a b', 'cannot be a name');
  await no('empty', 5, '', 'cannot be a name');
  await no('std', 6, 'absolute', 'standard library');
  const main = await c.ask('textDocument/rename', { textDocument: { uri: s.uri }, position: { line: 5, character: 9 }, newName: 'start' });
  ok('rename/main', main.error && main.error.message.includes('starts with main'), main);
  const nothing = await c.ask('textDocument/prepareRename', { textDocument: { uri: s.uri }, position: { line: 7, character: 26 } });
  ok('rename/prepare_nothing', nothing.error, nothing);
  const prep = await c.request('textDocument/prepareRename', doc(s, 3));
  same('rename/prepare', [prep.placeholder, span(prep.range)], ['twice', '7:13-7:18']);
  const module = await c.ask('textDocument/prepareRename', { textDocument: { uri: s.uri }, position: { line: 0, character: 8 } });
  ok('rename/module', module.error && module.error.message.includes('name of its file'), module);
  same('rename/same_name', (await rename(5, 'value')).result, { changes: {} });
  // a file that is not open and does not even have the old name
  source('ren/third.ast', '#use "lib.ast"\n#use "fourth.ast"\nprocess main() { quad(1); }\n');
  source('ren/fourth.ast', 'pub process quad(Int n) -> Int { return n; }\n');
  await no('makes_another_file_ambiguous', 3, 'quad', 'ambiguous');
  // nothing is left of the attempts
  same('rename/leaves_nothing', (await c.request('textDocument/hover', doc(s, 3))).contents.value.includes('process twice('), true);
  // not while something is wrong
  c.change(s.file, 2, s.text.replace('total = value;', 'total = value + nothing;'));
  await no('with_errors', 3, 'fine', 'errors');
}, { init: { capabilities: { workspace: { workspaceEdit: { documentChanges: true } }, textDocument: { hover: { contentFormat: ['markdown'] } } } } });

tests.plain_client = async () => session([W], async (c) => {
  const s = source('plain/a.ast', '// Doc.\nprocess f$1() { }\nprocess main() { f(); }\n');
  c.open(s.file);
  const h = await c.request('textDocument/hover', doc(s, 1));
  same('plain_client/hover', h.contents, { kind: 'plaintext', value: 'process f()\n\nDoc.\n\nprivate function in a.ast' });
  const r = await c.request('textDocument/rename', doc(s, 1, { newName: 'g' }));
  same('plain_client/changes', [Object.keys(r.changes), r.changes[s.uri].length], [[s.uri], 2]);
}, { init: { capabilities: {} } });

// --------------------------------------------------------- semantic tokens ---
tests.semantic = async () => session([W], async (c) => {
  const s = source('sem/a.ast', '#use std.math\nstruct P { Int x; }\nconst Int K = 1;\nprocess f(P p) -> Int {\n    Int v = p.x + K;\n    return math.abs(v);\n}\nprocess main() { P q; io.println(f(q)); }\n');
  c.open(s.file);
  const r = await c.request('textDocument/semanticTokens/full', { textDocument: { uri: s.uri } });
  const types = ['namespace', 'type', 'struct', 'parameter', 'variable', 'property', 'function'];
  const lines = s.text.split('\n');
  let line = 0;
  let col = 0;
  const got = [];
  for (let i = 0; i < r.data.length; i += 5) {
    if (r.data[i]) { line += r.data[i]; col = 0; }
    col += r.data[i + 1];
    got.push(`${lines[line].substr(col, r.data[i + 2])}:${types[r.data[i + 3]]}:${r.data[i + 4]}`);
  }
  same('semantic/tokens', got, ['std:namespace:4', 'math:namespace:4', 'P:struct:1', 'x:property:1', 'K:variable:3', 'f:function:1', 'P:struct:0', 'p:parameter:1', 'v:variable:1',
    'p:parameter:0', 'x:property:0', 'K:variable:2', 'math:namespace:4', 'abs:function:4', 'v:variable:0', 'main:function:1', 'P:struct:0', 'q:variable:1', 'println:function:4', 'f:function:0', 'q:variable:0']);
});

// --------------------------------------------------------------- formatter ---
tests.format = async () => {
  const dir = path.join(__dirname, 'format');
  const F = path.join(W, 'fmt');
  fs.mkdirSync(F, { recursive: true });
  await session([W], async (c) => {
    for (const n of fs.readdirSync(dir).filter((x) => x.endsWith('.ast')).sort()) {
      const text = fs.readFileSync(path.join(dir, n), 'utf8').replace(/\r\n/g, '\n');
      const want = fs.readFileSync(path.join(dir, n.replace('.ast', '.expected')), 'utf8').replace(/\r\n/g, '\n');
      const f = path.join(F, n);
      c.open(f, text);
      const edits = await c.request('textDocument/formatting', { textDocument: { uri: uriOf(f) }, options: { tabSize: 4, insertSpaces: true } });
      const got = apply(text, edits);
      ok(`format/${n}`, got === want, got);
      ok(`format/${n}/only_space`, edits.every((e) => !/\S/.test(e.newText)), edits);
      c.change(f, 2, want);
      same(`format/${n}/again`, await c.request('textDocument/formatting', { textDocument: { uri: uriOf(f) }, options: {} }), []);
    }
    const s = source('fmt/range.ast', 'process a( ){}\nprocess b( ){}\nprocess c( ){}\nprocess main(){}\n');
    c.open(s.file);
    let e = await c.request('textDocument/rangeFormatting', { textDocument: { uri: s.uri }, range: { start: { line: 1, character: 0 }, end: { line: 1, character: 14 } }, options: {} });
    same('format/range', apply(s.text, e), 'process a( ){}\nprocess b() { }\nprocess c( ){}\nprocess main(){}\n');
    e = await c.request('textDocument/formatting', { textDocument: { uri: s.uri }, options: { tabSize: 2, insertSpaces: false } });
    ok('format/document', apply(s.text, e).startsWith('process a() { }\n'), e);
    const t = source('fmt/tabs.ast', 'process main() {\nif (true) {\nio.println(1);\n}\n}\n');
    c.open(t.file);
    e = await c.request('textDocument/formatting', { textDocument: { uri: t.uri }, options: { tabSize: 2, insertSpaces: true } });
    same('format/two_spaces', apply(t.text, e), 'process main() {\n  if (true) {\n    io.println(1);\n  }\n}\n');
    e = await c.request('textDocument/formatting', { textDocument: { uri: t.uri }, options: { tabSize: 4, insertSpaces: false } });
    same('format/tabs', apply(t.text, e), 'process main() {\n\tif (true) {\n\t\tio.println(1);\n\t}\n}\n');
    const b = source('fmt/broken.ast', 'process main( ) { io.println("x) }\n');
    c.open(b.file);
    same('format/not_lexable', await c.request('textDocument/formatting', { textDocument: { uri: b.uri }, options: {} }), null);
    const br = source('fmt/braces.ast', 'process main( ) { {\n');
    c.open(br.file);
    same('format/unbalanced', await c.request('textDocument/formatting', { textDocument: { uri: br.uri }, options: {} }), null);
    // CRLF stays CRLF
    const w = 'process main( ) {\r\nInt _a=1;\r\n\r\n\r\n\r\nInt _b=2;}\r\n';
    c.open(path.join(F, 'crlf.ast'), w);
    e = await c.request('textDocument/formatting', { textDocument: { uri: uriOf(path.join(F, 'crlf.ast')) }, options: {} });
    same('format/crlf', apply(w, e), 'process main() {\r\n    Int _a = 1;\r\n\r\n    Int _b = 2; }\r\n');
    // it does not disturb what is known of another file
    same('format/leaves_the_program', (await c.request('textDocument/documentSymbol', { textDocument: { uri: s.uri } })).length, 4);
  });

  // the command
  const run = (args, cwd = F) => { const r = spawnSync(ASTRA, ['fmt', ...args], { cwd, encoding: 'utf8' }); return [r.status, (r.stdout + r.stderr).replace(/\r/g, '')]; };
  const P = path.join(W, 'fmtproj');
  source('fmtproj/astra.toml', '[package]\nname = "p"\n[format]\nindent = 2\nmax_blank_lines = 0\n');
  const m = source('fmtproj/src/main.ast', 'process main(){\n\n\nio.println(1);\n\n\nio.println(2);\n}\n');
  source('fmtproj/packages/x/src/lib.ast', 'process   keep( ){}\n');
  source('fmtproj/tests/t.ast', 'process main(){}\n');
  let r = run(['--check'], P);
  ok('format/check', r[0] === 1 && r[1].includes('main.ast') && r[1].includes('t.ast') && !r[1].includes('lib.ast'), r);
  same('format/check_changes_nothing', fs.readFileSync(m.file, 'utf8'), m.text);
  r = run([], path.join(P, 'src'));
  same('format/project_settings', [r[0], fs.readFileSync(m.file, 'utf8')], [0, 'process main() {\n  io.println(1);\n  io.println(2);\n}\n']);
  same('format/project_again', run([], P), [0, 'nothing to change\n']);
  same('format/check_good', run(['--check'], P), [0, 'all files are formatted\n']);
  same('format/packages_untouched', fs.readFileSync(path.join(P, 'packages/x/src/lib.ast'), 'utf8'), 'process   keep( ){}\n');
  r = run(['broken.ast', 'range.ast']);
  ok('format/broken_file', r[0] === 1 && r[1].includes('broken.ast') && fs.readFileSync(path.join(F, 'broken.ast'), 'utf8').includes('main( )')
    && fs.readFileSync(path.join(F, 'range.ast'), 'utf8').startsWith('process a() { }'), r);
  same('format/usage', [run(['--fast'])[0], run(['none.ast'])[0]], [2, 1]);
  fs.writeFileSync(path.join(P, 'astra.toml'), '[package]\nname = "p"\n[format]\nindent = 99\n');
  r = spawnSync(ASTRA, ['check'], { cwd: P, encoding: 'utf8' });
  ok('format/bad_setting', r.status !== 0 && (r.stdout + r.stderr).includes("'format.indent' is a whole number from 1 to 16"), r.stdout + r.stderr);

  // every source of this repository: only white space changes, and only once
  const all = [];
  const walk = (d) => { for (const n of fs.readdirSync(d)) { const f = path.join(d, n); if (fs.statSync(f).isDirectory()) { walk(f); } else if (n.endsWith('.ast')) { all.push(f); } } };
  for (const d of ['selfhost', 'lsp', 'std', 'tests/run', 'tests/runtime', 'tests/warnings', 'tests/diagnostics', 'tests/lifetime', 'tests/modules', 'tests/std']) { walk(path.join(ROOT, d)); }
  await session([], async (c) => {
    let changed = 0;
    const wrong = [];
    for (const f of all) {
      const text = fs.readFileSync(f, 'utf8');
      const g = path.join(F, 'any.ast');
      c.open(g, text);
      const e = await c.request('textDocument/formatting', { textDocument: { uri: uriOf(g) }, options: {} });
      if (e === null) { continue; }
      const out = applyAny(text, e);
      if (tokens(out) !== tokens(text)) { wrong.push(`${f}: not the same tokens`); }
      c.change(g, 2, out);
      const again = await c.request('textDocument/formatting', { textDocument: { uri: uriOf(g) }, options: {} });
      if (again.length) { wrong.push(`${f}: not stable`); }
      changed += e.length ? 1 : 0;
      c.close(g);
    }
    ok(`format/repository`, wrong.length === 0 && all.length > 700 && changed > 0, wrong.slice(0, 5));
  });
};
// the tokens and comments of a text, one per line
function tokens(text) {
  const re = /"(?:\\.|\$(?!\{)|[^"\\\n$])*(?:"|\$\{)|'(?:\\.|[^'\\\n])*'|\/\/[^\r\n]*|\/\*[\s\S]*?\*\/|[\w.]+|<<=|>>=|\+\+|--|&&|\|\||->|<<|>>|[-+*\/&|^<>=!]=|\S/g;      // there is no `%=`
  const behind = /\}(?:\\.|\$(?!\{)|[^"\\\n$])*(?:"|\$\{)/y;      // `} text"` and `} text ${` behind a value
  const open = [];                                              // per `${`: the braces open in it
  const out = [];
  let m;
  while ((m = re.exec(text))) {
    let piece = m[0][0] === '"';
    if (open.length && m[0] === '{') { open[open.length - 1]++; }
    if (open.length && m[0] === '}' && --open[open.length - 1] < 0) {
      open.pop();
      behind.lastIndex = m.index;
      const b = behind.exec(text);
      if (b) { m = b; re.lastIndex = behind.lastIndex; piece = true; }
    }
    if (piece && m[0].endsWith('${')) { open.push(0); }
    out.push(m[0].trimEnd());
  }
  return out.join('\n');
}
// as apply(), for any kind of line end
function applyAny(text, edits) {
  const lines = [0];
  for (let i = 0; i < text.length; i++) { if (text[i] === '\n' || (text[i] === '\r' && text[i + 1] !== '\n')) { lines.push(i + 1); } }
  const off = (p) => lines[p.line] + p.character;
  let out = '';
  let from = 0;
  for (const e of edits) { out += text.slice(from, off(e.range.start)) + e.newText; from = off(e.range.end); }
  return out + text.slice(from);
}

// ---------------------------------------------------- projects and packages ---
tests.projects = async () => {
  const env = Object.assign({}, process.env, {
    ASTRA_HOME: path.join(W, 'home'), GIT_CONFIG_NOSYSTEM: '1', GIT_CONFIG_GLOBAL: '/dev/null', GIT_CONFIG_COUNT: '1',
    GIT_CONFIG_KEY_0: `url.file:///${path.join(W, 'hub').replace(/\\/g, '/')}/.insteadOf`, GIT_CONFIG_VALUE_0: 'https://github.com/',
  });
  const git = (cwd, ...a) => execFileSync('git', ['-c', 'user.name=test', '-c', 'user.email=test@invalid', '-c', 'init.defaultBranch=main', '-c', 'core.autocrlf=false', ...a], { cwd, env, stdio: 'pipe' });
  const astra = (cwd, ...a) => { const r = spawnSync(ASTRA, a, { cwd, env, encoding: 'utf8' }); return [r.status, r.stdout + r.stderr]; };
  // a repository that stands in for GitHub
  source('make/json/astra.toml', '[package]\nname = "json"\nversion = "1.0.0"\n');
  const json = source('make/json/src/lib.ast', '// JSON.\n\n// The answer.\npub process value() -> Int { return inner(); }\nprocess inner() -> Int { return 42; }\n');
  source('make/json/src/parser.ast', 'pub process parse() -> Int { return 1; }\n');
  void json;
  git(path.join(W, 'make/json'), 'init', '-q');
  git(path.join(W, 'make/json'), 'add', '-A');
  git(path.join(W, 'make/json'), 'commit', '-qm', 'x');
  git(path.join(W, 'make/json'), 'tag', 'v1.0.0');
  fs.mkdirSync(path.join(W, 'hub/acme'), { recursive: true });
  git(W, 'clone', '-q', '--bare', path.join(W, 'make/json'), path.join(W, 'hub/acme/json.git'));
  source('tools/astra.toml', '[package]\nname = "my-tools"\nversion = "0.2.0"\n');
  source('tools/src/lib.ast', 'pub process tool() -> Int { return 7; }\n');
  source('app/astra.toml', '[package]\nname = "app"\n\n[dependencies]\njson = { git = "acme/json", version = "1.0.0" }\nmy-tools = { path = "../tools" }\n');
  const main = source('app/src/main.ast', '#use json\n#use my_tools\n#use "util.ast"\n#use json.parser\nprocess main() { io.println(json.val$1ue() + my_tools.to$2ol() + he$3lp() + parser.parse()); }\n');
  const util = source('app/src/util.ast', 'pub process help() -> Int { return 1; }\nprocess unused_here() { Int x = 1; }\n');
  const testfile = source('app/tests/first.ast', '#use "../src/util.ast"\nprocess main() { io.println(help()); }\n');
  const P = path.join(W, 'app');
  const state = () => ['astra.toml', 'astra.lock'].map((f) => { try { return fs.readFileSync(path.join(P, f), 'utf8'); } catch (e) { return null; } });

  const before = state();
  await session([P], async (c) => {
    c.open(main.file);
    let d = await c.diagnosed(main.file);
    ok('project/not_installed', codes(d).includes('E0127') && d.diagnostics[0].message.includes('see its astra.toml'), d);
    await c.settle();
    const toml = c.diagnostics.get(uriOf(path.join(P, 'astra.toml')));
    ok('project/not_installed_reason', toml && toml.diagnostics[0].message.includes('run: astra install') && toml.diagnostics[0].range.start.line === 3, toml);
    // the rest of the file is still understood
    ok('project/works_without_packages', (await c.request('textDocument/hover', doc(main, 3))).contents.value.includes('process help()'));
    same('project/server_changes_nothing', [state(), fs.existsSync(path.join(P, 'packages'))], [before, false]);
    const [rc, text] = astra(P, 'install');
    ok('project/install', rc === 0, text);
    c.notify('workspace/didChangeWatchedFiles', { changes: [{ uri: uriOf(path.join(P, 'astra.lock')), type: 1 }] });
    d = await c.diagnosed(main.file);
    same('project/installed', d.diagnostics, []);
    await c.settle();
    same('project/reason_gone', c.of(path.join(P, 'astra.toml')), []);
  }, { client: { env } });
  // without Git, a home or a network; the same diagnostics as `astra check`
  const lonely = Object.assign({}, env, { GIT_CONFIG_KEY_0: 'url.file:///Z:/none/.insteadOf', PATH: 'C:\\Windows\\System32' });
  const locked = state();
  await session([P], async (c) => {
    c.open(main.file);
    let d = await c.diagnosed(main.file);
    same('project/offline', d.diagnostics, []);
    const h1 = (await c.request('textDocument/hover', doc(main, 1))).contents.value;
    same('project/hover_package', h1, '```astra\npub process value() -> Int\n```\nThe answer.\n\n*public function in json, package json 1.0.0*');
    const h2 = (await c.request('textDocument/hover', doc(main, 2))).contents.value;
    ok('project/hover_path_dependency', h2.includes('package my-tools 0.2.0'), h2);
    let r = await c.request('textDocument/definition', doc(main, 1));
    ok('project/definition_package', pathOf(r.uri).toLowerCase().endsWith('app\\packages\\json\\src\\lib.ast') && r.range.start.line === 3, r);
    r = await c.request('textDocument/definition', doc(main, 2));
    ok('project/definition_path_dependency', pathOf(r.uri).toLowerCase().endsWith('lsp_tmp\\tools\\src\\lib.ast'), r);
    r = await c.ask('textDocument/rename', doc(main, 1, { newName: 'answer' }));
    ok('project/rename_package', r.error && r.error.message.includes('belongs to the package json'), r);
    r = await c.request('textDocument/references', doc(main, 3, { context: { includeDeclaration: true } }));
    same('project/references', r.map((x) => path.basename(pathOf(x.uri))).sort(), ['first.ast', 'main.ast', 'util.ast']);
    r = await c.request('textDocument/rename', doc(main, 3, { newName: 'assist' }));
    same('project/rename', r.documentChanges.map((x) => path.basename(pathOf(x.textDocument.uri))).sort(), ['first.ast', 'main.ast', 'util.ast']);
    // a module of the project alone: judged as part of the project, no missing main
    c.open(util.file);
    d = await c.diagnosed(util.file);
    same('project/module', codes(d), ['W0001']);
    c.open(testfile.file);
    d = await c.diagnosed(testfile.file);
    same('project/test_file', d.diagnostics, []);
    const comp = async (text) => {
      const m = source('app/src/typed.ast', text);
      c.open(m.file, m.text, v++);
      return labels(await c.request('textDocument/completion', { textDocument: { uri: m.uri }, position: m.at[1] }));
    };
    let v = 1;
    same('project/complete_packages', (await comp('#use $1\n')).sort(), ['json', 'my_tools', 'std']);
    same('project/complete_package_files', (await comp('#use json.$1\n')).sort(), ['lib', 'parser']);
    same('project/complete_package_members', await comp('#use json\nprocess f() { json.$1 }\n'), ['value']);
    c.close(path.join(P, 'src/typed.ast'));
    const ws = await c.request('workspace/symbol', { query: '' });
    const names = ws.map((x) => x.name);
    ok('project/workspace_symbols', ['main', 'help', 'unused_here', 'value', 'tool', 'parse'].every((n) => names.includes(n)) && !names.includes('inner'), names);
    // an edit of astra.toml, not saved yet
    c.open(path.join(P, 'astra.toml'), before[0] + '\n[nonsense]\n');
    d = await c.diagnosed(path.join(P, 'astra.toml'));
    ok('project/toml_error', d.diagnostics.length === 1 && d.diagnostics[0].message === "unknown table 'nonsense'" && d.diagnostics[0].range.start.line === 7, d);
    c.change(path.join(P, 'astra.toml'), 2, before[0]);
    d = await c.diagnosed(path.join(P, 'astra.toml'));
    same('project/toml_fixed', d.diagnostics, []);
    // the entry must have a main
    c.change(main.file, 2, main.text.replace('main()', 'start()'));
    d = await c.diagnosed(main.file);
    same('project/entry_without_main', codes(d), ['E0106']);
    same('project/still_changes_nothing', state(), locked);
  }, { client: { env: lonely } });

  // two projects and a loose file in one workspace
  source('lib2/astra.toml', '[package]\nname = "lib2"\n');
  const l2 = source('lib2/src/lib.ast', 'pub process only_in_two() -> Int { return missing; }\n');
  const loose = source('loose/one.ast', 'process main() { }\n');
  await session([P, path.join(W, 'lib2'), path.join(W, 'loose')], async (c) => {
    c.open(main.file); c.open(l2.file); c.open(loose.file);
    await c.settle();
    same('project/several', [c.of(main.file).length, c.of(l2.file).map((x) => x.code), c.of(loose.file).length], [0, ['E0102'], 0]);
    const ws = (await c.request('workspace/symbol', { query: 'only_in_two' })).map((x) => x.name);
    same('project/symbols_of_several', ws, ['only_in_two']);
    c.notify('workspace/didChangeWorkspaceFolders', { event: { added: [], removed: [{ uri: uriOf(path.join(W, 'lib2')), name: 'lib2' }] } });
    same('project/folder_removed', (await c.request('workspace/symbol', { query: 'only_in_two' })).length, 1);   // still open
    // a name of one project that another one of the workspace uses as a package
    const tools = source('tools/src/lib.ast', 'pub process to$1ol() -> Int { return 7; }\n');
    source('unrelated/astra.toml', '[package]\nname = "unrelated"\n');
    source('unrelated/src/main.ast', 'process tool() { }\nprocess main() { tool(); }\n');
    c.notify('workspace/didChangeWorkspaceFolders', { event: { added: [{ uri: uriOf(path.join(W, 'tools')), name: 'tools' }, { uri: uriOf(path.join(W, 'unrelated')), name: 'unrelated' }], removed: [] } });
    c.open(tools.file);
    const files = (list) => list.map((x) => path.relative(W, pathOf(x)).toLowerCase().replace(/\\/g, '/')).sort();
    let r = await c.request('textDocument/references', doc(tools, 1, { context: { includeDeclaration: true } }));
    same('project/references_in_a_project_that_uses_it', files(r.map((x) => x.uri)), ['app/src/main.ast', 'tools/src/lib.ast']);
    r = await c.request('textDocument/references', doc(main, 2, { context: { includeDeclaration: true } }));
    same('project/references_from_the_user', files(r.map((x) => x.uri)), ['app/src/main.ast', 'tools/src/lib.ast']);
    r = await c.request('textDocument/rename', doc(tools, 1, { newName: 'gadget' }));
    same('project/rename_in_a_project_that_uses_it', files(r.documentChanges.map((x) => x.textDocument.uri)), ['app/src/main.ast', 'tools/src/lib.ast']);
    c.change(main.file, 2, main.text.replace('help()', 'missing()'));
    r = await c.ask('textDocument/rename', doc(tools, 1, { newName: 'gadget' }));
    ok('project/rename_not_with_errors_there', r.error && r.error.message.toLowerCase().includes('app\\src\\main.ast'), r);
    c.change(main.file, 3, main.text);
    same('project/still_good', (await c.request('textDocument/hover', doc(main, 1))).contents.value.includes('package json 1.0.0'), true);
    c.close(l2.file);
    same('project/folder_and_file_gone', (await c.request('workspace/symbol', { query: 'only_in_two' })).length, 0);
  }, { client: { env: lonely } });
};

// --------------------------------------------------------- unfinished code ---
tests.recovery = async () => session([W], async (c) => {
  // names stay known although the text is wrong somewhere
  const s = source('rec/a.ast', `struct P { Int x; }
process good(Int n) -> Int { return n; }
process broken(Int a, { io.println(a);
process after() { P p; p.x$1 = go$2od(1); }
process main() { after(); Int = ; good(
`);
  c.open(s.file);
  let r = await c.request('textDocument/hover', doc(s, 1));
  ok('recovery/field', r && r.contents.value.includes('Int x'), r);
  r = await c.request('textDocument/definition', doc(s, 2));
  same('recovery/definition', r && span(r.range), '1:8-1:12');
  r = await c.request('textDocument/documentSymbol', { textDocument: { uri: s.uri } });
  same('recovery/outline', r.map((x) => x.name), ['P', 'good', 'broken', 'after', 'main']);
  // while it is typed, letter by letter, everything is asked for
  const text = fs.readFileSync(path.join(ROOT, 'tests/run/' + fs.readdirSync(path.join(ROOT, 'tests/run')).filter((n) => /struct.*\.ast$/.test(n))[0]), 'utf8').replace(/\r\n/g, '\n');
  const f = path.join(W, 'rec', 'typed.ast');
  c.open(f, '');
  let v = 2;
  let line = 0;
  let character = 0;
  const failed = [];
  for (let i = 0; i < Math.min(text.length, 1500); i++) {
    c.change(f, v++, [{ range: { start: { line, character }, end: { line, character } }, text: text[i] }]);
    if (text[i] === '\n') { line++; character = 0; } else { character++; }
    const p = { textDocument: { uri: uriOf(f) }, position: { line, character } };
    const what = ['completion', 'hover', 'signatureHelp', 'documentSymbol', 'definition', 'semanticTokens/full', 'documentHighlight'];
    const a = await c.ask('textDocument/' + what[i % what.length], p);
    if (a.error) { failed.push([i, what[i % what.length], a.error]); }
  }
  same('recovery/typed', failed, []);
});

// Sources with parts taken out, doubled and swapped: the server answers everything.
tests.fuzz = async () => {
  let seed = Number(process.env.SEED || 14);
  const rnd = (n) => { seed = (seed * 1103515245 + 12345) & 0x7fffffff; return seed % n; };
  const rounds = Number(process.env.ROUNDS || 400);
  const pool = [];
  for (const d of ['tests/run', 'tests/modules/run', 'tests/std', 'tests/diagnostics', 'tests/lifetime/pos', 'std/string', 'std/collections']) {
    for (const n of fs.readdirSync(path.join(ROOT, d))) {
      const f = path.join(ROOT, d, n);
      if (n.endsWith('.ast') && fs.statSync(f).size < 30000) { pool.push(f); }
    }
  }
  await session([], async (c) => {
    const what = ['completion', 'hover', 'signatureHelp', 'definition', 'references', 'documentSymbol', 'semanticTokens/full', 'documentHighlight', 'prepareRename', 'rename', 'formatting'];
    const failed = [];
    for (let i = 0; i < rounds; i++) {
      const f = pool[rnd(pool.length)];
      const text = fs.readFileSync(f, 'utf8');
      const parts = text.match(/[A-Za-z_]\w*|\s+|\d+|./gs) || [];
      for (let k = 1 + rnd(4); k > 0; k--) {
        const at = rnd(parts.length);
        const kind = rnd(5);
        if (kind === 0) { parts.splice(at, 1 + rnd(8)); }
        else if (kind === 1) { parts.splice(at, 0, parts[rnd(parts.length)] || ';'); }
        else if (kind === 2) { parts[at] = ['.', '(', ')', '{', '}', '"', '/*', '#use ', 'process ', 'struct ', '[', '\u00e4', '\0'][rnd(13)]; }
        else if (kind === 3) { const b = rnd(parts.length); [parts[at], parts[b]] = [parts[b], parts[at]]; }
        else { parts.length = at + 1; }
      }
      const bad = parts.join('');
      const g = path.join(path.dirname(f), 'fuzz_not_there.ast');
      c.open(g, bad);
      const lines = bad.split('\n');
      for (let q = 0; q < 6; q++) {
        const line = rnd(lines.length);
        const method = what[rnd(what.length)];
        const character = rnd(lines[line].length + 1);
        const a = await c.ask('textDocument/' + method, { textDocument: { uri: uriOf(g) }, position: { line, character }, context: { includeDeclaration: true }, newName: 'zz_new', options: {} });
        if (a.error && a.error.code !== -32803) { failed.push([f, i, method, line, character, a.error]); fs.writeFileSync(path.join(W, `fuzz_failed_${failed.length}.ast`), bad); }
      }
      if (i % 4 === 0) { await c.settle(); }
      c.close(g);
      if (c.code !== undefined || failed.length > 3) { break; }
    }
    ok('fuzz/answers', failed.length === 0 && c.code === undefined, failed);
  });
};

// Conversations that once went wrong, as they were (made shorter); a message without an id
// is a notification.
tests.replay = async () => {
  const dir = path.join(ROOT, 'tests', 'lsp', 'replay');
  for (const n of fs.readdirSync(dir)) {
    const text = fs.readFileSync(path.join(dir, n), 'utf8').replace(/ROOT\//g, uriOf(ROOT) + '/');
    await session([], async (c) => {
      for (const m of JSON.parse(text)) { if (m.id === undefined) { c.notify(m.method, m.params); } else { await c.ask(m.method, m.params); } }
      await c.settle();
      ok(`replay/${n}`, c.code === undefined && c.published > 0 && [...c.diagnostics.values()].every((d) => d.diagnostics.every((x) => /^[ -~]*$/.test(x.message))), [...c.diagnostics.values()]);
    });
  }
};

// Many edits: memory does not grow with them, and the last text counts.
tests.long_session = async () => session([W], async (c) => {
  const text = fs.readFileSync(path.join(ROOT, 'selfhost', '45_escape.ast'), 'utf8').replace(/\r\n/g, '\n');
  const f = path.join(W, 'long.ast');
  const rss = () => Number(/(\d+)/.exec(execFileSync('powershell', ['-NoProfile', '-Command', `(Get-Process -Id ${c.child.pid}).PrivateMemorySize64`]).toString())[1]);
  c.open(f, text);
  let v = 2;
  const edit = () => c.change(f, v++, [{ range: { start: { line: 0, character: 0 }, end: { line: 0, character: 0 } }, text: v % 2 ? '//\n' : '// x\n' }]);
  for (let i = 0; i < 300; i++) { edit(); if (i % 10 === 0) { await c.request('textDocument/documentSymbol', { textDocument: { uri: uriOf(f) } }); } }
  await c.settle();
  const one = rss();
  for (let i = 0; i < 2000; i++) { edit(); if (i % 10 === 0) { await c.request('textDocument/documentSymbol', { textDocument: { uri: uriOf(f) } }); } }
  await c.settle();
  const two = rss();
  ok('long_session/memory', two - one < 48 * 1048576, `${(one / 1048576).toFixed(1)} MiB, then ${(two / 1048576).toFixed(1)} MiB`);
  same('long_session/version', c.diagnostics.get(uriOf(f)).version, v - 1);
  // a burst of edits: only versions that were current are published, in order
  const versions = [];
  c.listeners.push((m) => { if (m.method === 'textDocument/publishDiagnostics') { versions.push(m.params.version); } });
  for (let i = 0; i < 100; i++) { edit(); }
  await c.settle();
  ok('long_session/burst', versions.length < 60 && versions[versions.length - 1] === v - 1 && versions.every((x, i) => i === 0 || x > versions[i - 1]), versions);
});

async function main() {
  if (!fs.existsSync(SERVER)) { console.log(`FAIL lsp: ${SERVER} is missing -- bash tools/build_lsp.sh`); console.log('passed: 0   failed: 1'); process.exit(1); }
  fs.rmSync(W, { recursive: true, force: true });
  fs.mkdirSync(W, { recursive: true });
  for (const [name, run] of Object.entries(tests)) {
    if (only.length && !only.includes(name)) { continue; }
    current = name;
    try { await run(); } catch (e) { ok(`${name}/completed`, false, e.stack); }
  }
  console.log(`passed: ${pass}   failed: ${fail}`);
  process.exit(fail ? 1 : 0);
}
main();
