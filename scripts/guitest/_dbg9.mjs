import { createRequire } from 'node:module';
const require = createRequire(new URL('./', import.meta.url));
const { chromium } = require('playwright-core');
const API = 'http://127.0.0.1:8081/api';
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const token = (await (await fetch(API + '/auth/login', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ username: 'alice', password: '123456' }) })).json()).token;
const books = await (await fetch(API + '/books?size=100', { headers: { Authorization: 'Bearer ' + token } })).json();
const b = books.items.find((x) => x.chapter_count >= 20) || books.items[0];
await fetch(`${API}/books/${b.stable_id}/progress`, { method: 'POST', headers: { Authorization: 'Bearer ' + token, 'Content-Type': 'application/json' }, body: JSON.stringify({ chapter: 12, offset: 0, percent: 0.2, status: 'reading' }) });
const browser = await chromium.launch({ executablePath: 'C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe', headless: true });
const page = await (await browser.newContext({ viewport: { width: 1280, height: 800 } })).newPage();
await page.addInitScript((t) => { localStorage.setItem('token', t); localStorage.removeItem('reader_prefs'); Object.keys(localStorage).filter((k) => k.startsWith('reader_anchor_')).forEach((k) => localStorage.removeItem(k)); }, token);
await page.goto('http://127.0.0.1:3000', { waitUntil: 'domcontentloaded' });
await page.waitForSelector('flt-semantics-placeholder', { timeout: 30000 });
await sleep(6000);
await page.evaluate(() => { const ph = document.querySelector('flt-semantics-placeholder'); if (ph) ph.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true })); });
await sleep(1500);
const clickLabel = async (s, scroll) => {
  for (let k = 0; k < (scroll ? 8 : 1); k++) {
    const r = await page.evaluate((s) => {
      let best = null;
      document.querySelectorAll('flt-semantics').forEach((el) => {
        const a = (el.getAttribute('aria-label') || '').trim();
        const own = el.querySelector('flt-semantics') ? '' : (el.textContent || '').trim();
        if (!(a.includes(s) || own.includes(s))) return;
        const bb = el.getBoundingClientRect(); if (bb.width < 4 || bb.height < 4) return;
        if (bb.y >= window.innerHeight || bb.x >= window.innerWidth) return;
        if (!best || bb.width * bb.height < best.w * best.h) best = { x: bb.x, y: bb.y, w: bb.width, h: bb.height };
      });
      return best;
    }, s);
    if (r) { await page.mouse.click(r.x + r.w / 2, r.y + r.h / 2); return true; }
    if (scroll) { await page.mouse.move(640, 400); await page.mouse.wheel(0, 500); await sleep(500); }
  }
  return false;
};
await clickLabel('阅读'); await sleep(2000);
await clickLabel(b.title, true); await sleep(4000);
const info = await page.evaluate(() => {
  const cols = document.getElementById('chord-reader-columns');
  const ps = [...cols.querySelectorAll('p')].slice(0, 3);
  return {
    styleTags: [...document.querySelectorAll('style')].map((s) => (s.textContent || '').slice(0, 80)).filter((t) => t.includes('reader')),
    ps: ps.map((p) => {
      const cs = getComputedStyle(p);
      const r = document.createRange();
      r.setStart(p.firstChild, 0); r.setEnd(p.firstChild, Math.min(1, p.firstChild.length));
      const a = r.getBoundingClientRect();
      const pr = p.getBoundingClientRect();
      return { indent: cs.textIndent, style: cs.textIndent, firstCharX: Math.round(a.x - pr.x), textStart: (p.textContent || '').slice(0, 8) };
    }),
    innerStyle: cols.getAttribute('style'),
  };
});
console.log(JSON.stringify(info, null, 1));
await page.screenshot({ path: 'shots/dbg-indent.png' });
await browser.close();
