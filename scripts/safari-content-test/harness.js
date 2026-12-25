// Behaviour checks for Safari/Resources/content.js: the script runs in Chromium (Playwright) on test pages
// served from here, with the extension bridge stubbed, and every message it would send to native is recorded.
// See README.md beside this file.
//   node scripts/safari-content-test/harness.js [path to content.js] [only=t1,t7,...]
// VERBOSE=1 prints what each check saw; DUMP=<file> writes every recorded message.
// Each scenario is a page of its own; the stub's replies stand in for native ({hold} for an image or a frame).
const { chromium } = require('playwright');
const http = require('http');
const fs = require('fs');
const zlib = require('zlib');

const path = require('path');
const args = process.argv.slice(2);
const contentPath = args.find((a) => !a.startsWith('only=')) || path.join(__dirname, '../../Safari/Resources/content.js');
const only = (args.find((a) => a.startsWith('only=')) || '').slice(5).split(',').filter(Boolean);

// A plain 300x300 PNG.
const png = (() => {
  const w = 300, h = 300;
  const raw = Buffer.alloc((w * 3 + 1) * h, 120);
  for (let y = 0; y < h; y++) raw[y * (w * 3 + 1)] = 0;
  const crcTable = Array.from({ length: 256 }, (_, n) => { let c = n; for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1; return c >>> 0; });
  const crc = (buf) => { let c = 0xffffffff; for (const b of buf) c = crcTable[(c ^ b) & 0xff] ^ (c >>> 8); return (c ^ 0xffffffff) >>> 0; };
  const chunk = (type, data) => { const len = Buffer.alloc(4); len.writeUInt32BE(data.length); const td = Buffer.concat([Buffer.from(type), data]); const c = Buffer.alloc(4); c.writeUInt32BE(crc(td)); return Buffer.concat([len, td, c]); };
  const ihdr = Buffer.alloc(13); ihdr.writeUInt32BE(w, 0); ihdr.writeUInt32BE(h, 4); ihdr[8] = 8; ihdr[9] = 2;
  return Buffer.concat([Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]), chunk('IHDR', ihdr), chunk('IDAT', zlib.deflateSync(raw)), chunk('IEND', Buffer.alloc(0))]);
})();

const stub = `(() => {
  const cfg = window.__cfg || {};
  const log = (kind, data) => navigator.sendBeacon('/log', JSON.stringify({ kind, t: Math.round(performance.now()), path: location.pathname, vis: document.visibilityState, data }));
  window.__log = log;
  const heldVideos = new Set();
  globalThis.browser = {
    extension: { inIncognitoContext: false },
    runtime: {
      sendMessage: (message) => {
        const m = message.type === 'frame' ? { ...message, data: 'jpeg' } : message;
        if (message.type !== 'ping' || cfg.logPings) log('msg', m);
        let reply = {};
        if (message.type === 'ping' && message.check) reply = { check: cfg.check };
        if (message.type === 'images' && cfg.holdImages) reply = { hold: { urls: message.urls, videos: [] } };
        if (message.type === 'frame' && cfg.holdFrames && !heldVideos.has(message.video)) {
          heldVideos.add(message.video);
          reply = { hold: { urls: [], videos: [message.video] } };
        }
        return new Promise((resolve) => setTimeout(() => { if (reply.hold) log('hold-reply', reply.hold); resolve(reply); }, cfg.replyMs || 50));
      },
      onMessage: { addListener: () => {} },
    },
  };
  window.__setVisible = (v) => {
    Object.defineProperty(document, 'visibilityState', { configurable: true, get: () => (v ? 'visible' : 'hidden') });
    document.dispatchEvent(new Event('visibilitychange'));
    log('test', v ? 'shown' : 'hidden');
  };
  window.__mark = (what) => log('test', what);
  addEventListener('pagehide', (e) => log('event', 'pagehide persisted=' + e.persisted + ' trusted=' + e.isTrusted));
  addEventListener('pageshow', (e) => log('event', 'pageshow persisted=' + e.persisted + ' trusted=' + e.isTrusted));
  document.addEventListener('visibilitychange', () => log('event', 'visibilitychange ' + document.visibilityState));
})();`;

