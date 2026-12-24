// A stand-in for the module `vscode`: as much as the extension uses, and a record of
// what it did. Documents are changed through it as an editor would.
'use strict';
const Module = require('module');
const fs = require('fs');
const { pathToFileURL, fileURLToPath } = require('url');

class Emitter {
  constructor() { this.all = new Set(); this.event = (f) => { this.all.add(f); return { dispose: () => this.all.delete(f) }; }; }
  fire(x) { for (const f of [...this.all]) { f(x); } }
}
class Position { constructor(line, character) { this.line = line; this.character = character; } }
class Range { constructor(a, b, c, d) { this.start = new Position(a, b); this.end = new Position(c, d); } }
class Uri {
  constructor(text) { this.text = text; this.scheme = text.slice(0, text.indexOf(':')); }
  static parse(t) { return new Uri(t.startsWith('file:') ? Uri.file(fileURLToPath(t)).text : t); }
  static file(p) { const u = pathToFileURL(p).href; return new Uri(u.replace(/^file:\/\/\/([A-Za-z]):/, (_, d) => `file:///${d.toLowerCase()}%3A`)); }
  get fsPath() { return this.scheme === 'file' ? fileURLToPath(this.text) : this.text; }
  toString() { return this.text; }
}
const plain = (...names) => class { constructor(...values) { names.forEach((n, i) => { this[n] = values[i]; }); } };

