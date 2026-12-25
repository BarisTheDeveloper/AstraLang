// As much of a TextMate grammar as Astra's needs: match, begin/end, captures, include.
// Scopes come out as VS Code would give them; editors/vscode/test/real.js compares.
'use strict';

function load(grammar) {
  const seen = new Map();
  const rx = (s) => { if (!seen.has(s)) { seen.set(s, new RegExp(s, 'dgm')); } return seen.get(s); };
  const flat = (patterns) => patterns.flatMap((p) => {
    if (p.include === '$self') { return flat(grammar.patterns); }
    if (p.include) { const r = grammar.repository[p.include.slice(1)]; return r.match || r.begin ? [r] : flat(r.patterns); }
    return p.match || p.begin ? [p] : flat(p.patterns);
  });

  // -> per line a list of { text, start, scopes }
  return (text) => {
    const stack = [{ rules: flat(grammar.patterns), scopes: [grammar.scopeName] }];
    return text.split(/\r\n|\r|\n/).map((line) => {
      const out = [];
      const put = (a, b, scopes) => { if (b > a) { out.push({ text: line.slice(a, b), start: a, scopes }); } };
      let at = 0;
      for (let steps = 0; steps < 1000000; steps++) {
        const top = stack[stack.length - 1];
        let best;
        let rule;
        if (top.end) { const r = rx(top.end); r.lastIndex = at; best = r.exec(line); }
        for (const p of top.rules) {
          const r = rx(p.match || p.begin);
          r.lastIndex = at;
          const m = r.exec(line);
          if (m && (!best || m.index < best.index)) { best = m; rule = p; }
        }
        if (!best) { put(at, line.length, top.scopes); break; }
        put(at, best.index, top.scopes);
        const end = best.index + best[0].length;
        const whole = (c, scopes) => (c && c['0'] ? [...scopes, c['0'].name] : scopes);
        if (!rule) { put(best.index, end, whole(top.endCaptures, top.scopes)); stack.pop(); }
        else if (rule.begin) {
          const scopes = [...top.scopes, rule.name];
          put(best.index, end, whole(rule.beginCaptures, scopes));
          stack.push({ rules: flat(rule.patterns || []), end: rule.end, endCaptures: rule.endCaptures, scopes });
        } else {
          const scopes = rule.name ? [...top.scopes, rule.name] : top.scopes;
          let from = best.index;
          for (const [n, c] of Object.entries(rule.captures || {})) {
            if (!best.indices[n]) { continue; }
            put(from, best.indices[n][0], scopes);
            put(best.indices[n][0], best.indices[n][1], [...scopes, c.name]);
            from = best.indices[n][1];
          }
          put(from, end, scopes);
        }
        at = end;
        if (at >= line.length && !stack[stack.length - 1].end) { break; }
      }
      return out;
    });
  };
}
module.exports = { load };