const filler = (word, n) => Array.from({ length: n }, (_, i) => `${word}${i}`).join(' ');
const spacer = (px) => `<div style="height:${px}px"></div>`;
const img = (name) => `<img id="${name}" src="/img/${name}.png" width="300" height="300">`;
const video = `<canvas id="cv" width="320" height="240" style="display:none"></canvas><video id="vid" width="320" height="240" muted playsinline></video>
<script>(() => { const c = document.getElementById('cv'); const x = c.getContext('2d'); let n = 0;
  const draw = () => { x.fillStyle = 'rgb(' + (n++ % 255) + ',90,160)'; x.fillRect(0, 0, 320, 240); requestAnimationFrame(draw); }; draw();
  const v = document.getElementById('vid'); v.srcObject = c.captureStream(15); v.play(); })();</script>`;

const pages = {
  t1: { body: `<p id="p1">alpha-visible-text</p>` },
  t2: { body: `<p>top-text</p>${spacer(3000)}<p id="far">${filler('betafar', 5)}</p>${spacer(3000)}` },
  t4: { body: `<p>top-text</p><div id="slot"></div>` },
  t5: { body: `<p id="p1">epsilon-hidden-text</p>` },
  t6: { body: `<p id="p1">zeta-left-text</p>` },
  t7: { cfg: { holdImages: true }, body: img('a7') },
  t8: { cfg: { holdImages: true }, body: `<p>top</p>${spacer(3000)}${img('a8')}${spacer(3000)}` },
  t9: { cfg: { holdImages: true }, body: img('a9') },
  t10: { cfg: { holdImages: true, replyMs: 2000 }, body: img('a10') },
  t11: { cfg: { holdImages: true }, body: img('a11') },
  t12: { cfg: { holdFrames: true }, body: video },
  t13: { cfg: { holdFrames: true }, body: video },
  t14: { cfg: { holdFrames: true }, body: video },
  t15: { body: `<p>top-text</p><div id="slot"></div>` },
  t16: { cfg: { holdImages: true }, body: `<p>top</p>${spacer(3000)}${img('a16')}${spacer(3000)}` },
  t17: { cfg: { holdImages: true, replyMs: 1500 }, body: img('a17') },
  t20: { body: Array.from({ length: 60 }, (_, i) => `<article style="padding:6px"><h3>post${i} title</h3><p>${filler('word' + i + 'x', 12)}</p><span>meta${i}</span></article>`).join('') },
  t18: { cfg: { holdImages: true }, body: `<p>iota-cached-text</p>${img('a18')}` },
  t19: { cfg: { holdImages: true }, body: `<p>kappa-real-cache-text</p>${img('a19')}` },
  t21: { query: '?q=porn+videos&hl=en', body: `<p>lambda-results-text</p>` },
  t22: { query: '?id=5&q=', body: `<p>mu-plain-text</p>` },
  t23: { query: '?q=https%3A%2F%2Fexample.org%2Fporn-recovery-group&sa=U', body: `<p>nu-redirect-text</p>` },
  t24: { cfg: { logPings: true, check: 'on' }, body: `<p>xi-any-page</p>` },
  t25: { cfg: { logPings: true, check: 'private-off' }, path: '/safari-check', query: '?v=2', body: `<p>omicron-setup-page</p>` },
};
const pathOf = (id) => pages[id].path || `/page/${id}`;

const logs = {};
const server = http.createServer((req, res) => {
  const url = new URL(req.url, 'http://x');
  if (url.pathname === '/log') {
    let body = '';
    req.on('data', (d) => (body += d));
    req.on('end', () => {
      try { const e = JSON.parse(body); const id = Object.keys(pages).find((p) => pathOf(p) === e.path); (logs[id] = logs[id] || []).push(e); } catch (e) {}
      res.end('ok');
    });
    return;
  }
  if (url.pathname === '/content.js') { res.setHeader('content-type', 'text/javascript'); res.end(fs.readFileSync(contentPath)); return; }
  if (url.pathname === '/stub.js') { res.setHeader('content-type', 'text/javascript'); res.end(stub); return; }
  if (url.pathname.startsWith('/img/')) { res.setHeader('content-type', 'image/png'); res.setHeader('cache-control', 'max-age=600'); res.end(png); return; }
  const id = Object.keys(pages).find((p) => pathOf(p) === url.pathname);
  if (id) {
    const p = pages[id];
    res.setHeader('content-type', 'text/html');
    res.end(`<!doctype html><html><head><title>TITLE-${id}</title><meta name="description" content="DESC-${id}"></head>
<body style="margin:0">${p.body}<script>window.__cfg = ${JSON.stringify(p.cfg || {})}</script><script src="/stub.js"></script><script src="/content.js"></script></body></html>`);
    return;
  }
  res.setHeader('content-type', 'text/html');
  res.end('<!doctype html><title>other</title><p>other</p>');
});

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const results = [];
const check = (id, name, ok, detail = '') => { results.push({ id, name, ok, detail }); };
const msgs = (id, type) => (logs[id] || []).filter((e) => e.kind === 'msg' && (!type || e.data.type === type));
const textOf = (id) => msgs(id, 'page').map((e) => e.data.text).join(' | ');
const until = async (f, ms = 8000) => { const end = Date.now() + ms; while (Date.now() < end) { const v = f(); if (v) return v; await sleep(25); } return null; };