function make(options = {}) {
  const on = {};
  for (const n of ['OpenTextDocument', 'CloseTextDocument', 'ChangeTextDocument', 'SaveTextDocument', 'ChangeWorkspaceFolders', 'ChangeConfiguration', 'GrantWorkspaceTrust', 'Create', 'Change', 'Delete']) { on[n] = new Emitter(); }
  const config = Object.assign({}, options.config);
  const seen = { log: [], errors: [], diagnostics: new Map(), providers: {}, commands: {}, watchers: [], executed: [], choice: undefined, status: '' };
  const provider = (name) => (...args) => {
    seen.providers[name] = args.find((a) => a && typeof a === 'object' && Object.keys(a).some((k) => /^(provide|prepare)/.test(k)));
    seen.providers[`${name}/args`] = args;
    return { dispose: () => { delete seen.providers[name]; } };
  };
  const vscode = {
    Position, Range, Uri,
    Location: plain('uri', 'range'), TextEdit: plain('range', 'newText'), Hover: plain('contents', 'range'), Diagnostic: plain('range', 'message', 'severity'),
    DocumentSymbol: plain('name', 'detail', 'kind', 'range', 'selectionRange'), SymbolInformation: plain('name', 'kind', 'containerName', 'location'),
    CompletionItem: plain('label', 'kind'), CompletionList: plain('items', 'isIncomplete'), MarkdownString: plain('value'), DocumentHighlight: plain('range', 'kind'),
    SignatureHelp: plain(), SignatureInformation: plain('label', 'documentation'), ParameterInformation: plain('label'),
    SemanticTokens: plain('data'), SemanticTokensLegend: plain('types', 'modifiers'),
    WorkspaceEdit: class { constructor() { this.files = new Map(); } set(uri, edits) { this.files.set(uri.toString(), edits); } },
    StatusBarAlignment: { Left: 1, Right: 2 },
    window: {
      createOutputChannel: (name) => ({ name, appendLine: (l) => seen.log.push(l), show: () => seen.executed.push('show log'), dispose() {} }),
      createStatusBarItem: () => ({ show() { seen.status = this.text; }, dispose() {} }),
      showErrorMessage: (text, ...choices) => { seen.errors.push({ text, choices }); const c = seen.choice; seen.choice = undefined; return Promise.resolve(c); },
      showInformationMessage: () => Promise.resolve(),
    },
    commands: {
      registerCommand: (n, f) => { seen.commands[n] = f; return { dispose: () => { delete seen.commands[n]; } }; },
      executeCommand: (...a) => { seen.executed.push(a.join(' ')); },
    },
    languages: {
      createDiagnosticCollection: () => ({ set: (u, d) => seen.diagnostics.set(u.toString(), d), clear: () => seen.diagnostics.clear(), dispose() {} }),
    },
    workspace: {
      workspaceFolders: (options.folders || []).map((f, index) => ({ uri: Uri.file(f), name: f, index })),
      textDocuments: [],
      isTrusted: options.trusted !== false,
      getConfiguration: (section) => ({ get: (k, d) => (config[`${section}.${k}`] === undefined ? d : config[`${section}.${k}`]) }),
      createFileSystemWatcher: (glob) => { seen.watchers.push(glob); return { onDidCreate: on.Create.event, onDidChange: on.Change.event, onDidDelete: on.Delete.event, dispose() {} }; },
    },
  };
  for (const n of ['CompletionItem', 'Hover', 'Definition', 'Reference', 'DocumentHighlight', 'Rename', 'SignatureHelp', 'DocumentSymbol', 'WorkspaceSymbol']) { vscode.languages[`register${n}Provider`] = provider(n); }
  vscode.languages.registerDocumentFormattingEditProvider = provider('Formatting');
  vscode.languages.registerDocumentRangeFormattingEditProvider = provider('RangeFormatting');
  vscode.languages.registerDocumentSemanticTokensProvider = provider('SemanticTokens');
  for (const n of Object.keys(on)) { vscode.workspace[`onDid${n}`] = on[n].event; }

  const docs = vscode.workspace.textDocuments;
  const editor = {
    vscode, seen, on, config,
    open(file, languageId = 'astra', text = fs.readFileSync(file, 'utf8')) {
      const d = { uri: file.includes('untitled:') ? new Uri(file) : Uri.file(file), languageId, version: 1, text, getText() { return this.text; } };
      docs.push(d);
      on.OpenTextDocument.fire(d);
      return d;
    },
    replace(d, text) {
      const lines = d.text.split('\n');
      const range = new Range(0, 0, lines.length - 1, lines[lines.length - 1].length);
      d.text = text;
      d.version += 1;
      on.ChangeTextDocument.fire({ document: d, contentChanges: [{ range, text }] });
    },
    insert(d, line, character, text) {
      const lines = d.text.split('\n');
      lines[line] = lines[line].slice(0, character) + text + lines[line].slice(character);
      d.text = lines.join('\n');
      d.version += 1;
      on.ChangeTextDocument.fire({ document: d, contentChanges: [{ range: new Range(line, character, line, character), text }] });
    },
    close(d) { docs.splice(docs.indexOf(d), 1); on.CloseTextDocument.fire(d); },
    configure(values) { Object.assign(config, values); on.ChangeConfiguration.fire({ affectsConfiguration: (k) => Object.keys(values).some((v) => v === k || v.startsWith(`${k}.`)) }); },
    folders(added, removed) {
      const w = vscode.workspace;
      const gone = w.workspaceFolders.filter((f) => removed.some((r) => Uri.file(r).text === f.uri.text));
      const fresh = added.map((f) => ({ uri: Uri.file(f), name: f }));
      w.workspaceFolders = w.workspaceFolders.filter((f) => !gone.includes(f)).concat(fresh);
      on.ChangeWorkspaceFolders.fire({ added: fresh, removed: gone });
    },
    // the extension, loaded afresh with this `vscode`
    extension(file) {
      const usual = Module._load;
      Module._load = function (name, ...rest) { return name === 'vscode' ? vscode : usual.call(this, name, ...rest); };
      try {
        for (const k of Object.keys(require.cache)) { if (/editors[\\/]vscode[\\/]src[\\/]/.test(k)) { delete require.cache[k]; } }
        return require(file);
      } finally { Module._load = usual; }
    },
  };
  return editor;
}
module.exports = { make, Uri, Position };
