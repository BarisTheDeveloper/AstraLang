// The same extension in a real VS Code. Opens a window for some seconds, with a
// profile of its own; not part of the test suite:
//   node editors/vscode/test/real.js [path of Code.exe]
// VS Code calls run() below inside the extension host.
'use strict';
const fs = require('fs');
const path = require('path');

const EXT = path.resolve(__dirname, '..');
const ROOT = path.resolve(EXT, '..', '..');
const W = path.join(ROOT, 'build', 'vscode_real');
const RESULT = path.join(W, 'result.txt');

async function run() {
  const vscode = require('vscode');
  const lines = [];
  const save = () => fs.writeFileSync(RESULT, lines.join('\n') + '\n');
  const ok = (name, good, detail) => { lines.push(`${good ? 'ok  ' : 'FAIL'} real/${name}${good ? '' : ` ${JSON.stringify(detail)}`}`); save(); };
  const until = async (what, f) => {
    for (let i = 0; i < 600; i++) { const r = await f(); if (r) { return r; } await new Promise((d) => setTimeout(d, 50)); }
    throw new Error(`waited too long for ${what}`);
  };
  try {
    const main = vscode.Uri.file(path.join(W, 'a b', 'src', 'main.ast'));
    const doc = await vscode.workspace.openTextDocument(main);
    const editor = await vscode.window.showTextDocument(doc);
    ok('language', doc.languageId === 'astra', doc.languageId);
    const ext = vscode.extensions.all.find((e) => e.id === 'astra-lang.astra-language');
    await until('activation', () => ext && ext.isActive);
    const problems = () => vscode.languages.getDiagnostics(main);
    const bad = await until('diagnostics', () => (problems().length ? problems() : undefined));
    ok('diagnostics', bad[0].code === 'E0102' && bad[0].source === 'Astra', bad);
    const at = (text, more = 0) => doc.positionAt(doc.getText().indexOf(text) + more);
    await editor.edit((b) => b.replace(new vscode.Range(at('nothing'), at('nothing', 7)), 'twice(2)'));
    await until('no diagnostics', () => problems().length === 0);
    ok('cleared', true);
    const call = (name, ...args) => vscode.commands.executeCommand(name, main, ...args);
    const c = await call('vscode.executeCompletionItemProvider', at('p.x', 2));
    ok('completion', c.items.some((i) => i.label === 'x' && i.detail === 'Int'), c.items.length);
    const h = await call('vscode.executeHoverProvider', at('twice(', 1));
    ok('hover', h.length === 1 && h[0].contents.map((m) => m.value).join('').includes('Doubles.'), h);
    const d = await call('vscode.executeDefinitionProvider', at('twice(', 1));
    ok('definition', d.length === 1 && d[0].uri.fsPath.endsWith('lib.ast') && d[0].range.start.line === 1, d);
    ok('references', (await call('vscode.executeReferenceProvider', at('twice(', 1))).length === 2);
    const s = await call('vscode.executeSignatureHelpProvider', at('twice(', 6));
    ok('signature', s.signatures[0].label.includes('twice(Int n)'), s);
    ok('outline', (await call('vscode.executeDocumentSymbolProvider')).some((x) => x.name === 'P' && x.children.length === 1));
    ok('workspace_symbols', (await vscode.commands.executeCommand('vscode.executeWorkspaceSymbolProvider', 'twice')).some((x) => x.name === 'twice'));
    const t = await call('vscode.provideDocumentSemanticTokens');
    ok('semantic_tokens', t && t.data.length > 0);
    const r = await call('vscode.executeDocumentRenameProvider', at('twice(', 1), 'double_it');
    ok('rename', r.entries().length === 2, r);
    const f = await call('vscode.executeFormatDocumentProvider', { tabSize: 4, insertSpaces: true });
    ok('format', f.length > 0, f);
    const e = new vscode.WorkspaceEdit();
    e.set(main, f);
    await vscode.workspace.applyEdit(e);
    ok('formatted', doc.getText().includes('process main() {\n    P p;') && (await call('vscode.executeFormatDocumentProvider', { tabSize: 4, insertSpaces: true }) || []).length === 0, doc.getText());
    await vscode.commands.executeCommand('astra.restartServer');
    const again = await until('the server after a restart', async () => { const x = await call('vscode.executeHoverProvider', at('twice(', 1)); return x.length ? x : undefined; });
    ok('restart', again.length === 1);
  } catch (e) { ok('completed', false, e.stack); }
}

