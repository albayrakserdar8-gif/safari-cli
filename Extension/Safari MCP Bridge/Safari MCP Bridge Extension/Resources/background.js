// Safari CLI Bridge: connects to the local safari daemon (safari-cli) and carries out its
// requests. The daemon and this page each prove they know the token in
// ~/.config/safari-mcp/token before any request runs.
'use strict';
const PORTS = [47391, 47392, 47393, 47394, 47395, 47396, 47397, 47398, 47399];
const enc = new TextEncoder();
let token = null;

async function getToken() {
  if (token) return token;
  try {
    const r = await browser.runtime.sendNativeMessage('com.sadopc.safari-mcp', { op: 'token' });
    token = (r && r.token) || null;
  } catch (e) { token = null; }
  return token;
}
const hex = (buf) => [...new Uint8Array(buf)].map((b) => b.toString(16).padStart(2, '0')).join('');
const nonce = () => hex(crypto.getRandomValues(new Uint8Array(16)));
async function hmac(msg) {
  const k = await crypto.subtle.importKey('raw', enc.encode(token), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  return hex(await crypto.subtle.sign('HMAC', k, enc.encode(msg)));
}

// The page outlives every tab: a map keyed by request id must not grow without end.
function cap(map, max) {
  while (map.size > max) map.delete(map.keys().next().value);
}

// Per-tab facts the page cannot report itself.
const status = new Map();   // tab id -> HTTP status of the last top-level load
const reqs = new Map();     // tab id -> recent requests, as log lines
const started = new Map();  // request id -> start time
browser.webRequest.onBeforeRequest.addListener((d) => {
  if (d.tabId < 0) return;
  // Safari can label iframe loads main_frame too; only frame 0 is the tab's document.
  if (d.type === 'main_frame' && d.frameId === 0) reqs.set(d.tabId, []);
  started.set(d.requestId, d.timeStamp);
  cap(started, 2000);
}, { urls: ['<all_urls>'] });
// Requests that safari route sent to its mock server, by request id: the URL the page asked for.
const MOCK = /^http:\/\/127\.0\.0\.1:474\d\d\/m\//;
const mocked = new Map();
browser.webRequest.onBeforeRedirect.addListener((d) => {
  if (d.tabId >= 0 && MOCK.test(d.redirectUrl || '') && !mocked.has(d.requestId)) {
    mocked.set(d.requestId, d.url);
    cap(mocked, 500);
  }
}, { urls: ['<all_urls>'] });
const authed = new Set();
function done(d, st) {
  if (d.tabId < 0) return;
  if (d.type === 'main_frame' && d.frameId === 0) status.set(d.tabId, st);
  const t0 = started.get(d.requestId); started.delete(d.requestId);
  const list = reqs.get(d.tabId) || []; reqs.set(d.tabId, list);
  let url = d.url, note = '';
  if (mocked.has(d.requestId)) { url = mocked.get(d.requestId); mocked.delete(d.requestId); note = ' (mocked)'; } else if (MOCK.test(url)) note = ' (mocked)';
  list.push(`${d.type} ${st || 'ERR'} ${url} ${t0 ? Math.round(d.timeStamp - t0) : 0}ms${note}`);
  if (list.length > 300) list.shift();
}
browser.webRequest.onCompleted.addListener((d) => done(d, d.statusCode), { urls: ['<all_urls>'] });
browser.webRequest.onErrorOccurred.addListener((d) => done(d, 0), { urls: ['<all_urls>'] });
// Top-level responses Safari saves instead of showing (downloads), counted per tab, so a click
// that started one can say so (safari's act reads the count before and after).
const dls = new Map();
browser.webRequest.onHeadersReceived.addListener((d) => {
  if (d.tabId < 0 || d.type !== 'main_frame' || d.frameId !== 0) return;
  const h = (n) => ((d.responseHeaders || []).find((x) => x.name.toLowerCase() === n) || {}).value || '';
  if (/^\s*attachment/i.test(h('content-disposition')) || /^application\/(octet-stream|zip|gzip|x-[\w.+-]+)/i.test(h('content-type'))) {
    dls.set(d.tabId, (dls.get(d.tabId) || 0) + 1);
  }
}, { urls: ['<all_urls>'] }, ['responseHeaders']);
const portRules = new Map(); // daemon port -> its session rule ids (safari route)
let nextRule = 1;
browser.tabs.onRemoved.addListener((id) => {
  status.delete(id); reqs.delete(id); dls.delete(id);
});
// Tabs opened lately (safari adopts the popups its own tabs open): Safari's tab id, window,
// opener (-1 when Safari does not say), first known URL, and a counter the daemon reads before
// an action, so only tabs born after it count.
const born = [];
let bornN = 0;
browser.tabs.onCreated.addListener((t) => {
  born.push({ k: ++bornN, x: t.id, w: t.windowId, o: t.openerTabId == null ? -1 : t.openerTabId, u: t.url || t.pendingUrl || '' });
  if (born.length > 50) born.shift();
});
// Tabs each daemon works in (safari open): their console capture and dialog answers start as
// each page commits, not when safari first touches it. Dropped with the daemon's connection.
const agentTabs = new Map(); // daemon port -> Set of tab ids
// Any main.js op arms the page. Right at commit the script can still land in the document being
// left (or before main.js), so it is retried until the new document's main.js answers (true).
const ARM = `(function(){if(location.href==='about:blank')return false;var ok=false,h=function(){ok=true};document.addEventListener('__smcp_r',h);
document.dispatchEvent(new CustomEvent('__smcp_q',{detail:'{"op":"ncount"}'}));document.removeEventListener('__smcp_r',h);return ok})()`;
async function armTab(tab) {
  for (let n = 0; n < 40; n++) {
    const r = await browser.tabs.executeScript(tab, { code: ARM, runAt: 'document_start' }).catch(() => null);
    if (r && r[0] === true) return;
    await new Promise((res) => setTimeout(res, 15));
  }
}
browser.webNavigation.onCommitted.addListener((d) => {
  if (d.frameId !== 0) return;
  for (const s of agentTabs.values()) if (s.has(d.tabId)) { armTab(d.tabId); return; }
});

// Tabs are addressed by window id + 1-based index, plus what the daemon expects there (tab
// count of the window, URL). A mismatch answers "stale" and nothing runs.
async function tabAt(m) {
  const ts = (await browser.tabs.query({ windowId: m.w })).sort((a, b) => a.index - b.index);
  if (m.n >= 0 && ts.length !== m.n) return null;
  const t = ts[m.i - 1];
  if (!t) return null;
  if (m.x != null && t.id !== m.x) return null; // the position now holds another tab
  if (m.u && m.u !== '*' && (t.url || '') !== m.u) return null;
  return t;
}

function markAgent(port, id) {
  if (id == null) return;
  const s = agentTabs.get(port) || new Set();
  s.add(id);
  agentTabs.set(port, s);
}

const ops = {
  async tabs() {
    const wins = await browser.windows.getAll({ populate: true, windowTypes: ['normal'] });
    wins.sort((a, b) => (b.focused ? 1 : 0) - (a.focused ? 1 : 0));
    const out = [];
    for (const w of wins) for (const t of w.tabs.sort((a, b) => a.index - b.index)) {
      out.push({ id: t.id, w: w.id, i: t.index + 1, cur: t.active, ...(w.incognito ? { p: 1 } : {}), title: t.title || '', url: t.url || '' });
    }
    return { ok: out, v: 2 }; // v 2: tab ops check the tab id `x`
  },
  async run(m) {
    const t = await tabAt(m);
    if (!t) return { stale: 1 };
    let r;
    try {
      r = await browser.tabs.executeScript(t.id, { code: m.code, frameId: m.frame || 0, matchAboutBlank: true });
    } catch (e) {
      const msg = String((e && e.message) || e);
      if (/permission|not allowed|access/i.test(msg)) {
        return { err: 'The Safari CLI Bridge extension has no access to this site. In Safari > Settings > Extensions, allow it on every website.' };
      }
      r = null; // a script that fails gives no value
    }
    const v = r && r[0];
    const after = await browser.tabs.get(t.id).catch(() => t);
    return { ok: v == null ? '' : typeof v === 'string' ? v : JSON.stringify(v), url: after.url || '' };
  },
  async seturl(m) { const t = await tabAt(m); if (!t) return { stale: 1 }; await browser.tabs.update(t.id, { url: m.url }); return { ok: 1 }; },
  async close(m) { const t = await tabAt(m); if (!t) return { stale: 1 }; await browser.tabs.remove(t.id); return { ok: 1 }; },
  async select(m) { const t = await tabAt(m); if (!t) return { stale: 1 }; await browser.tabs.update(t.id, { active: true }); return { ok: 1 }; },
  async raise(m) {
    const t = await tabAt(m); if (!t) return { stale: 1 };
    await browser.tabs.update(t.id, { active: true });
    await browser.windows.update(t.windowId, { focused: true });
    return { ok: 1 };
  },
  // A tab safari opens is its agent tab from its first load on (see agentTabs): the tab is
  // created blank, marked, and only then sent to the URL.
  async newtab(m, port) {
    const mark = id => markAgent(port, id);
    if (m.w != null) {
      try {
        const t = await browser.tabs.create({ windowId: m.w, active: false });
        mark(t.id);
        if (m.url) await browser.tabs.update(t.id, { url: m.url });
        return { tab: t.id, w: t.windowId, i: t.index + 1 };
      } catch (e) { /* window gone */ }
    }
    const w = await browser.windows.create({ focused: false });
    const t = w.tabs && w.tabs[0];
    if (t) { mark(t.id); if (m.url) await browser.tabs.update(t.id, { url: m.url }); }
    return { tab: t && t.id, w: w.id, i: 1 };
  },
  // Safari may ignore incognito; open blank, check, and only then load the URL so a normal
  // window never sends the page the user's cookies.
  async newpriv(m, port) {
    const w = await browser.windows.create({ incognito: true, focused: false });
    const t = w.tabs && w.tabs[0];
    if (!w.incognito || !t) { await browser.windows.remove(w.id).catch(() => {}); return { no: 1 }; }
    markAgent(port, t.id);
    if (m.url) await browser.tabs.update(t.id, { url: m.url });
    return { tab: t.id, w: w.id };
  },
  async status(m) { const t = await tabAt({ w: m.w, i: m.i, n: -1, x: m.x }); return { ok: (t && status.get(t.id)) || 0 }; },
  async dls(m) { const t = await tabAt({ w: m.w, i: m.i, n: -1, x: m.x }); return { ok: (t && dls.get(t.id)) || 0 }; },
  async reqs(m) { const t = await tabAt({ w: m.w, i: m.i, n: -1, x: m.x }); return { ok: (t && reqs.get(t.id)) || [] }; },
  async frames(m) {
    const t = await tabAt(m); if (!t) return { stale: 1 };
    const fs = (await browser.webNavigation.getAllFrames({ tabId: t.id })) || [];
    return { ok: fs.filter((f) => f.frameId !== 0).map((f) => ({ id: f.frameId, parent: f.parentFrameId, url: f.url })) };
  },
  async win(m) { const w = await browser.windows.get(m.w); return { x: w.left, y: w.top, width: w.width, height: w.height, focused: w.focused }; },
  // Network rules of one daemon (safari route --global): the full list, replacing that daemon's
  // earlier rules. Safari applies them to every tab whatever tabIds say. Priorities: Safari takes
  // the higher one between actions but the LOWER one between two redirects, so redirects come
  // first, numbered newest-lowest; then the allow rule for the mock server (beats every
  // redirect); then blocks and header rules, newest highest.
  async rules(m, port) {
    const dnr = browser.declarativeNetRequest;
    if (!dnr || !dnr.updateSessionRules) return { err: 'this Safari has no declarativeNetRequest' };
    const old = portRules.get(port) || [];
    const list = m.rules || [];
    const redirs = list.filter((r) => r.action.type === 'redirect').length;
    let nr = redirs, na = redirs + 1, nh = redirs + 1;
    const add = list.map((r) => ({ id: nextRule++, priority: r.action.type === 'redirect' ? nr-- : r.action.type === 'allow' ? na : ++nh, action: r.action, condition: r.condition }));
    await dnr.updateSessionRules({ removeRuleIds: old, addRules: add });
    if (add.length) portRules.set(port, add.map((r) => r.id)); else portRules.delete(port);
    return { ok: list.length };
  },
  // Debugging (safari --ext): the session rules, and raw rule changes.
  async sessionrules() { return { ok: await browser.declarativeNetRequest.getSessionRules() }; },
  async rawrules(m) { await browser.declarativeNetRequest.updateSessionRules({ removeRuleIds: m.remove || [], addRules: m.add || [] }); return { ok: 1 }; },
  // Cookies of the tab's site (safari cookies, safari state). Reply items: name, value, domain,
  // path, secure, httpOnly, sameSite, exp (seconds; absent for session cookies).
  async cookies(m) {
    const api = browser.cookies;
    if (!api || !api.getAll) return { no: 1 };
    const t = await tabAt(m); if (!t) return { stale: 1 };
    if (!/^https?:/.test(t.url || '')) return { err: 'cookies need an http(s) page' };
    // A private tab has its own cookie store; Safari may not put its id on the tab.
    let store = t.cookieStoreId ? { storeId: t.cookieStoreId } : {};
    if (!store.storeId && api.getAllCookieStores) {
      const s = (await api.getAllCookieStores()).find((x) => (x.tabIds || []).includes(t.id));
      if (s) store = { storeId: s.id };
    }
    // Without the store of a private tab we would read and write the normal one: let the page do it.
    if (t.incognito && !store.storeId) return { no: 1 };
    const all = async () => {
      const q = m.domain ? { domain: m.domain } : { url: t.url };
      return (await api.getAll(Object.assign(q, store))).filter((c) => !m.name || c.name === m.name);
    };
    const out = (c) => ({ name: c.name, value: c.value, domain: c.domain, path: c.path, secure: c.secure, httpOnly: c.httpOnly, sameSite: c.sameSite, ...(c.session || c.expirationDate == null ? {} : { exp: c.expirationDate }) });
    const urlOf = (c) => (c.secure ? 'https://' : 'http://') + String(c.domain || new URL(t.url).hostname).replace(/^\./, '') + (c.path || '/');
    const put = (c) => {
      const d = { url: c.domain ? urlOf(c) : t.url, name: c.name, value: String(c.value), path: c.path || '/', ...store };
      if (c.domain && c.domain.startsWith('.')) d.domain = c.domain;
      for (const k of ['secure', 'httpOnly', 'sameSite']) if (c[k] != null) d[k] = c[k];
      if (c.exp != null) d.expirationDate = c.exp;
      return api.set(d);
    };
    if (m.act === 'set') {
      const old = (await all())[0];
      const c = await put(Object.assign(old ? out(old) : {}, { name: m.name, value: m.value }));
      return { ok: c ? [out(c)] : [] };
    }
    if (m.act === 'load') {
      let n = 0;
      for (const c of m.list || []) { try { if (await put(c)) n++; } catch (e) { /* skip */ } }
      return { ok: n };
    }
    const list = await all();
    if (m.act === 'del' || m.act === 'clear') {
      for (const c of list) await api.remove({ url: urlOf(c), name: c.name, ...store });
    }
    return { ok: list.map(out) };
  },
  // Tabs created after counter `after`, with their current URL. `n` is the counter now.
  async born(m) {
    const out = [];
    for (const b of born) {
      if (b.k <= (m.after || 0)) continue;
      const t = await browser.tabs.get(b.x).catch(() => null);
      if (t) out.push({ x: b.x, w: b.w, o: b.o, u: t.url || b.u, i: t.index + 1 });
    }
    return { ok: out, n: bornN };
  },
  async agents(m, port) { if (m.x && m.x.length) agentTabs.set(port, new Set(m.x)); else agentTabs.delete(port); return { ok: 1 }; },
  // A tab moved into a new window of its own (safari resize, which must not resize the user's
  // windows). Safari may ignore createData.tabId: then a blank window, the move, and its blank tab closed.
  async movewin(m) {
    const t = await tabAt(m); if (!t) return { stale: 1 };
    let w = null;
    try { w = await browser.windows.create({ tabId: t.id, focused: false }); } catch (e) { w = null; }
    if (!w || !(w.tabs || []).some((x) => x.id === t.id)) {
      if (w) await browser.windows.remove(w.id).catch(() => {});
      w = await browser.windows.create({ focused: false });
      const blank = (w.tabs || []).map((x) => x.id);
      await browser.tabs.move(t.id, { windowId: w.id, index: 0 });
      for (const b of blank) if (b !== t.id) await browser.tabs.remove(b).catch(() => {});
    }
    const now = await browser.tabs.get(t.id);
    return { w: now.windowId, i: now.index + 1 };
  },
  async resize(m, port) {
    const tabs = await browser.tabs.query({ windowId: m.w });
    if (tabs.length !== 1 || tabs[0].id !== m.x || !agentTabs.get(port)?.has(m.x))
      throw new Error("Cannot resize a shared or unowned window.");
    await browser.windows.update(m.w, { width: m.width, height: m.height });
    return { ok: 1 };
  },
  async shot(m) { return { ok: await browser.tabs.captureVisibleTab(m.w, { format: 'jpeg', quality: 85 }) }; },
};

const socks = new Map();
function connect(port) {
  if (socks.has(port)) return;
  let ws;
  try { ws = new WebSocket(`ws://127.0.0.1:${port}`); } catch (e) { return; }
  const st = { ok: false, expect: null };
  socks.set(port, ws);
  let dropped = false;
  const drop = () => {
    if (dropped) return;
    dropped = true;
    authed.delete(ws);
    if (socks.get(port) === ws) socks.delete(port);
    agentTabs.delete(port);
    // A daemon that went away leaves rules pointing at its dead mock server, which would break
    // matching requests in every tab: drop them unless it is back within a few seconds.
    if (st.ok) setTimeout(() => {
      const w = socks.get(port);
      if ((!w || !authed.has(w)) && portRules.has(port)) {
        browser.declarativeNetRequest.updateSessionRules({ removeRuleIds: portRules.get(port) }).catch(() => {});
        portRules.delete(port);
      }
    }, 5000);
  };
  ws.onclose = drop;
  ws.onerror = drop;
  ws.onmessage = async (ev) => {
    let m;
    try { m = JSON.parse(ev.data); } catch (e) { return; }
    if (!st.ok) {
      if (m.hello) {
        if (!(await getToken())) { ws.close(); return; }
        const mine = nonce();
        st.expect = await hmac('srv:' + mine);
        // A Safari web app (Add to Dock) runs its own copy of this page, which sees only the
        // web app's window; `app` lets the server leave that copy alone.
        ws.send(JSON.stringify({ auth: await hmac('ext:' + m.n), n: mine, app: !!navigator.standalone }));
      } else if (m.auth && st.expect) {
        if (m.auth === st.expect) { st.ok = true; authed.add(ws); }
        else { token = null; ws.close(); }
      }
      return;
    }
    const reply = (o) => { try { ws.send(JSON.stringify(Object.assign({}, o, { id: m.id }))); } catch (e) { /* closed */ } };
    const f = ops[m.op];
    if (!f) { reply({ err: 'unknown op ' + m.op }); return; }
    try { reply(await f(m, port)); } catch (e) { reply({ err: String((e && e.message) || e) }); }
  };
}
function tick() { PORTS.forEach(connect); }
setInterval(tick, 2000);
tick();
