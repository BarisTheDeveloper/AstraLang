// A language client for tests: starts the server, speaks JSON-RPC with it and keeps
// what it publishes. No packages needed.
'use strict';
const { spawn } = require('child_process');
const path = require('path');
const fs = require('fs');

const ROOT = path.resolve(__dirname, '..', '..');
const SERVER = process.env.ASTRA_LSP || path.join(ROOT, 'build', 'self', 'astra-lsp.exe');

function uriOf(file) {
  const p = path.resolve(file).replace(/\\/g, '/');
  return 'file:///' + p[0].toLowerCase() + p.slice(1).split('/').map(encodeURIComponent).join('/');
}
function pathOf(uri) {
  return path.normalize(decodeURIComponent(uri.replace(/^file:\/\/\//, '')));
}

class Client {
  constructor(options = {}) {
    this.child = spawn(options.server || SERVER, options.args || [], {
      cwd: options.cwd || ROOT, env: Object.assign({}, process.env, options.env || {}), stdio: ['pipe', 'pipe', 'pipe'],
    });
    this.next = 1;
    this.waiting = new Map();
    this.diagnostics = new Map();     // uri -> the last published parameters
    this.published = 0;
    this.logs = [];
    this.stderr = '';
    this.buffer = Buffer.alloc(0);
    this.listeners = [];
    this.bad = [];                    // output that is not a message
    this.closed = new Promise((done) => this.child.on('close', (code) => { this.code = code; done(code); }));
    this.closed.then(() => {
      for (const w of this.waiting.values()) { w({ error: { code: 0, message: 'the server ended' } }); }
      this.waiting.clear();
    });
    this.child.stdin.on('error', () => {});
    this.child.stderr.on('data', (d) => { this.stderr += d; });
    this.child.stdout.on('data', (d) => this.take(d));
  }

  take(data) {
    this.buffer = Buffer.concat([this.buffer, data]);
    while (true) {
      const head = this.buffer.indexOf('\r\n\r\n');
      if (head < 0) { return; }
      const m = /^Content-Length: (\d+)$/.exec(this.buffer.slice(0, head).toString());
      if (!m) { this.bad.push(this.buffer.toString()); this.buffer = Buffer.alloc(0); return; }
      const end = head + 4 + Number(m[1]);
      if (this.buffer.length < end) { return; }
      const text = this.buffer.slice(head + 4, end).toString('utf8');
      this.buffer = this.buffer.slice(end);
      let msg;
      try { msg = JSON.parse(text); } catch (e) {
        this.bad.push(text);        // whoever waits for it would wait for ever
        for (const w of this.waiting.values()) { w({ error: { code: 1, message: 'an answer is not JSON' } }); }
        this.waiting.clear();
        continue;
      }
      this.message(msg);
    }
  }

  message(msg) {
    if (msg.jsonrpc !== '2.0') { this.bad.push(JSON.stringify(msg)); }
    if (msg.method === 'textDocument/publishDiagnostics') {
      this.diagnostics.set(msg.params.uri, msg.params);
      this.published++;
    } else if (msg.method === 'window/logMessage') { this.logs.push(msg.params.message); }
    else if (this.waiting.has(msg.id)) {
      const w = this.waiting.get(msg.id);
      this.waiting.delete(msg.id);
      w(msg);
    } else { (this.strays = this.strays || []).push(msg); }
    for (const l of this.listeners.slice()) { l(msg); }
  }

  raw(text) { this.child.stdin.write(text); }
  send(msg) {
    const body = Buffer.from(JSON.stringify(Object.assign({ jsonrpc: '2.0' }, msg)), 'utf8');
    this.child.stdin.write(Buffer.concat([Buffer.from(`Content-Length: ${body.length}\r\n\r\n`), body]));
  }
  notify(method, params) { this.send({ method, params }); }
  // the whole answer: { result } or { error }
  ask(method, params, id) {
    if (id === undefined) { id = this.next++; }
    return new Promise((done) => { this.waiting.set(id, done); this.send({ id, method, params }); });
  }
  async request(method, params) {
    const r = await this.ask(method, params);
    if (r.error) { throw new Error(`${method}: ${r.error.code} ${r.error.message}`); }
    return r.result;
  }

  async start(folders = [], extra = {}) {
    const r = await this.request('initialize', Object.assign({
      processId: process.pid, rootUri: folders[0] ? uriOf(folders[0]) : null,
      workspaceFolders: folders.map((f) => ({ uri: uriOf(f), name: path.basename(f) })),
      capabilities: {
        workspace: { workspaceEdit: { documentChanges: true } },
        textDocument: { hover: { contentFormat: ['markdown', 'plaintext'] } },
      },
      initializationOptions: { debounce: 0 },
    }, extra));
    this.notify('initialized', {});
    return r;
  }
  open(file, text, version = 1) {
    if (text === undefined) { text = fs.readFileSync(file, 'utf8'); }
    this.notify('textDocument/didOpen', { textDocument: { uri: uriOf(file), languageId: 'astra', version, text } });
    return uriOf(file);
  }
  change(file, version, changes) {
    if (typeof changes === 'string') { changes = [{ text: changes }]; }
    this.notify('textDocument/didChange', { textDocument: { uri: uriOf(file), version }, contentChanges: changes });
  }
  close(file) { this.notify('textDocument/didClose', { textDocument: { uri: uriOf(file) } }); }

  // the next diagnostics of the file, or with a test the first that pass it
  diagnosed(file, test = () => true, ms = 20000) {
    const uri = uriOf(file).toLowerCase();
    return new Promise((done, fail) => {
      const timer = setTimeout(() => { stop(); fail(new Error(`no diagnostics for ${file}`)); }, ms);
      const listen = (msg) => {
        if (msg.method === 'textDocument/publishDiagnostics' && msg.params.uri.toLowerCase() === uri && test(msg.params)) { stop(); done(msg.params); }
      };
      const stop = () => { clearTimeout(timer); this.listeners.splice(this.listeners.indexOf(listen), 1); };
      this.listeners.push(listen);
    });
  }
  // until the server has nothing more to publish
  async settle() {
    let n = -1;
    while (n !== this.published) {
      n = this.published;
      await new Promise((d) => setTimeout(d, 60));
      await this.request('astra/status', {});
    }
  }
  of(file) {
    const d = this.diagnostics.get(uriOf(file));
    return d ? d.diagnostics : [];
  }
  at(file, line, character) { return { textDocument: { uri: uriOf(file) }, position: { line, character } }; }
  async stop() {
    await this.request('shutdown', null);
    this.notify('exit');
    return this.closed;
  }
}

module.exports = { Client, uriOf, pathOf, ROOT, SERVER };