// the grammar, with the TextMate engine of VS Code instead of textmate.js
async function grammar(code, ok) {
  try {
    // it is in an archive: a header that lists the files, then their contents
    const found = [];
    const look = (d, depth) => {
      for (const n of fs.readdirSync(d, { withFileTypes: true })) {
        const p = path.join(d, n.name);
        if (n.name === 'node_modules.asar') { found.push(p); } else if (n.isDirectory() && depth > 0) { look(p, depth - 1); }
      }
    };
    look(path.dirname(code), 3);
    const archive = fs.readFileSync(found[0]);
    const size = archive.readUInt32LE(12);
    const files = JSON.parse(archive.toString('utf8', 16, 16 + size)).files;
    const begin = 8 + archive.readUInt32LE(4);
    const load = (name) => {
      const f = files[name].files.release.files['main.js'];
      const to = path.join(W, 'engine', `${name}.js`);
      fs.mkdirSync(path.dirname(to), { recursive: true });
      fs.writeFileSync(to, archive.subarray(begin + Number(f.offset), begin + Number(f.offset) + f.size));
      return require(to);
    };
    const tm = load('vscode-textmate');
    const onig = load('vscode-oniguruma');
    await onig.loadWASM({ data: fs.readFileSync(path.join(`${found[0]}.unpacked`, 'vscode-oniguruma', 'release', 'onig.wasm')) });
    const file = path.join(EXT, 'syntaxes', 'astra.tmLanguage.json');
    const registry = new tm.Registry({
      onigLib: Promise.resolve({ createOnigScanner: (p) => new onig.OnigScanner(p), createOnigString: (x) => new onig.OnigString(x) }),
      loadGrammar: async () => tm.parseRawGrammar(fs.readFileSync(file, 'utf8'), file),
    });
    const grammar = await registry.loadGrammar('source.astra');
    const mine = require('./textmate').load(JSON.parse(fs.readFileSync(file, 'utf8')));
    let tokens = 0;
    const wrong = [];
    const all = [];
    const walk = (d) => { for (const n of fs.readdirSync(d)) { const p = path.join(d, n); if (fs.statSync(p).isDirectory()) { walk(p); } else if (n.endsWith('.ast')) { all.push(p); } } };
    for (const n of ['selfhost', 'lsp', 'std', 'tests/run', 'tests/diagnostics', 'tests/std']) { walk(path.join(ROOT, n)); }
    for (const p of all) {
      const text = fs.readFileSync(p, 'utf8');
      if (/[^\r\n]{20000}/.test(text)) { continue; }        // VS Code leaves such lines alone, too
      const here = mine(text);
      let state = tm.INITIAL;
      text.split(/\r\n|\r|\n/).forEach((line, i) => {
        const r = grammar.tokenizeLine(line, state);
        state = r.ruleStack;
        const flat = (list) => { const out = []; for (const x of list) { for (let k = x.start; k < x.end; k++) { out[k] = x.scopes.join(' '); } } return out.join('\n'); };
        tokens += r.tokens.length;
        if (flat(r.tokens.map((x) => ({ start: x.startIndex, end: Math.min(x.endIndex, line.length), scopes: x.scopes }))) !== flat(here[i].map((x) => ({ start: x.start, end: x.start + x.text.length, scopes: x.scopes })))) { wrong.push(`${p}:${i + 1}`); }
      });
    }
    ok(`grammar_as_in_the_tests (${tokens} tokens)`, wrong.length === 0 && tokens > 100000, wrong.slice(0, 5));
  } catch (e) { ok('grammar', false, e.stack); }
}