const scenarios = {
  // Text on screen at load: nothing before 3 s, then title, description and text.
  async t1(page, id) {
    await sleep(2700);
    check(id, 'no page message in the first 2.7 s', msgs(id, 'page').length === 0, textOf(id));
    await sleep(1300);
    const first = msgs(id, 'page')[0];
    check(id, 'title, description and text sent by 4 s', /TITLE-t1 DESC-t1/.test(textOf(id)) && /alpha-visible-text/.test(textOf(id)), textOf(id));
    check(id, 'in at most 2 messages (the title, then the text, as before 1.7.6)', msgs(id, 'page').length <= 2, `${msgs(id, 'page').length} messages: ${msgs(id, 'page').map((e) => e.t).join(', ')} ms`);
    check(id, 'it went at 3 s on screen (2.9-3.6 s)', !!first && first.t >= 2900 && first.t <= 3600, first ? `t=${first.t}` : '');
  },
  // Text scrolled to for 1 s, then away: not sent. Back for 3.5 s: sent.
  async t2(page, id) {
    await sleep(4000);
    await page.evaluate(() => document.getElementById('far').scrollIntoView());
    await sleep(1000);
    await page.evaluate(() => scrollTo(0, 0));
    await sleep(4500);
    await page.evaluate(() => __setVisible(false));
    await sleep(300);
    check(id, 'text on screen 1 s then scrolled off is not sent', !/betafar/.test(textOf(id)), textOf(id));
    await page.evaluate(() => __setVisible(true));
    await page.evaluate(() => document.getElementById('far').scrollIntoView());
    await sleep(3600);
    await page.evaluate(() => __setVisible(false));
    await sleep(300);
    check(id, 'back on screen 3.5 s: sent', /betafar0/.test(textOf(id)), textOf(id));
  },
  // Added text removed 1.5 s after it was read is not sent; added text that stays is.
  async t4(page, id) {
    await sleep(4000);
    await page.evaluate(() => {
      const a = document.createElement('p'); a.id = 'gone'; a.textContent = 'gamma-removed-text'; document.getElementById('slot').appendChild(a);
      const b = document.createElement('p'); b.id = 'stays'; b.textContent = 'delta-added-text'; document.getElementById('slot').appendChild(b);
    });
    await sleep(2500); // read about 1 s after it was added, so about 1.5 s on screen as read text
    await page.evaluate(() => document.getElementById('gone').remove());
    await sleep(4000);
    await page.evaluate(() => __setVisible(false));
    await sleep(300);
    check(id, 'added text removed before its 3 s is not sent', !/gamma-removed-text/.test(textOf(id)), textOf(id));
    check(id, 'added text that stayed is sent', /delta-added-text/.test(textOf(id)), textOf(id));
  },
  // Tab hidden at 1.5 s: nothing sent. Back: sent 3 s after it's back.
  async t5(page, id) {
    await sleep(1500);
    await page.evaluate(() => __setVisible(false));
    await sleep(4000);
    check(id, 'tab hidden at 1.5 s: no page message while hidden', msgs(id, 'page').length === 0, textOf(id));
    const back = await page.evaluate(() => { __setVisible(true); return Math.round(performance.now()); });
    await sleep(2600);
    check(id, 'none in the first 2.6 s back', msgs(id, 'page').length === 0, textOf(id));
    await sleep(1200);
    const first = msgs(id, 'page')[0];
    check(id, 'sent about 3 s after the tab is back', !!first && /epsilon-hidden-text/.test(first.data.text) && first.t - back >= 2900 && first.t - back <= 3700, first ? `after ${first.t - back} ms` : 'none');
  },
  // Page left at 1.5 s: nothing of it is sent, its address included.
  async t6(page, id, base) {
    await sleep(1500);
    await page.goto(`${base}/other`);
    await sleep(800);
    check(id, 'page left at 1.5 s: no page message at all', msgs(id, 'page').length === 0, textOf(id));
  },
  // A held image that stays: confirmed 5 s after the hold (HOLD_MS).
  async t7(page, id) {
    const sent = await until(() => msgs(id, 'images')[0]);
    const hold = await until(() => (logs[id] || []).find((e) => e.kind === 'hold-reply'));
    await sleep(5500);
    const confirm = msgs(id, 'confirm')[0];
    check(id, 'image sent and held', !!sent && !!hold, sent ? `sent t=${sent.t}` : 'not sent');
    check(id, 'still on screen: confirm keeps it, 5 s after the hold', !!confirm && confirm.data.urls.length === 1 && confirm.data.gone.length === 0 && confirm.t - hold.t >= 4900 && confirm.t - hold.t <= 5500, confirm ? `${JSON.stringify(confirm.data)} after ${confirm.t - hold.t} ms` : 'none');
  },
  // A held image on screen under a second: gone, and sent again when it comes back.
  async t8(page, id) {
    await sleep(2300); // just after a tick
    await page.evaluate(() => document.getElementById('a8').scrollIntoView());
    await sleep(800);
    await page.evaluate(() => scrollTo(0, 0));
    const hold = await until(() => (logs[id] || []).find((e) => e.kind === 'hold-reply'));
    await sleep(5500);
    const confirm = msgs(id, 'confirm')[0];
    check(id, 'on screen 0.8 s: the second look says gone', !!hold && !!confirm && confirm.data.gone.length === 1 && confirm.data.urls.length === 0, confirm ? JSON.stringify(confirm.data) : 'none');
    await page.evaluate(() => document.getElementById('a8').scrollIntoView());
    await sleep(2600);
    check(id, 'back on screen: sent again', msgs(id, 'images').length === 2, `${msgs(id, 'images').length} images messages`);
  },
  // A held image, tab hidden before the image had 5 s: gone at once; sent again when the tab is back.
  async t9(page, id) {
    const hold = await until(() => (logs[id] || []).find((e) => e.kind === 'hold-reply'));
    await sleep(150);
    const at = await page.evaluate(() => { __setVisible(false); return Math.round(performance.now()); });
    await sleep(300);
    const confirm = msgs(id, 'confirm')[0];
    check(id, `tab hidden at ${at} ms (image on screen under 5 s): gone at once`, !!hold && !!confirm && at < 4900 && confirm.data.gone.length === 1 && confirm.data.urls.length === 0 && confirm.t - at < 200, confirm ? `${JSON.stringify(confirm.data)} t=${confirm.t}` : 'none');
    await sleep(1500);
    await page.evaluate(() => __setVisible(true));
    await sleep(2600);
    check(id, 'tab back: the image is sent again', msgs(id, 'images').length === 2, `${msgs(id, 'images').length} images messages`);
    await sleep(5500);
    const second = msgs(id, 'confirm')[1];
    check(id, 'and kept after its 5 s', !!second && second.data.urls.length === 1, second ? JSON.stringify(second.data) : 'none');
  },
  // A held image that had 5 s on screen before the tab was hidden: kept.
  async t10(page, id) {
    const hold = await until(() => (logs[id] || []).find((e) => e.kind === 'hold-reply'));
    await sleep(2300);
    const at = await page.evaluate(() => { __setVisible(false); return Math.round(performance.now()); });
    await sleep(300);
    const confirm = msgs(id, 'confirm')[0];
    check(id, `tab hidden at ${at} ms (image on screen over 5 s): kept`, !!hold && !!confirm && at > 5300 && confirm.data.urls.length === 1 && confirm.data.gone.length === 0, confirm ? JSON.stringify(confirm.data) : 'none');
  },
  // A held image, page left before the image had 5 s: gone (PR 32's description).
  async t11(page, id, base) {
    const hold = await until(() => (logs[id] || []).find((e) => e.kind === 'hold-reply'));
    await sleep(150);
    const at = await page.evaluate(() => Math.round(performance.now()));
    await page.goto(`${base}/other`);
    await sleep(800);
    const confirm = msgs(id, 'confirm')[0];
    check(id, `page left at ${at} ms (image on screen under 5 s): the hold is answered as gone`, !!hold && at < 4900 && !!confirm && confirm.data.gone.length === 1 && confirm.data.urls.length === 0, confirm ? `${JSON.stringify(confirm.data)} vis=${confirm.vis}` : 'no confirm message');
  },
  // A held video, page left within 5 s: no next frame, gone.
  async t12(page, id, base) {
    const hold = await until(() => (logs[id] || []).find((e) => e.kind === 'hold-reply'));
    await sleep(300);
    await page.goto(`${base}/other`);
    await sleep(800);
    const frames = msgs(id, 'frame');
    const confirm = msgs(id, 'confirm')[0];
    check(id, 'video held, page left 0.3 s later: no second frame, the video is answered as gone', !!hold && frames.length === 1 && !!confirm && confirm.data.videos.length === 1, `${frames.length} frame messages, confirm ${confirm ? JSON.stringify(confirm.data) : 'none'}`);
  },
  // A held video, tab hidden within 5 s: gone.
  async t13(page, id) {
    const hold = await until(() => (logs[id] || []).find((e) => e.kind === 'hold-reply'));
    await sleep(300);
    await page.evaluate(() => __setVisible(false));
    await sleep(400);
    const frames = msgs(id, 'frame');
    const confirm = msgs(id, 'confirm')[0];
    check(id, 'video held, tab hidden 0.3 s later: no second frame, gone', !!hold && frames.length === 1 && !!confirm && confirm.data.videos.length === 1, `${frames.length} frame messages, confirm ${confirm ? JSON.stringify(confirm.data) : 'none'}`);
  },
  // A held video that keeps playing on screen: its next frame 5 s after the hold.
  async t14(page, id) {
    const hold = await until(() => (logs[id] || []).find((e) => e.kind === 'hold-reply'));
    await sleep(5600);
    const frames = msgs(id, 'frame');
    check(id, 'video held and still playing: its next frame 5 s after the hold', !!hold && frames.length === 2 && frames[1].t - hold.t >= 4900 && frames[1].t - hold.t <= 5500 && msgs(id, 'confirm').length === 0, `${frames.length} frames${frames[1] ? `, second after ${frames[1].t - hold.t} ms` : ''}`);
  },
  // Added text with its 3 s on screen goes when the page is left; added text with less doesn't.
  async t15(page, id, base) {
    await sleep(4000);
    await page.evaluate(() => { const a = document.createElement('p'); a.textContent = 'eta-old-text'; document.getElementById('slot').appendChild(a); });
    await sleep(4300);
    await page.evaluate(() => { const b = document.createElement('p'); b.textContent = 'theta-new-text'; document.getElementById('slot').appendChild(b); });
    await sleep(2000);
    await page.goto(`${base}/other`);
    await sleep(800);
    check(id, 'leaving: text that had 3 s goes', /eta-old-text/.test(textOf(id)), textOf(id));
    check(id, 'leaving: text read 1 s ago does not', !/theta-new-text/.test(textOf(id)), textOf(id));
  },
  // Native answers 1.5 s after the tab was hidden: answered at once, as gone; the image goes again when the tab is back.
  async t17(page, id) {
    await until(() => msgs(id, 'images')[0]);
    await sleep(200);
    const at = await page.evaluate(() => { __setVisible(false); return Math.round(performance.now()); });
    const hold = await until(() => (logs[id] || []).find((e) => e.kind === 'hold-reply'));
    await sleep(300);
    const confirm = msgs(id, 'confirm')[0];
    check(id, `tab hidden at ${at} ms, native's hold arrives after: answered at once as gone`, !!hold && hold.t > at && !!confirm && confirm.data.gone.length === 1 && confirm.data.urls.length === 0 && confirm.t - hold.t < 200, confirm ? `${JSON.stringify(confirm.data)} ${confirm.t - hold.t} ms after the hold` : 'no confirm yet');
    await page.evaluate(() => __setVisible(true));
    await sleep(2600);
    check(id, 'tab back: the image is sent again', msgs(id, 'images').length === 2, `${msgs(id, 'images').length} images messages`);
  },
  // A page that goes into the page cache and comes back with no visibilitychange (as Safari may): its unsent text
  // and its image, answered as gone when it left, start again.
  async t18(page, id) {
    const hold = await until(() => (logs[id] || []).find((e) => e.kind === 'hold-reply'));
    await sleep(150);
    const left = await page.evaluate(() => { dispatchEvent(new PageTransitionEvent('pagehide', { persisted: true })); return Math.round(performance.now()); });
    await sleep(300);
    const confirm = msgs(id, 'confirm')[0];
    check(id, `left for the page cache at ${left} ms: the image is answered as gone, no text sent`, !!hold && left < 2900 && !!confirm && confirm.data.gone.length === 1 && msgs(id, 'page').length === 0, `${confirm ? JSON.stringify(confirm.data) : 'no confirm'}; text: ${textOf(id)}`);
    const back = await page.evaluate(() => { dispatchEvent(new PageTransitionEvent('pageshow', { persisted: true })); return Math.round(performance.now()); });
    await sleep(2500);
    check(id, 'back from the page cache: the image is sent again', msgs(id, 'images').length === 2, `${msgs(id, 'images').length} images messages`);
    await sleep(1200);
    const first = msgs(id, 'page')[0];
    check(id, 'and its text goes 3 s after it is back', !!first && /iota-cached-text/.test(textOf(id)) && first.t - back >= 2900 && first.t - back <= 3700, first ? `after ${first.t - back} ms: ${textOf(id)}` : 'no page message');
  },
  // The same with Chromium's own page cache, when this build restores from it.
  async t19(page, id, base) {
    const hold = await until(() => (logs[id] || []).find((e) => e.kind === 'hold-reply'));
    await sleep(150);
    await page.goto(`${base}/other`);
    await sleep(500);
    const confirm = msgs(id, 'confirm')[0];
    check(id, 'left by a real navigation: the image is answered as gone', !!hold && !!confirm && confirm.data.gone.length === 1 && confirm.data.urls.length === 0, confirm ? JSON.stringify(confirm.data) : 'no confirm');
    await page.goBack();
    await sleep(7500);
    const events = (logs[id] || []).filter((e) => e.kind === 'event').map((e) => e.data);
    const restored = events.some((e) => e.startsWith('pageshow persisted=true'));
    check(id, `back (${restored ? 'restored from the page cache' : 'reloaded: this browser did not use its page cache'}): the image is sent and held again, and kept after 5 s`, msgs(id, 'images').length === 2 && msgs(id, 'confirm').length === 2 && msgs(id, 'confirm')[1].data.urls.length === 1, `${msgs(id, 'images').length} images, confirms ${JSON.stringify(msgs(id, 'confirm').map((c) => [c.data.urls.length, c.data.gone.length]))}, events ${events.join(' / ')}`);
    check(id, 'and its text is sent', /kappa-real-cache-text/.test(textOf(id)), textOf(id));
  },
  // A feed-like page: how many messages carry the first screen's text.
  async t20(page, id) {
    await sleep(4600);
    const sent = msgs(id, 'page');
    check(id, 'a feed-like first screen goes in at most 2 messages', sent.length >= 1 && sent.length <= 2 && /post0 title/.test(textOf(id)), `${sent.length} messages at ${sent.map((e) => e.t).join(', ')} ms, ${sent.map((e) => e.data.text.length).join('+')} characters`);
  },
  // 1.7.7: a search in the address goes at once, without the 3 s look, and still arrives when the page is left
  // after 1 s; the page's text, which had only 1 s, doesn't.
  async t21(page, id, base) {
    await sleep(1000);
    await page.goto(`${base}/other`);
    await sleep(800);
    const search = msgs(id, 'page').filter((e) => e.data.part === 'search');
    check(id, 'the search goes at once, with no text', search.length === 1 && search[0].data.search === 'porn videos' && search[0].data.text === '' && search[0].t < 800, JSON.stringify(search.map((e) => [e.t, e.data.search, e.data.text])));
    check(id, 'left after 1 s: the search arrived and the text did not', !/lambda-results-text/.test(textOf(id)), textOf(id));
  },
  // 1.7.7: an address with no search (an empty q, other keys) sends none; a single-page site's new address with
  // one sends it.
  async t22(page, id) {
    await sleep(1500);
    check(id, 'no search message for an address without one', msgs(id, 'page').filter((e) => e.data.part === 'search').length === 0, JSON.stringify(msgs(id, 'page').map((e) => e.data.part)));
    await page.evaluate(() => history.pushState({}, '', location.pathname + '?search=Nudes+Now'));
    await sleep(2600);
    const search = msgs(id, 'page').filter((e) => e.data.part === 'search');
    check(id, 'a new address with a search sends it', search.length === 1 && search[0].data.search === 'Nudes Now', JSON.stringify(search.map((e) => e.data.search)));
  },
  // 1.7.7: a redirect's destination in `q` (google.com/url?q=https://…) is a link, not a search.
  async t23(page, id) {
    await sleep(1200);
    check(id, 'a link in q= is not sent as a search', msgs(id, 'page').filter((e) => e.data.part === 'search').length === 0, JSON.stringify(msgs(id, 'page').map((e) => [e.data.part, e.data.search])));
  },
  // Every page pings, and only the app's setup page (`/safari-check`) says which it is and shows native's answer.
  async t24(page, id) {
    await sleep(500);
    const ping = msgs(id, 'ping')[0];
    check(id, "an ordinary page's ping doesn't name the page", !!ping && !('check' in ping.data), JSON.stringify(ping && ping.data));
    check(id, 'and nothing on it shows that Sunshine is there', (await page.evaluate(() => document.documentElement.outerHTML.match(/<html[^>]*>/)[0])) === '<html>');
  },
  async t25(page, id, base) {
    await sleep(500);
    const ping = msgs(id, 'ping')[0];
    check(id, "the setup page's ping gives its origin", !!ping && ping.data.check === base, JSON.stringify(ping && ping.data));
    check(id, "and native's answer is on the page", (await page.evaluate(() => document.documentElement.dataset.sunshine)) === 'private-off');
  },
  // A held image on screen 0.8 s, then the page is left: gone.
  async t16(page, id, base) {
    await sleep(2300);
    await page.evaluate(() => document.getElementById('a16').scrollIntoView());
    await sleep(800);
    await page.evaluate(() => scrollTo(0, 0));
    const hold = await until(() => (logs[id] || []).find((e) => e.kind === 'hold-reply'));
    await sleep(200);
    await page.goto(`${base}/other`);
    await sleep(800);
    const confirm = msgs(id, 'confirm')[0];
    check(id, 'scrolled off after 0.8 s, then the page is left: gone', !!hold && !!confirm && confirm.data.gone.length === 1 && confirm.data.urls.length === 0, confirm ? JSON.stringify(confirm.data) : 'no confirm message');
  },
};

