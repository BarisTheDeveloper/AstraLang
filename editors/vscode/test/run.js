// Tests of the extension without VS Code: node editors/vscode/test/run.js [--verbose]
// The module `vscode` is a stand-in (mock.js); the language server is the real one.
'use strict';
const fs = require('fs');
const path = require('path');
const { execFileSync } = require('child_process');
const { make, Uri, Position } = require('./mock');
const { load } = require('./textmate');

const EXT = path.resolve(__dirname, '..');
const ROOT = path.resolve(EXT, '..', '..');
const SERVER = process.env.ASTRA_LSP || path.join(ROOT, 'build', 'self', 'astra-lsp.exe');
const W = path.join(ROOT, 'build', 'vscode_tmp');
const verbose = process.argv.includes('--verbose');
let pass = 0;
let fail = 0;
function ok(name, good, detail) {
  if (good) { pass++; if (verbose) { console.log(`ok   vscode/${name}`); } return; }
  fail++;
  console.log(`FAIL vscode/${name}`);
  if (detail !== undefined) { console.log('     ' + JSON.stringify(detail).slice(0, 1200)); }
}
const same = (name, got, want) => ok(name, JSON.stringify(got) === JSON.stringify(want), { want, got });
const json = (f) => JSON.parse(fs.readFileSync(path.join(EXT, f), 'utf8'));
async function until(what, f, time = 10000) {
  const end = Date.now() + time;
  while (Date.now() < end) { const r = f(); if (r) { return r; } await new Promise((d) => setTimeout(d, 10)); }
  throw new Error(`waited too long for ${what}`);
}
function write(name, text) {
  const f = path.join(W, name);
  fs.mkdirSync(path.dirname(f), { recursive: true });
  fs.writeFileSync(f, text);
  return f;
}
function running(pid) { try { process.kill(pid, 0); return true; } catch (e) { return false; } }

// the extension in an editor; its server is stopped afterwards
async function editor(options, run) {
  const e = make(options);
  const ext = e.extension(path.join(EXT, 'src', 'extension.js'));
  const context = { subscriptions: [], extension: { packageJSON: json('package.json') } };
  const api = await ext.activate(context);
  e.server = api.server;
  try { await run(e); } finally {
    const pid = api.server.live && api.server.live.child && api.server.live.child.pid;
    await ext.deactivate();
    for (const s of context.subscriptions) { s.dispose(); }
    if (pid) { ok(`${options.name}/server_gone`, !running(pid)); }
  }
}

