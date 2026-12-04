// 读书功能 Web 端到端验证：书库入口 → 列表 → 阅读页 → 翻章 → 字号 → 目录 → 进度。
//
// 前置：
//   1. talebook-go 监听 127.0.0.1:8082（--books 指向书库）
//   2. Chord 后端 8081 带 BOOKS_BASE=http://127.0.0.1:8082
//      BOOKS_JWT_SECRET=<与 talebook-go 的 TALEBOOK_JWT_SECRET 相同> BOOKS_OWNER=alice
//   3. serveweb 在 3000
//   4. BOOKS_OWNER 对应的测试账号存在（默认 alice/123456，可用 BOOKS_TEST_USER 覆盖）
// 运行： cd scripts/guitest && node books_e2e.mjs
import { createRequire } from 'node:module';
const require = createRequire(new URL('./', import.meta.url));
const { chromium } = require('playwright-core');

const APP = 'http://127.0.0.1:3000';
const API = 'http://127.0.0.1:8081/api';
const SHOTS = new URL('./shots/', import.meta.url).pathname.replace(/^\/([A-Za-z]:)/, '$1');
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

let failures = 0;
const check = (ok, msg) => {
  if (ok) console.log('PASS  ' + msg);
  else { failures++; console.log('FAIL  ' + msg); }
};

async function api(path, token) {
  const r = await fetch(API + path, { headers: token ? { Authorization: 'Bearer ' + token } : {} });
  const text = await r.text();
  if (!r.ok) throw new Error(`${path} -> ${r.status} ${text}`);
  return text ? JSON.parse(text) : null;
}
async function apiPost(path, token, body) {
  const r = await fetch(API + path, {
    method: 'POST',
    headers: { Authorization: 'Bearer ' + token, 'Content-Type': 'application/json' },
    body: JSON.stringify(body),
  });
  return r.text();
}
const login = async (u) => (await (await fetch(API + '/auth/login', {
  method: 'POST', headers: { 'Content-Type': 'application/json' },
  body: JSON.stringify({ username: u, password: '123456' }),
})).json()).token;

// 默认用演示账号 alice；本地把 BOOKS_OWNER 设成别的账号时可覆盖：
//   BOOKS_TEST_USER=pig node books_e2e.mjs
const testUser = process.env.BOOKS_TEST_USER || 'alice';
const token = await login(testUser);
const books = await api('/books?size=100', token);
const first = books.items[0];
const chapters = (await api(`/books/${first.stable_id}/chapters`, token)).chapters || [];
console.log(`书库 ${books.total} 本；第一本 ${chapters.length} 章`);
// 从第一章开始，保证「下一章」可用（之前的接口测试把进度写到了第 2 章）
await apiPost(`/books/${first.stable_id}/progress`, token,
  { chapter: 0, offset: 0, percent: 0.1, status: 'reading' });

const browser = await chromium.launch({
  executablePath: 'C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe',
  headless: true,
});
const ctx = await browser.newContext({ viewport: { width: 1280, height: 800 } });
const page = await ctx.newPage();
const external = [];
let step = 'main';
page.on('request', (r) => {
  if (!r.url().startsWith('http://127.0.0.1')) {
    external.push({ step, url: r.url() });
  }
});
const failed = [];
page.on('requestfailed', (r) => failed.push(r.url() + ' ' + (r.failure()?.errorText || '')));
page.on('pageerror', (e) => console.log('[pageerror]', String(e).slice(0, 200)));

