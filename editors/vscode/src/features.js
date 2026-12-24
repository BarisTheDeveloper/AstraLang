// Between the types of the protocol and those of VS Code.
'use strict';
const vscode = require('vscode');

const SELECTOR = [{ language: 'astra', scheme: 'file' }, { language: 'astra', scheme: 'untitled' }];

const positionOut = (p) => ({ line: p.line, character: p.character });
const rangeOut = (r) => ({ start: positionOut(r.start), end: positionOut(r.end) });
const range = (r) => new vscode.Range(r.start.line, r.start.character, r.end.line, r.end.character);
const location = (l) => new vscode.Location(vscode.Uri.parse(l.uri), range(l.range));
const edit = (e) => new vscode.TextEdit(range(e.range), e.newText);
const markup = (m) => (m.kind === 'markdown' ? new vscode.MarkdownString(m.value) : m.value);

function diagnostic(d) {
  const out = new vscode.Diagnostic(range(d.range), d.message, d.severity - 1);      // VS Code counts from 0
  out.source = d.source;
  out.code = d.code;
  out.tags = d.tags;
  return out;
}

function symbol(s) {
  const out = new vscode.DocumentSymbol(s.name, s.detail || '', s.kind - 1, range(s.range), range(s.selectionRange));
  out.children = (s.children || []).map(symbol);
  return out;
}

function completion(i) {
  const out = new vscode.CompletionItem(i.label, i.kind - 1);
  out.detail = i.detail;
  out.sortText = i.sortText;
  if (i.documentation) { out.documentation = markup(i.documentation); }
  return out;
}

// server: what answers (extension.js); returns what is to be disposed
function register(server) {
  const L = vscode.languages;
  const C = server.capabilities;
  const at = (d, p) => ({ textDocument: { uri: d.uri.toString() }, position: positionOut(p) });
  const file = (d) => ({ textDocument: { uri: d.uri.toString() } });
  const list = async (method, params, token, f) => ((await server.ask(method, params, token)) || []).map(f);
  const formatting = (o) => ({ tabSize: o.tabSize, insertSpaces: o.insertSpaces });
  return [
    L.registerCompletionItemProvider(SELECTOR, {
      provideCompletionItems: async (d, p, token) => {
        const r = await server.ask('textDocument/completion', at(d, p), token);
        return r && new vscode.CompletionList(r.items.map(completion), r.isIncomplete);
      },
    }, ...C.completionProvider.triggerCharacters),
    L.registerHoverProvider(SELECTOR, {
      provideHover: async (d, p, token) => {
        const r = await server.ask('textDocument/hover', at(d, p), token);
        return r && new vscode.Hover(markup(r.contents), r.range && range(r.range));
      },
    }),
    L.registerDefinitionProvider(SELECTOR, {
      provideDefinition: async (d, p, token) => { const r = await server.ask('textDocument/definition', at(d, p), token); return r && location(r); },
    }),
    L.registerReferenceProvider(SELECTOR, {
      provideReferences: (d, p, context, token) => list('textDocument/references', Object.assign(at(d, p), { context: { includeDeclaration: context.includeDeclaration } }), token, location),
    }),
    L.registerDocumentHighlightProvider(SELECTOR, {
      provideDocumentHighlights: (d, p, token) => list('textDocument/documentHighlight', at(d, p), token, (h) => new vscode.DocumentHighlight(range(h.range), h.kind ? h.kind - 1 : undefined)),
    }),
    L.registerRenameProvider(SELECTOR, {
      // what goes wrong here is told to the user: a rename that is not safe is refused
      prepareRename: async (d, p, token) => {
        const r = await server.ask('textDocument/prepareRename', at(d, p), token, true);
        if (!r) { throw new Error('nothing here can be renamed'); }
        return { range: range(r.range), placeholder: r.placeholder };
      },
      provideRenameEdits: async (d, p, newName, token) => {
        const r = await server.ask('textDocument/rename', Object.assign(at(d, p), { newName }), token, true);
        const out = new vscode.WorkspaceEdit();
        if (!r) { return out; }
        for (const c of r.documentChanges || []) { out.set(vscode.Uri.parse(c.textDocument.uri), c.edits.map(edit)); }
        for (const [uri, edits] of Object.entries(r.changes || {})) { out.set(vscode.Uri.parse(uri), edits.map(edit)); }
        return out;
      },
    }),
    L.registerSignatureHelpProvider(SELECTOR, {
      provideSignatureHelp: async (d, p, token) => {
        const r = await server.ask('textDocument/signatureHelp', at(d, p), token);
        if (!r) { return undefined; }
        const out = new vscode.SignatureHelp();
        out.signatures = r.signatures.map((s) => {
          const i = new vscode.SignatureInformation(s.label, s.documentation && markup(s.documentation));
          i.parameters = (s.parameters || []).map((q) => new vscode.ParameterInformation(q.label));
          return i;
        });
        out.activeSignature = r.activeSignature || 0;
        out.activeParameter = r.activeParameter || 0;
        return out;
      },
    }, ...C.signatureHelpProvider.triggerCharacters),
    L.registerDocumentSymbolProvider(SELECTOR, { provideDocumentSymbols: (d, token) => list('textDocument/documentSymbol', file(d), token, symbol) }),
    L.registerWorkspaceSymbolProvider({
      provideWorkspaceSymbols: (query, token) => list('workspace/symbol', { query }, token,
        (s) => new vscode.SymbolInformation(s.name, s.kind - 1, s.containerName || '', location(s.location))),
    }),
    L.registerDocumentFormattingEditProvider(SELECTOR, {
      provideDocumentFormattingEdits: (d, o, token) => list('textDocument/formatting', Object.assign(file(d), { options: formatting(o) }), token, edit),
    }),
    L.registerDocumentRangeFormattingEditProvider(SELECTOR, {
      provideDocumentRangeFormattingEdits: (d, r, o, token) => list('textDocument/rangeFormatting', Object.assign(file(d), { range: rangeOut(r), options: formatting(o) }), token, edit),
    }),
    L.registerDocumentSemanticTokensProvider(SELECTOR, {
      provideDocumentSemanticTokens: async (d, token) => {
        const r = await server.ask('textDocument/semanticTokens/full', file(d), token);
        return r && new vscode.SemanticTokens(new Uint32Array(r.data));
      },
    }, new vscode.SemanticTokensLegend(C.semanticTokensProvider.legend.tokenTypes, C.semanticTokensProvider.legend.tokenModifiers)),
  ];
}

module.exports = { register, diagnostic, rangeOut, range, SELECTOR };