// ---------------------------------------------------------------- manifest ---
function manifest() {
  const p = json('package.json');
  same('manifest/language', p.contributes.languages.map((l) => [l.id, l.extensions]), [['astra', ['.ast']]]);
  for (const f of [p.main, p.contributes.languages[0].configuration, p.contributes.grammars[0].path]) { ok(`manifest/${path.basename(f)}`, fs.existsSync(path.join(EXT, f))); }
  same('manifest/activation', p.activationEvents, ['onLanguage:astra', 'workspaceContains:astra.toml']);
  ok('manifest/no_packages', !p.dependencies && !p.devDependencies && !fs.existsSync(path.join(EXT, 'node_modules')));
  const sources = fs.readdirSync(path.join(EXT, 'src')).map((f) => fs.readFileSync(path.join(EXT, 'src', f), 'utf8')).join('\n');
  const used = [...sources.matchAll(/settings\(\)\.get\('([\w.]+)'/g)].map((m) => `astra.${m[1]}`);
  same('manifest/settings', [...new Set(used)].sort(), Object.keys(p.contributes.configuration.properties).sort());
  const commands = [...sources.matchAll(/registerCommand\('([\w.]+)'/g)].map((m) => m[1]);
  same('manifest/commands', commands.sort(), p.contributes.commands.map((c) => c.command).sort());
  ok('manifest/no_developer_paths', !/[A-Za-z]:[\\/]{1,2}\w/.test(sources.replace(/https?:\/\/\S+/g, '')) && !/Users/.test(sources));
}

function packaging() {
  const out = path.join(W, 'astra.vsix');
  const run = () => execFileSync(process.execPath, [path.join(ROOT, 'tools', 'package_vscode.js'), out]);
  run();
  const first = fs.readFileSync(out);
  // Windows' own tar reads zip files and checks their sums
  const tar = path.join(process.env.SystemRoot, 'System32', 'tar.exe');
  const names = execFileSync(tar, ['-tf', out]).toString().trim().split(/\r?\n/);
  ok('package/files', ['[Content_Types].xml', 'extension.vsixmanifest', 'extension/package.json', 'extension/src/extension.js', 'extension/syntaxes/astra.tmLanguage.json'].every((n) => names.includes(n))
    && !names.some((n) => n.includes('test')), names);
  const text = execFileSync(tar, ['-xOf', out, 'extension/src/client.js']).toString();
  ok('package/content', text === fs.readFileSync(path.join(EXT, 'src', 'client.js'), 'utf8').replace(/\r\n/g, '\n'));
  run();
  ok('package/repeatable', first.equals(fs.readFileSync(out)));
}

function language() {
  const l = json('language-configuration.json');
  same('language/comments', l.comments, { lineComment: '//', blockComment: ['/*', '*/'] });
  same('language/brackets', l.brackets.map((b) => b.join('')), ['{}', '[]', '()']);
  const up = new RegExp(l.indentationRules.increaseIndentPattern);
  const down = new RegExp(l.indentationRules.decreaseIndentPattern);
  const lines = [['process main() {', 1, 0], ['    if (a) {   // why', 1, 0], ['    } else {', 1, 1], ['}', 0, 1], ['struct P { Int x; }', 0, 0], ['    Int a = 1;', 0, 0]];
  same('language/indentation', lines.map(([t]) => [t, up.test(t) ? 1 : 0, down.test(t) ? 1 : 0]), lines);
}

// ----------------------------------------------------------------- grammar ---
function grammar() {
  const tokenize = load(json('syntaxes/astra.tmLanguage.json'));
  const scope = (text, word, nth = 0) => {
    const all = tokenize(text).flat().filter((t) => t.text === word);
    return all[nth] ? all[nth].scopes.slice(1).map((s) => s.replace(/\.astra$/, '')).join(' ') : 'not a token';
  };
  const cases = [
    ['process add(Int left) -> Int {', 'process', 'storage.type.function'], ['process add(Int left) -> Int {', 'add', 'entity.name.function'],
    ['process add(Int left) -> Int {', 'Int', 'support.type.primitive'], ['process add(Int left) -> Int {', 'left', 'variable.other'],
    ['process add(Int left) -> Int {', '->', 'keyword.operator.arrow'], ['process add(Point p, Int b) {', 'Point', 'entity.name.type'],
    ['struct Point { Int x; }', 'struct', 'storage.type.struct'], ['struct Point { Int x; }', 'Point', 'entity.name.type.struct'],
    ['pub const Int A = 1;', 'pub', 'storage.modifier.visibility'], ['priv global Int A;', 'global', 'storage.modifier'], ['prot process f() {', 'prot', 'storage.modifier.visibility'],
    ['pub const Int A = 1;', 'const', 'storage.modifier'], ['Point[3] all;', 'Point', 'entity.name.type'], ['Point p = q;', 'Point', 'entity.name.type'],
    ['Ptr[Point] p = new Point;', 'Ptr', 'support.type.pointer'], ['Ptr[Point] p = new Point;', 'Point', 'entity.name.type'], ['Ptr[Point] p = new Point;', 'new', 'keyword.operator.memory'],
    ['x = new Point;', 'Point', 'entity.name.type'], ['delete p;', 'delete', 'keyword.operator.memory'], ['p = null;', 'null', 'constant.language.null'],
    ['#use std.math', 'use', 'keyword.control.import'], ['#use std.math', '#', 'keyword.control.import'], ['#use std.math', 'std.math', 'entity.name.namespace'],
    ['#use "lib/a.ast"', '"', 'string.quoted.double'], ['#use "lib/a.ast"', 'lib/a.ast', 'string.quoted.double'],
    ['Int use = 1;', 'use', 'variable.other'], ['if (a == true) { }', 'if', 'keyword.control'], ['if (a == true) { }', 'true', 'constant.language.boolean'],
    ['if (a == true) { }', '==', 'keyword.operator.comparison'], ['return x;', 'return', 'keyword.control'], ['return x;', 'x', 'variable.other'],
    ['io.println(a);', 'io', 'support.module'], ['io.println(a);', 'println', 'support.function.io'], ['io.print(a);', 'print', 'support.function.io'],
    ['f(1);', 'f', 'entity.name.function.call'], ['math.abs(1);', 'abs', 'entity.name.function.call'], ['p.x = 1;', 'x', 'variable.other.member'], ['p.x = 1;', '.', 'punctuation.accessor'],
    ['a = 12;', '12', 'constant.numeric.integer'], ['a = 1.50;', '1.50', 'constant.numeric.float'], ['a1 = 2;', 'a1', 'variable.other'],
    ['a = "x // y"; // z', 'x // y', 'string.quoted.double'], ['a = "x // y"; // z', '// z', 'comment.line.double-slash'],
    ['a = "x\\n";', '\\n', 'string.quoted.double constant.character.escape'], ['a = "x\\q";', '\\q', 'string.quoted.double invalid.illegal.escape'],
    ['a = "x\\\\"; b = 1;', 'b', 'variable.other'], ['a = "\\""; b = 1;', 'b', 'variable.other'], ["c = '\\''; b = 1;", 'b', 'variable.other'], ["c = 'x';", 'x', 'string.quoted.single'],
    ['a = "open\nb = 1;', 'b', 'variable.other'], ['/* a\n b */ c = 1;', ' b ', 'comment.block'], ['/* a\n b */ c = 1;', 'c', 'variable.other'], ['/* "a */ b;', 'b', 'variable.other'],
    ['"/*"; b;', 'b', 'variable.other'], ['class x;', 'class', 'keyword.other.reserved'], ['a <<= 1;', '<<=', 'keyword.operator.assignment.compound'], ['a << 1;', '<<', 'keyword.operator.shift'],
    ['a && !b', '&&', 'keyword.operator.logical'], ['a && !b', '!', 'keyword.operator.logical'], ['i++', '++', 'keyword.operator.increment'], ['a % ~b', '~', 'keyword.operator.bitwise'],
    ['"a ${b} c";', 'a ', 'string.quoted.double'], ['"a ${b} c";', '${', 'string.quoted.double meta.embedded punctuation.section.embedded.begin'], ['"a ${b} c";', 'b', 'string.quoted.double meta.embedded variable.other'],
    ['"a ${b} c";', ' c', 'string.quoted.double'], ['"${f("x")}"; b;', 'x', 'string.quoted.double meta.embedded string.quoted.double'], ['"${f("x")}"; b;', 'b', 'variable.other'],
    ['"\\${b}"', '\\$', 'string.quoted.double constant.character.escape'], ['"${a\nb;', 'b', 'variable.other'], ['"${a\nb;', 'a', 'string.quoted.double meta.embedded variable.other'],
    ['let x = 1;', 'let', 'storage.type.let'], ['let x = 1;', 'x', 'variable.other'], ['let = 1;', 'let', 'variable.other'], ['const X = 1;', 'X', 'variable.other'],
    ['for each (x in xs) { }', 'for each', 'keyword.control'], ['for each (x in xs) { }', 'in', 'keyword.control.in'], ['for each (x in "ab") { }', 'x', 'variable.other'],
    ['enum Color { Red }', 'enum', 'storage.type.enum'], ['enum Color { Red }', 'Color', 'entity.name.type.enum'], ['switch (x) { case Red: }', 'switch', 'keyword.control'], ['switch (x) { case Red: }', 'case', 'keyword.control'], ['default:', 'default', 'keyword.control'],
    ['Int in = 1;', 'in', 'variable.other'], ['for each (Int in in xs) { }', 'xs', 'variable.other'], ['for (each;', 'each', 'keyword.other.reserved'],
    ['processor = 1;', 'processor', 'variable.other'], ['iff = 1;', 'iff', 'variable.other'], ['Integer = 1;', 'Integer', 'variable.other'],
  ];
  for (const [text, word, want] of cases) { const got = scope(text, word); ok(`grammar/${text.replace(/\s+/g, ' ')}/${word}`, got === want, { want, got }); }

  // every token of every source of this repository gets the kind it has for the lexer
  const sources = fs.readFileSync(path.join(ROOT, 'selfhost', '10_lexer.ast'), 'utf8');
  const words = [...sources.slice(sources.indexOf('process kw_name'), sources.indexOf('global String[65536] NAMES')).matchAll(/return "(\w+)"/g)].map((m) => m[1]);
  same('grammar/keywords_of_the_lexer', words.length, 47);
  const kind = (t) => {
    const s = t.scopes.slice(t.scopes.lastIndexOf('meta.embedded.astra') + 1);       // in `${}`: what it is there
    return (s.find((x) => /^(comment|string)\./.test(x)) || s[s.length - 1]).split('.')[0];
  };
  const all = [];
  const walk = (d) => { for (const n of fs.readdirSync(d)) { const f = path.join(d, n); if (fs.statSync(f).isDirectory()) { walk(f); } else if (n.endsWith('.ast')) { all.push(f); } } };
  for (const d of ['selfhost', 'lsp', 'std', 'tests/run', 'tests/runtime', 'tests/warnings', 'tests/lifetime', 'tests/modules', 'tests/std']) { walk(path.join(ROOT, d)); }
  const wrong = [];
  let count = 0;
  for (const f of all) {
    const text = fs.readFileSync(f, 'utf8');
    const byLine = tokenize(text);
    const lines = text.split(/\r\n|\r|\n/);
    // the lexer's own rules, over the whole text
    const re = /\/\/[^\r\n]*|\/\*[\s\S]*?\*\/|"(?:\\.|\$(?!\{)|[^"\\\r\n$])*(?:"|\$\{)|'(?:\\.|[^'\\\r\n])*'|[A-Za-z_]\w*|\d+(?:\.\d+)?|[^\s\w]/g;
    let line = 0;
    let begin = 0;
    let from = 0;
    let m;
    let before = '';
    const open = [];                                 // per `${`: the braces open in it
    const behind = /\}(?:\\.|\$(?!\{)|[^"\\\r\n$])*(?:"|\$\{)/y;
    while ((m = re.exec(text))) {
      let piece = false;                             // `} text` behind a value
      if (open.length && m[0] === '{') { open[open.length - 1]++; }
      if (open.length && m[0] === '}' && --open[open.length - 1] < 0) {
        behind.lastIndex = m.index;
        m = behind.exec(text);
        re.lastIndex = behind.lastIndex;
        open.pop();
        piece = true;
      }
      if ((m[0][0] === '"' || piece) && m[0].endsWith('${')) { open.push(0); }
      for (let i = from; i < m.index; i++) { if (text[i] === '\n' || (text[i] === '\r' && text[i + 1] !== '\n')) { line++; begin = i + 1; } }
      from = m.index;
      const col = m.index - begin;
      const t = byLine[line].find((x) => x.start <= col && col < x.start + x.text.length);
      const c = m[0][0];
      let want;
      if (piece) { want = ['punctuation']; }
      else if (m[0].startsWith('//') || m[0].startsWith('/*')) { want = ['comment']; }
      else if (c === '"' || c === "'") { want = ['string']; }
      else if (/\d/.test(c)) { want = ['constant']; }
      else if (words.includes(m[0])) { want = ['keyword', 'storage', 'constant', 'support']; }
      else if (/\w/.test(c)) { want = before === '#' ? ['keyword'] : m[0] === 'let' ? ['storage', 'variable'] : m[0] === 'in' ? ['keyword', 'variable'] : ['variable', 'entity', 'support']; }
      else if (c === '.') { want = ['punctuation', 'entity']; }
      else if (/[(){}[\],;#:+\-*/%&|^~!=<>]/.test(c)) { want = ['keyword', 'punctuation']; }
      else { want = ['source']; }                    // no token of the language
      const got = t ? kind(t) : 'nothing';
      if (!want.includes(got)) { wrong.push(`${path.relative(ROOT, f)}:${line + 1}: ${m[0].slice(0, 20)} is ${got}`); }
      before = m[0];
      count++;
    }
    if (lines.length !== byLine.length) { wrong.push(f); }
  }
  ok('grammar/repository', wrong.length === 0 && count > 100000, { count, wrong: wrong.slice(0, 5) });
}

// ------------------------------------------------------- finding the server ---
function finding() {
  const { findServer } = require('../src/find');
  const a = write('find/bin dir/astra-lsp.exe', '');
  const b = write('find/astra/build/self/astra-lsp.exe', '');
  write('find/astra/build/astra.exe', '');
  const d = (n) => path.join(W, 'find', n);
  const find = (o) => { const r = findServer(Object.assign({ setting: '', folders: [], trusted: true, env: {} }, o)); return r.path; };
  same('find/exe', find({ setting: a }), a);
  same('find/folder', find({ setting: d('bin dir') }), a);
  same('find/quotes_and_slashes', find({ setting: `"${a.replace(/\\/g, '/')}"` }), a);
  same('find/compiler', find({ setting: d('astra/build/astra.exe') }), b);
  same('find/repository', find({ setting: d('astra') }), b);
  same('find/relative', find({ setting: 'bin dir', folders: [d('nothing'), d('.')] }), a);
  same('find/workspace_variable', find({ setting: '${workspaceFolder}\\bin dir', folders: [d('.')] }), a);
  same('find/path', find({ env: { Path: `relative;;"${d('bin dir')}";${d('astra/build')}` } }), a);
  same('find/path_with_compiler', find({ env: { PATH: d('astra/build') } }), b);
  same('find/workspace', find({ folders: [d('nothing'), d('astra')] }), b);
  same('find/not_from_untrusted', find({ folders: [d('astra')], trusted: false }), undefined);
  same('find/wrong_setting_is_an_error', find({ setting: d('no'), env: { PATH: d('bin dir') } }), undefined);
  ok('find/error', /astra\.server\.path/.test(findServer({ setting: '', folders: [], trusted: true, env: {} }).error));
}

// --------------------------------------------------------------- the editor ---
async function features() {
  const lib = write('one/lib.ast', '// Doubles.\npub process twice(Int n) -> Int { return 2 * n; }\n');
  const main = write('one/main file \u00e4.ast', '#use "lib.ast"\nstruct P { Int x; }\nprocess main( ) {\n    P p;\n    p.x = twice(1);\n    io.println(p.x);\n}\n');
  await editor({ name: 'features', folders: [path.join(W, 'one')], config: { 'astra.server.path': SERVER, 'astra.diagnostics.delay': 0 } }, async (e) => {
    const P = e.seen.providers;
    const token = { onCancellationRequested: () => ({ dispose() {} }) };
    const d = e.open(main);
    const problems = () => e.seen.diagnostics.get(d.uri.toString());
    await until('diagnostics', problems);
    same('features/no_problems', problems(), []);
    ok('features/status', e.seen.status.includes('$(check)'), e.seen.status);
    e.insert(d, 5, 18, 'q');
    const bad = await until('an error', () => problems() && problems().length && problems());
    same('features/diagnostic', [bad[0].code, bad[0].source, bad[0].severity, bad[0].range.start], ['E0112', 'Astra', 0, { line: 5, character: 17 }]);
    e.replace(d, d.text.replace('p.xq', 'p.x'));
    await until('no error', () => problems() && problems().length === 0);
    const c = await P.CompletionItem.provideCompletionItems(d, new Position(4, 6), token);
    same('features/completion', c.items.map((i) => [i.label, i.kind, i.detail]), [['x', 4, 'Int']]);
    same('features/triggers', P['CompletionItem/args'].slice(2), ['.', '"', '/', '#']);
    const h = await P.Hover.provideHover(d, new Position(4, 12), token);
    ok('features/hover', h.contents.value.includes('Doubles.') && h.range.start.character === 10, h);
    const def = await P.Definition.provideDefinition(d, new Position(4, 12), token);
    same('features/definition', [def.uri.fsPath.toLowerCase(), def.range.start.line], [lib.toLowerCase(), 1]);
    same('features/references', (await P.Reference.provideReferences(d, new Position(4, 12), { includeDeclaration: false }, token)).length, 1);
    same('features/highlight', (await P.DocumentHighlight.provideDocumentHighlights(d, new Position(3, 6), token)).length, 3);
    const pre = await P.Rename.prepareRename(d, new Position(4, 12), token);
    same('features/prepare_rename', pre.placeholder, 'twice');
    const r = await P.Rename.provideRenameEdits(d, new Position(4, 12), 'double_it', token);
    same('features/rename', [...r.files.keys()].map((u) => path.basename(Uri.parse(u).fsPath)).sort(), ['lib.ast', 'main file \u00e4.ast']);
    const refused = await P.Rename.provideRenameEdits(d, new Position(4, 12), 'while', token).then(() => '', (x) => x.message);
    ok('features/rename_refused', refused.includes('keyword'), refused);
    const s = await P.SignatureHelp.provideSignatureHelp(d, new Position(4, 16), token);
    same('features/signature', [s.signatures[0].label, s.activeParameter], ['pub process twice(Int n) -> Int', 0]);
    ok('features/symbols', (await P.DocumentSymbol.provideDocumentSymbols(d, token)).some((x) => x.name === 'P' && x.children[0].name === 'x'));
    ok('features/workspace_symbols', (await P.WorkspaceSymbol.provideWorkspaceSymbols('twice', token)).some((x) => x.name === 'twice'));
    same('features/format', (await P.Formatting.provideDocumentFormattingEdits(d, { tabSize: 4, insertSpaces: true }, token)).map((x) => x.newText), ['']);
    const whole = { start: new Position(0, 0), end: new Position(1, 0) };
    same('features/format_range', await P.RangeFormatting.provideDocumentRangeFormattingEdits(d, whole, { tabSize: 4, insertSpaces: true }, token), []);
    const t = await P.SemanticTokens.provideDocumentSemanticTokens(d, token);
    ok('features/semantic_tokens', t.data.length > 0 && t.data.length % 5 === 0 && P['SemanticTokens/args'][2].types.includes('function'));
    // cancelled: no answer and no error
    let cancel;
    const gone = P.Hover.provideHover(d, new Position(4, 12), { isCancellationRequested: true, onCancellationRequested: (f) => { cancel = f; return { dispose() {} }; } });
    cancel();
    const got = await gone;
    ok('features/cancel', got === undefined || got.contents);
    // a document of another language is not the server's
    const other = e.open(write('one/notes.txt', 'x'), 'plaintext');
    e.close(other);
    // never saved
    const u = e.open('untitled:Untitled-1', 'astra', 'process main() { a = 1; }');
    await until('an unsaved document', () => (e.seen.diagnostics.get(u.uri.toString()) || []).length === 1);
    e.close(u);
    // a file changes behind the editor's back
    fs.writeFileSync(lib, 'pub process thrice(Int n) -> Int { return 3 * n; }\n');
    e.on.Change.fire(Uri.file(lib));
    await until('the file to be read again', () => problems().some((x) => x.code === 'E0103'));
    e.close(d);
    await until('closed', () => problems().length === 0);
    ok('features/log_is_quiet', !e.seen.log.some((l) => /ignored|failed|could not|not a message/.test(l)), e.seen.log);
    same('features/no_messages', e.seen.errors, []);
    e.configure({ 'astra.trace.server': 'verbose' });
    e.open(main);
    await until('the trace', () => e.seen.log.some((l) => l.includes('-> {"jsonrpc"')) && e.seen.log.some((l) => l.includes('diagnostics: ')));
  });
}

async function lifecycle() {
  const main = write('life/main.ast', 'process main() { a = 1; }\n');
  const config = { 'astra.server.path': SERVER, 'astra.diagnostics.delay': 0 };
  await editor({ name: 'lifecycle', folders: [path.join(W, 'life')], config }, async (e) => {
    const d = e.open(main);
    const problems = () => (e.seen.diagnostics.get(d.uri.toString()) || []).length;
    const pid = () => e.server.connection && e.server.connection.child.pid;
    await until('diagnostics', problems);
    let old = pid();
    await e.seen.commands['astra.restartServer']();
    ok('lifecycle/restart', pid() && pid() !== old && !running(old));
    await until('diagnostics after the restart', problems);
    // two at once end with one server
    await Promise.all([e.seen.commands['astra.restartServer'](), e.seen.commands['astra.restartServer']()]);
    ok('lifecycle/two_restarts', pid() && running(pid()));
    // the server dies: it is started again and knows the documents
    for (let i = 1; i < 4; i++) {
      old = pid();
      process.kill(old);
      await until(`start ${i} after a crash`, () => pid() && pid() !== old);
      await until('diagnostics after a crash', problems);
    }
    same('lifecycle/no_message_yet', e.seen.errors, []);
    process.kill(pid());
    await until('the message', () => e.seen.errors.length);
    same('lifecycle/gives_up', [e.server.connection, e.seen.errors[0].choices, problems()], [undefined, ['Restart', 'Show Log'], 0]);
    const h = await e.seen.providers.Hover.provideHover(d, new Position(0, 9), undefined);
    same('lifecycle/no_server_no_answer', h, undefined);
    const r = await e.seen.providers.Rename.provideRenameEdits(d, new Position(0, 9), 'x', undefined).then(() => '', (x) => x.message);
    ok('lifecycle/no_server_no_rename', r.includes('not running'), r);
    await e.seen.commands['astra.restartServer']();
    await until('diagnostics', problems);
    e.seen.commands['astra.showLog']();
    same('lifecycle/show_log', e.seen.executed, ['show log']);
    // the setting changes to nonsense and back
    e.configure({ 'astra.server.path': 'Z:\\nowhere' });
    await until('the message', () => e.seen.errors.length === 2);
    ok('lifecycle/wrong_setting', e.seen.errors[1].text.includes('Z:\\nowhere') && !e.server.connection && e.seen.status.includes('$(warning)'), e.seen.errors);
    e.configure({ 'astra.server.path': SERVER });
    await until('the server', pid);
    await until('diagnostics', problems);
  });

  await editor({ name: 'missing', folders: [path.join(W, 'life')], config: { 'astra.server.path': path.join(W, 'none') } }, async (e) => {
    same('missing/message', e.seen.errors.map((x) => x.choices), [['Open Settings', 'Show Log']]);
    ok('missing/log', e.seen.log.some((l) => l.includes('not there: ')), e.seen.log);
    e.open(main);                         // nothing happens, nothing is thrown
    e.seen.choice = 'Open Settings';
    await e.seen.commands['astra.restartServer']();
    await until('the settings', () => e.seen.executed.includes('workbench.action.openSettings astra.server.path'));
  });

  // a program that is no language server
  await editor({ name: 'not_a_server', folders: [], config: { 'astra.server.path': write('bad/astra-lsp.exe', 'not a program') } }, async (e) => {
    await until('the message', () => e.seen.errors.length, 20000);
    ok('not_a_server/gives_up', !e.server.connection && e.seen.log.some((l) => l.includes('cannot run')), e.seen.log);
  });
}

async function folders() {
  const a = write('two/a/src/main.ast', 'process main() { }\n');
  write('two/a/astra.toml', '[package]\nname = "a"\n');
  const b = write('two/b b/src/main.ast', '#use "part.ast"\nprocess main() { part(); }\n');
  write('two/b b/src/part.ast', 'pub process part() { }\n');
  const toml = write('two/b b/astra.toml', '[package]\nname = "b"\n');
  await editor({ name: 'folders', folders: [path.join(W, 'two', 'a')], config: { 'astra.server.path': SERVER, 'astra.diagnostics.delay': 0 } }, async (e) => {
    const names = async () => (await e.seen.providers.WorkspaceSymbol.provideWorkspaceSymbols('', undefined)).map((s) => s.name);
    same('folders/one', await names(), ['main']);
    e.folders([path.join(W, 'two', 'b b')], []);
    ok('folders/added', (await names()).includes('part'), await names());
    e.folders([], [path.join(W, 'two', 'b b')]);
    same('folders/removed', await names(), ['main']);
    e.open(a);
    const d = e.open(b);
    await until('diagnostics', () => e.seen.diagnostics.get(d.uri.toString()));
    same('folders/file_of_no_folder', e.seen.diagnostics.get(d.uri.toString()), []);
    // astra.toml is the server's too, whatever language the editor sees in it
    const t = e.open(toml, 'toml');
    e.replace(t, '[package]\nname = "b"\n[what]\n');
    await until('the error in astra.toml', () => (e.seen.diagnostics.get(t.uri.toString()) || []).length === 1);
    same('folders/watches', e.seen.watchers, ['**/{*.ast,astra.toml,astra.lock}']);
  });
}

async function main() {
  fs.rmSync(W, { recursive: true, force: true });
  for (const f of [manifest, packaging, language, grammar, finding, features, lifecycle, folders]) {
    try { await f(); } catch (e) { ok(`${f.name}/completed`, false, e.stack); }
  }
  console.log(`passed: ${pass}   failed: ${fail}`);
  process.exit(fail ? 1 : 0);
}
main();