async function labels() {
  return page.evaluate(() => {
    const out = [];
    document.querySelectorAll('flt-semantics').forEach((el) => {
      const a = (el.getAttribute('aria-label') || '').trim();
      let own = '';
      el.childNodes.forEach((n) => { if (n.nodeType === 3) own += n.textContent; });
      own = own.trim();
      if (a || own) out.push(a + '|' + own);
    });
    return out;
  });
}
const hasText = async (s) => (await labels()).some((x) => x.includes(s));
async function rectOf(s) {
  return page.evaluate((s) => {
    let best = null;
    document.querySelectorAll('flt-semantics').forEach((el) => {
      const a = (el.getAttribute('aria-label') || '').trim();
      let own = '';
      el.childNodes.forEach((n) => { if (n.nodeType === 3) own += n.textContent; });
      own = own.trim();
      if (!(a.includes(s) || own.includes(s))) return;
      const r = el.getBoundingClientRect();
      if (r.width < 4 || r.height < 4) return;
      if (!best || r.width * r.height < best.w * best.h) best = { x: r.x, y: r.y, w: r.width, h: r.height };
    });
    return best;
  }, s);
}
async function clickLabel(s) {
  const r = await rectOf(s);
  if (!r) return false;
  await page.mouse.click(r.x + r.w / 2, r.y + r.h / 2);
  return true;
}
const readerInfo = () => page.evaluate(() => {
  const d = document.getElementById('chord-reader-text');
  if (!d) return null;
  return {
    len: (d.textContent || '').length,
    fontSize: d.style.fontSize,
    fontFamily: d.style.fontFamily,
    scrollable: d.scrollHeight > d.clientHeight,
  };
});

await page.addInitScript((t) => localStorage.setItem('token', t), token);
await page.goto(APP, { waitUntil: 'domcontentloaded' });
await page.waitForSelector('flt-semantics-placeholder', { timeout: 30000 });
await sleep(6000);
await page.evaluate(() => {
  const ph = document.querySelector('flt-semantics-placeholder');
  if (ph) ph.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true }));
});
await sleep(2000);

// 1) 阅读入口
check(await hasText('阅读'), '左侧栏出现「阅读」入口');
step = 'books';
check(await clickLabel('阅读'), '点击「阅读」');
await sleep(2500);
check(await hasText(first.title), '打开书库页（列表已加载）');
await page.screenshot({ path: SHOTS + 'books-1-grid.png' });

// 2) 列表 → 点第一本
const card = await rectOf(first.title);
check(!!card, '书库列表显示书名');
if (card) {
  step = 'reader';
  await page.mouse.click(card.x + 20, card.y + 10);
  await sleep(3000);
}
let info = await readerInfo();
check(!!info, '阅读页出现 DOM 文本层');
if (info) {
  check(info.len > 0, `正文长度 ${info.len}`);
  check(info.len < 800 || info.scrollable, '正文可滚动');
  check(/PingFang|YaHei|Noto Sans|Hiragino/i.test(info.fontFamily), '使用系统字体渲染');
  check(info.fontSize === '18px', '默认字号 18px');
}
await page.screenshot({ path: SHOTS + 'books-2-reader.png' });

// 3) 下一章
const before = info?.len || 0;
step = 'next';
check(await clickLabel('下一章'), '点击「下一章」');
await sleep(2500);
info = await readerInfo();
check(!!info && info.len !== before, `章节切换后正文变化（${before} -> ${info?.len}）`);

// 4) 字号
step = 'font';
check(await clickLabel('字大一点'), '点击「字大一点」');
await sleep(800);
info = await readerInfo();
check(info?.fontSize === '20px', '字号变为 20px');
check(await clickLabel('字小一点'), '点击「字小一点」');
await sleep(800);

// 5) 目录（章节名用 BookMeta 回退字体）
step = 'toc';
check(await clickLabel('目录'), '点击「目录」');
await sleep(1000);
const tocTitle = String(chapters[1]?.title ?? '');
check(tocTitle.length === 0 || (await hasText(tocTitle)), '目录显示章节名');
await page.screenshot({ path: SHOTS + 'books-3-toc.png' });
check(await clickLabel(tocTitle || '第 2 章'), '点击目录中的第 2 章');
await sleep(2500);

// 6) 进度已写回
const prog = (await api(`/books/${first.stable_id}/progress`, token)).progress;
check(prog && prog.chapter === 1, `进度已同步（chapter=${prog?.chapter}）`);

// 7) 书库流程不依赖外网字体（主界面原有请求与阅读无关）
const afterBooks = external.filter((e) => e.step !== 'main');
check(afterBooks.length === 0, `书库流程无外部字体请求（${afterBooks.length} 个）`);
for (const e of afterBooks) console.log('   [external]', e.step, e.url.split('/').pop().slice(0, 60));
if (failed.length) console.log('失败请求:', failed.slice(0, 5));
await page.screenshot({ path: SHOTS + 'books-4-after.png' });

await browser.close();
console.log(failures === 0 ? '\nALL PASS' : `\n${failures} FAILURES`);
process.exit(failures === 0 ? 0 : 1);