async function launch() {
  const { spawn, spawnSync } = require('child_process');
  const code = process.argv[2] || [process.env.LOCALAPPDATA, process.env.ProgramFiles].filter(Boolean)
    .map((d) => (d === process.env.ProgramFiles ? path.join(d, 'Microsoft VS Code', 'Code.exe') : path.join(d, 'Programs', 'Microsoft VS Code', 'Code.exe'))).find((p) => fs.existsSync(p));
  if (!code) { console.log('no VS Code found: give the path of Code.exe'); process.exit(2); }
  fs.rmSync(W, { recursive: true, force: true });
  const write = (n, t) => { const f = path.join(W, n); fs.mkdirSync(path.dirname(f), { recursive: true }); fs.writeFileSync(f, t); };
  write('a b/astra.toml', '[package]\nname = "app"\n');
  write('a b/src/lib.ast', '// Doubles.\npub process twice(Int n) -> Int { return 2 * n; }\n');
  write('a b/src/main.ast', '#use "lib.ast"\nstruct P { Int x; }\nprocess main( ) {\nP p;\np.x = nothing;\nio.println(p.x);\n}\n');
  write('profile/User/settings.json', JSON.stringify({ 'astra.server.path': process.env.ASTRA_LSP || path.join(ROOT, 'build', 'self', 'astra-lsp.exe'), 'telemetry.telemetryLevel': 'off', 'update.mode': 'none', 'workbench.startupEditor': 'none', 'extensions.autoUpdate': false }));
  const env = Object.assign({}, process.env);
  for (const k of Object.keys(env)) { if (/^(ELECTRON_|VSCODE_)/.test(k)) { delete env[k]; } }
  const child = spawn(code, [path.join(W, 'a b'), `--extensionDevelopmentPath=${EXT}`, `--extensionTestsPath=${__filename}`, `--user-data-dir=${path.join(W, 'profile')}`,
    `--extensions-dir=${path.join(W, 'extensions')}`, '--disable-workspace-trust', '--skip-welcome', '--skip-release-notes', '--disable-gpu'], { env, stdio: 'ignore' });
  const late = setTimeout(() => spawnSync('taskkill', ['/T', '/F', '/PID', String(child.pid)]), 90000);
  const status = await new Promise((done) => child.on('close', done));
  clearTimeout(late);
  let text = fs.existsSync(RESULT) ? fs.readFileSync(RESULT, 'utf8') : '';
  const ok = (name, good, detail) => { text += `${good ? 'ok  ' : 'FAIL'} real/${name}${good ? '' : ` ${JSON.stringify(detail)}`}\n`; };
  ok('ended', status === 0, status);
  await grammar(code, ok);
  // the package installs, into a folder of this test
  const vsix = path.join(W, 'astra.vsix');
  spawnSync(process.execPath, [path.join(ROOT, 'tools', 'package_vscode.js'), vsix]);
  const cli = path.join(path.dirname(code), 'bin', 'code.cmd');
  const own = `--user-data-dir "${path.join(W, 'profile2')}" --extensions-dir "${path.join(W, 'installed')}"`;
  const sh = (line) => { const r = spawnSync(`"${cli}" ${own} ${line}`, { shell: true, encoding: 'utf8', env, timeout: 60000 }); return r.stdout + r.stderr; };
  const said = sh(`--install-extension "${vsix}"`);
  const list = sh('--list-extensions --show-versions');
  ok('installs', /astra-lang\.astra-language@0\.14\.0/.test(list), said + list);
  process.stdout.write(text);
  const bad = (text.match(/^FAIL/gm) || []).length;
  console.log(`passed: ${(text.match(/^ok /gm) || []).length}   failed: ${bad}`);
  process.exit(bad ? 1 : 0);
}

module.exports = { run };
if (require.main === module) { launch(); }