(async () => {
  await new Promise((r) => server.listen(0, r));
  const base = `http://127.0.0.1:${server.address().port}`;
  const browser = await chromium.launch({ args: ['--autoplay-policy=no-user-gesture-required'], ignoreDefaultArgs: ['--disable-back-forward-cache'] });
  const ids = Object.keys(scenarios).filter((id) => !only.length || only.includes(id));
  // Three pages at a time, each in a context of its own.
  const queue = [...ids];
  const worker = async () => {
    for (let id = queue.shift(); id; id = queue.shift()) {
      const context = await browser.newContext({ viewport: { width: 800, height: 600 } });
      const page = await context.newPage();
      const errors = [];
      page.on('pageerror', (e) => errors.push(String(e)));
      try {
        await page.goto(`${base}${pathOf(id)}${pages[id].query || ''}`);
        await scenarios[id](page, id, base);
      } catch (e) {
        check(id, 'scenario ran', false, String(e));
      }
      if (errors.length) check(id, 'no page errors', false, errors.join('; '));
      await context.close();
    }
  };
  await Promise.all([worker(), worker(), worker()]);
  await browser.close();
  server.close();
  results.sort((a, b) => ids.indexOf(a.id) - ids.indexOf(b.id));
  let failed = 0;
  for (const r of results) {
    if (!r.ok) failed++;
    console.log(`${r.ok ? 'PASS' : 'FAIL'} ${r.id}: ${r.name}${r.ok && !process.env.VERBOSE ? '' : `  [${r.detail}]`}`);
  }
  console.log(`${results.length - failed} of ${results.length} checks pass`);
  if (process.env.DUMP) fs.writeFileSync(process.env.DUMP, JSON.stringify(logs, null, 1));
  process.exit(failed ? 1 : 0);
})();
