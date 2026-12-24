// JSON-RPC with a language server over its standard input and output. Knows nothing of
// VS Code, so tests can use it alone.
'use strict';
const { spawn } = require('child_process');

const CANCELLED = -32800;

class Connection {
  // on: { notification(method, params), end(code, wanted), log(text), trace(text) }
  constructor(command, args, options, on) {
    this.on = on;
    this.next = 1;
    this.waiting = new Map();
    this.parts = [];
    this.size = 0;
    this.need = -1;              // bytes of the message that is coming, -1: its header
    this.ended = false;
    this.stopping = false;
    try {
      this.child = spawn(command, args, Object.assign({ stdio: ['pipe', 'pipe', 'pipe'], windowsHide: true }, options));
    } catch (e) {                    // Windows: the file is not a program
      this.ended = true;
      this.closed = Promise.resolve(-1);
      this.on.log(`cannot run ${command}: ${e.message}`);
      Promise.resolve().then(() => this.on.end(-1, this.stopping));
      return;
    }
    this.closed = new Promise((done) => {
      const end = (code) => {
        if (this.ended) { return; }
        this.ended = true;
        for (const w of this.waiting.values()) { w.reject(new Error('the language server ended')); }
        this.waiting.clear();
        done(code);
        this.on.end(code, this.stopping);
      };
      this.child.on('error', (e) => { this.on.log(`cannot run ${command}: ${e.message}`); end(-1); });
      this.child.on('close', end);
    });
    this.child.stdin.on('error', () => {});          // it ended: `close` follows
    this.child.stderr.on('data', (d) => this.on.log(String(d).trimEnd()));
    this.child.stdout.on('data', (d) => this.take(d));
  }

  take(data) {
    this.parts.push(data);
    this.size += data.length;
    while (true) {
      if (this.need >= 0 && this.size < this.need) { return; }
      let all = this.parts.length === 1 ? this.parts[0] : Buffer.concat(this.parts);
      if (this.need < 0) {
        const head = all.indexOf('\r\n\r\n');
        this.parts = [all];
        if (head < 0) { return; }
        const m = /content-length: *(\d+)/i.exec(all.toString('latin1', 0, head));
        if (!m) {
          this.on.log('the language server sent something that is not a message; it is stopped');
          this.kill();
          return;
        }
        this.need = Number(m[1]);
        all = all.subarray(head + 4);
        this.parts = [all];
        this.size = all.length;
        continue;
      }
      const text = all.toString('utf8', 0, this.need);
      all = all.subarray(this.need);
      this.parts = [all];
      this.size = all.length;
      this.need = -1;
      let message;
      try { message = JSON.parse(text); } catch (e) { this.on.log(`the language server sent bad JSON: ${e.message}`); continue; }
      this.on.trace(`<- ${text}`);
      this.receive(message);
    }
  }

  receive(message) {
    if (message.method !== undefined) {
      if (message.id !== undefined) {               // the server has no requests that we know
        this.send({ id: message.id, error: { code: -32601, message: 'not supported by this client' } });
      } else { this.on.notification(message.method, message.params || {}); }
      return;
    }
    const w = this.waiting.get(message.id);
    if (!w) { return; }
    this.waiting.delete(message.id);
    if (message.error) {
      const e = new Error(message.error.message);
      e.code = message.error.code;
      w.reject(e);
    } else { w.resolve(message.result); }
  }

  send(message) {
    if (this.ended || !this.child.stdin.writable) { return; }
    const text = JSON.stringify(Object.assign({ jsonrpc: '2.0' }, message));
    this.on.trace(`-> ${text}`);
    this.child.stdin.write(`Content-Length: ${Buffer.byteLength(text)}\r\n\r\n${text}`);
  }

  notify(method, params) { this.send({ method, params }); }

  // token: a CancellationToken of VS Code, or nothing
  request(method, params, token) {
    if (this.ended) { return Promise.reject(new Error('the language server is not running')); }
    const id = this.next++;
    return new Promise((resolve, reject) => {
      let listener;
      const done = (f) => (x) => { if (listener) { listener.dispose(); } f(x); };
      this.waiting.set(id, { resolve: done(resolve), reject: done(reject) });
      this.send({ id, method, params });
      if (token) { listener = token.onCancellationRequested(() => this.notify('$/cancelRequest', { id })); }
    });
  }

  kill() { if (this.child) { this.child.kill(); } }

  // politely first, then not
  async stop(patience = 2000) {
    if (this.ended) { return; }
    this.stopping = true;
    const timer = setTimeout(() => this.kill(), patience);
    this.request('shutdown', null).catch(() => {}).then(() => this.notify('exit'));
    await this.closed;
    clearTimeout(timer);
  }
}

module.exports = { Connection, CANCELLED };
