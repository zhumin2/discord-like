// 读书功能 Web 端到端验证（阅读页版式模仿 moke / Readest）：
// 书库入口 → 阅读页排版（字号/行高/缩进/段距/对齐/字体分片）→ 点按翻页 → 键盘翻页
// → 工具栏 → 排版面板（字号/底色，持久化）→ 翻章 → 目录 → 进度 → 重开书回到原页
// → 全程无外部请求。
//
// 前置：
//   1. talebook-go 监听 127.0.0.1:8082（--books 指向书库）
//   2. Chord 后端 8081 带 BOOKS_BASE=http://127.0.0.1:8082
//      BOOKS_JWT_SECRET=<与 talebook-go 的 TALEBOOK_JWT_SECRET 相同> BOOKS_OWNER=alice
//   3. serveweb 在 3000（Web 产物的 CHORD_DEFAULT_BASE 指向本机 8081）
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
const chapterText = async (sid, i) =>
  (await api(`/books/${sid}/content?chapter=${i}`, token)).text || '';

// 挑一本至少两章、且某一章正文够长（≥ 2500 字，能翻好几页）的书来测。
// 很多书第 1 章是扉页只有几行，不能拿它测翻页。起始章后面还得有一章（测「下一章」）。
let first = null;
let chapters = [];
let startIndex = 0;
let nextIndex = 0;
let tocIndex = 0;
let tocIsLong = false;
for (const b of books.items) {
  if (!b.readable || b.chapter_count < 2) continue;
  const ch = (await api(`/books/${b.stable_id}/chapters`, token)).chapters || [];
  const long = [];
  for (let i = 0; i < ch.length; i++) {
    if ((await chapterText(b.stable_id, i)).length >= 2500) long.push(i);
  }
  const start = long.find((i) => i + 1 < ch.length);
  if (start === undefined) continue;
  first = b;
  chapters = ch;
  startIndex = start;
  nextIndex = start + 1;
  // 目录跳转的目标：优先另一章够长的（后面要在那一章里翻到第 2 页再重开书）
  const others = ch.map((_, i) => i).filter((i) => i !== start && i !== start + 1);
  tocIndex = others.find((i) => long.includes(i)) ?? others[0] ?? start;
  tocIsLong = long.includes(tocIndex);
  break;
}
if (!first) throw new Error('书库里没有「正文 ≥ 2500 字、且后面还有一章」的书，无法验证翻页');
console.log(`书库 ${books.total} 本；用其中一本（${chapters.length} 章）的第 ${startIndex + 1} 章测翻页`);
// 从这一章、章首开始
await apiPost(`/books/${first.stable_id}/progress`, token,
  { chapter: startIndex, offset: 0, percent: 0.1, status: 'reading' });
const textStart = await chapterText(first.stable_id, startIndex);
const textNext = await chapterText(first.stable_id, nextIndex);
const textToc = await chapterText(first.stable_id, tocIndex);

const browser = await chromium.launch({
  executablePath: 'C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe',
  headless: true,
});
const ctx = await browser.newContext({ viewport: { width: 1280, height: 800 } });
const page = await ctx.newPage();
const external = [];
const fontRequests = [];
let step = 'main';
page.on('request', (r) => {
  if (!r.url().startsWith('http://127.0.0.1')) {
    external.push({ step, url: r.url() });
    page.screenshot({ path: SHOTS + `probe-${step}-${external.length}.png` }).catch(() => {});
  } else if (/\/fonts\/reader\//.test(r.url())) {
    fontRequests.push(r.url().split('/').pop());
  }
});
const failed = [];
page.on('requestfailed', (r) => failed.push(r.url() + ' ' + (r.failure()?.errorText || '')));
page.on('pageerror', (e) => console.log('[pageerror]', String(e).slice(0, 200)));
if (process.env.READER_TRACE) page.on('console', (m) => console.log('   [console] ' + m.text()));

// Flutter Web 把纯文本节点渲染成 flt-semantics 里的 <span>，不是 aria-label；
// 有子的容器只取 aria-label，叶子节点取 textContent。
async function labels() {
  return page.evaluate(() => {
    const out = [];
    document.querySelectorAll('flt-semantics').forEach((el) => {
      const a = (el.getAttribute('aria-label') || '').trim();
      const own = el.querySelector('flt-semantics') ? '' : (el.textContent || '').trim();
      if (a || own) out.push(a + '|' + own);
    });
    return out;
  });
}
const hasText = async (s) => (await labels()).some((x) => x.includes(s));
// 页脚页码：优先认语义标签「第 x 页，共 y 页」，否则在文本里找 "x / y"
const pageLabel = async () => {
  const all = await labels();
  for (const x of all) {
    const m = /第 (\d+) 页，共 (\d+) 页/.exec(x);
    if (m) return { page: +m[1], pages: +m[2], raw: m[0], more: false };
  }
  for (const x of all) {
    const m = /(?:^|[|])(\d+) \/ (\d+)(\+)$/.exec(x);
    if (m) return { page: +m[1], pages: +m[2], raw: m[0].slice(1), more: true };
    const n = /(?:^|[|])(\d+) \/ (\d+)(?![+])/.exec(x);
    if (n) return { page: +n[1], pages: +n[2], raw: n[0].slice(1), more: false };
  }
  return null;
};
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
      // 屏幕外的不算（隐藏的工具栏在负坐标；书库网格里未滚到的卡片在下方）
      if (r.y + r.height <= 0 || r.x + r.width <= 0) return;
      if (r.y >= window.innerHeight || r.x >= window.innerWidth) return;
      if (!best || r.width * r.height < best.w * best.h) best = { x: r.x, y: r.y, w: r.width, h: r.height };
    });
    return best;
  }, s);
}
// 工具栏可能已经展开（比如刚关掉排版面板），只在「排版」不在时才点中间切换，
// 否则会把工具栏切掉
async function ensureChrome() {
  if (await hasText('排版')) return true;
  await page.mouse.click(640, 400);
  await sleep(700);
  return await hasText('排版');
}
// 书库是网格，目标书可能在屏幕外：先滚到它出现再点
async function clickLabelInGrid(s) {
  for (let i = 0; i < 8; i++) {
    const r = await rectOf(s);
    if (r) {
      await page.mouse.click(r.x + r.w / 2, r.y + r.h / 2);
      return true;
    }
    await page.mouse.move(640, 400);
    await page.mouse.wheel(0, 500);
    await sleep(500);
  }
  return false;
}

async function clickLabel(s) {
  const r = await rectOf(s);
  if (!r) return false;
  await page.mouse.click(r.x + r.w / 2, r.y + r.h / 2);
  return true;
}
const readerInfo = () => page.evaluate(() => {
  const root = document.getElementById('chord-reader-text');
  const cols = document.getElementById('chord-reader-columns');
  if (!root || !cols) return null;
  const ps = cols.querySelectorAll('p');
  const cs = getComputedStyle(cols);
  const cp = ps[0] ? getComputedStyle(ps[0]) : null;
  const m = /matrix\(([^)]+)\)/.exec(cs.transform);
  const cjk = ps[0] ? (ps[0].textContent.match(/[\u4e00-\u9fff]/g) || []).join('') : '';
  return {
    paras: ps.length,
    text: ps[0] ? ps[0].textContent : '',
    len: (cols.textContent || '').length,
    fontSize: cs.fontSize,
    lineHeight: cs.lineHeight,
    textAlign: cs.textAlign,
    fontFamily: cs.fontFamily.slice(0, 40),
    indent: cp ? cp.textIndent : '',
    paraGap: cp ? cp.marginBottom : '',
    bg: getComputedStyle(root).backgroundColor,
    fg: cs.color,
    tx: m ? parseFloat(m[1].split(',')[4]) : 0,
    rootWidth: root.clientWidth,
    // 只用汉字检查：ASCII 由排在前面的 Bitter 渲染，ChordKai 的 ASCII 分片不会被下载
    kai: cjk.length > 0 && document.fonts.check('16px ChordKai', cjk),
    bitter: document.fonts.check('16px Bitter', 'Bitter 123'),
  };
});
// 点正文的左/中/右区域（页眉 44px、页脚 44px 之外）。
// 分界在 1/3 与 2/3：1280 宽时中间区是 427..853，右侧要用 1100
const tapZone = (zone) => page.mouse.click(zone === 'left' ? 200 : zone === 'right' ? 1100 : 640, 400);
const waitForTextChange = (before) => page.waitForFunction(
  (t) => { const p = document.querySelector('#chord-reader-columns p'); return p && p.textContent !== t; },
  before, { timeout: 15000 });

await page.addInitScript((t) => {
  localStorage.setItem('token', t);
  // 从默认阅读偏好、章首开始
  localStorage.removeItem('reader_prefs');
  Object.keys(localStorage).filter((k) => k.startsWith('reader_anchor_')).forEach((k) => localStorage.removeItem(k));
}, token);
await page.goto(APP, { waitUntil: 'domcontentloaded' });
await page.waitForSelector('flt-semantics-placeholder', { timeout: 30000 });
await sleep(6000);
await page.evaluate(() => {
  const ph = document.querySelector('flt-semantics-placeholder');
  if (ph) ph.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true }));
});
await sleep(2000);

// 1) 阅读入口 → 书库 → 打开
step = 'books';
check(await hasText('阅读'), '左侧栏出现「阅读」入口');
check(await clickLabel('阅读'), '点击「阅读」');
await sleep(2500);
check(await hasText(first.title), '打开书库页（列表已加载）');
await page.screenshot({ path: SHOTS + 'books-1-grid.png' });
step = 'reader';
check(await clickLabel(first.title), '打开测试用书');
await page.waitForSelector('#chord-reader-columns p', { timeout: 20000 }).catch(() => {});
await sleep(2500);

// 2) 排版参数（Readest 默认值 + 中文环境覆盖）与字体分片
let info = await readerInfo();
check(!!info, '阅读页出现 DOM 文本层');
if (!info) {
  await page.screenshot({ path: SHOTS + 'books-fail.png' });
  console.log('\n阅读页没有出现，终止');
  await browser.close();
  process.exit(1);
}
check(info.paras > 10, `正文按段落排版（${info.paras} 段）`);
check(info.len > 2000, `正文长度 ${info.len}`);
check(info.fontSize === '16px', `字号 16px（实际 ${info.fontSize}）`);
check(info.lineHeight === '25.6px', `行高 1.6（实际 ${info.lineHeight}）`);
check(info.textAlign === 'justify', '两端对齐');
check(info.indent === '32px', `首行缩进 2em（实际 ${info.indent}）`);
check(info.paraGap === '16px', `段距 1em（实际 ${info.paraGap}）`);
check(info.rootWidth === 1280, '正文区左右各留 16px（栏宽上限 720）');
check(/ChordKai/.test(info.fontFamily) && /Bitter/.test(info.fontFamily),
    `字体：Bitter + ChordKai（${info.fontFamily}）`);
check(info.bg === 'rgb(255, 255, 255)' && info.fg === 'rgb(23, 23, 23)',
    `默认主题白底 #fff / 字 #171717（实际 ${info.bg} / ${info.fg}）`);
await page.waitForFunction(() => document.fonts.status === 'loaded', null, { timeout: 20000 }).catch(() => {});
await sleep(800);
const kaiSlices = fontRequests.filter((f) => f.startsWith('kai-')).length;
check(kaiSlices >= 1, `霞鹜文楷分片按需加载（${kaiSlices} 片，共 ${fontRequests.length} 个字体请求）`);
check(fontRequests.some((f) => f.startsWith('bitter.')), 'Bitter 分片已加载');
info = await readerInfo();
check(info.kai && info.bitter, '字体加载完成，正文用 ChordKai 渲染');
let label = await pageLabel();
check(!!label && label.pages >= 3, `页脚显示页码 x / y（${label?.raw}）`);
check(label?.page === 1 && !label?.more && info.tx === 0, '从第 1 页开始，分页已完成');
check(!(await hasText('目录')), '默认沉浸：工具栏隐藏');
await page.screenshot({ path: SHOTS + 'books-2-reader.png' });

// 3) 点按翻页：右侧下一页、左侧上一页
step = 'tap';
await tapZone('right');
await sleep(700);
info = await readerInfo();
label = await pageLabel();
check(label?.page === 2 && info.tx < -600, `点右侧翻到第 2 页（${label?.raw}，平移 ${info.tx}px）`);
await tapZone('left');
await sleep(700);
info = await readerInfo();
label = await pageLabel();
check(label?.page === 1 && info.tx === 0, `点左侧回到第 1 页（${label?.raw}）`);

// 4) 键盘翻页
step = 'keys';
await page.keyboard.press('ArrowRight');
await sleep(700);
check((await pageLabel())?.page === 2, '→ 键翻到第 2 页');
await page.keyboard.press('ArrowLeft');
await sleep(700);
check((await pageLabel())?.page === 1, '← 键回到第 1 页');

// 5) 工具栏 + 排版面板
step = 'chrome';
await tapZone('center');
await sleep(700);
check(await hasText('目录') && await hasText('排版'), '点中间呼出工具栏');
check(await hasText('下一章') && await hasText('上一章'), '页脚出现上一章/下一章');
await page.screenshot({ path: SHOTS + 'books-3-chrome.png' });
step = 'sheet';
check(await clickLabel('排版'), '打开排版面板');
await sleep(1200);
const sheetLabels = await labels();
// 纯文字标题会被合并进整页的语义组，这里断言可操作的控件（分段按钮/字号按钮）都在
const want = ['跟随系统', '浅色', '深色', '左右翻页', '上下滚动', '字大一点', '字小一点'];
check(want.every((w) => sheetLabels.some((x) => x.includes(w))),
    `排版面板：明暗 / 底色主题 / 翻页方式 / 字号（缺：${want.filter((w) => !sheetLabels.some((x) => x.includes(w))).join('、') || '无'}）`);
await page.screenshot({ path: SHOTS + 'books-4-sheet.png' });
// 先翻到第 2 页再改字号：改完应该还停在这一页的页首
await page.keyboard.press('Escape');
await sleep(800);
await tapZone('right');
await sleep(700);
check((await pageLabel())?.page === 2, '翻到第 2 页');
check(await clickLabel('排版'), '再次打开排版面板');
await sleep(1000);
check(await clickLabel('字大一点'), '点击「字大一点」');
await sleep(900);
info = await readerInfo();
check(info.fontSize === '17px', `字号变为 17px（实际 ${info.fontSize}）`);
await page.keyboard.press('Escape');
await sleep(800);
label = await pageLabel();
check(label?.page === 2 && !label?.more, `改字号后仍停在第 2 页页首（${label?.raw}）`);
check(await clickLabel('排版'), '第三次打开排版面板');
await sleep(1000);
check(await clickLabel('字小一点'), '点击「字小一点」');
await sleep(600);
check(await clickLabel('纸黄'), '选择「纸黄」底色');
await sleep(600);
info = await readerInfo();
check(info.fontSize === '16px' && info.bg === 'rgb(241, 232, 208)' && info.fg === 'rgb(91, 70, 54)',
    `字号 16px、主题切到纸黄（实际 ${info.fontSize} / ${info.bg} / ${info.fg}）`);
await page.screenshot({ path: SHOTS + 'books-5-sepia-sheet.png' });
// 切到上下滚动：正文层应改为可纵向滚动的单栏
const scrollMode = () => page.evaluate(() => {
  const sc = document.getElementById('chord-reader-scroller');
  const inner = document.getElementById('chord-reader-columns');
  return {
    overflowY: getComputedStyle(sc).overflowY,
    innerHeight: getComputedStyle(inner).height,
    colCount: getComputedStyle(inner).columnCount,
    scrollable: sc.scrollHeight > sc.clientHeight + 4,
  };
});
check(await clickLabel('上下滚动'), '切换「上下滚动」');
await sleep(1000);
// 面板盖住正文，先关掉再滚动（面板展开时滚轮滚的是面板自己）
await page.keyboard.press('Escape');
await sleep(1000);
let sm = await scrollMode();
check(sm.overflowY === 'auto' && (sm.colCount === 'auto' || sm.colCount === 'initial') && sm.scrollable,
    `滚动模式：单栏可纵向滚动（overflowY=${sm.overflowY}, column=${sm.colCount}, scrollable=${sm.scrollable}）`);
const beforeScroll = await page.evaluate(() => document.getElementById('chord-reader-scroller').scrollTop);
await page.mouse.move(640, 400);
await page.mouse.wheel(0, 600);
await sleep(900);
const afterScroll = await page.evaluate(() => document.getElementById('chord-reader-scroller').scrollTop);
check(afterScroll > beforeScroll, `滚轮可滚动正文（${beforeScroll} → ${afterScroll}）`);
check(await ensureChrome(), '工具栏仍在');
check(await clickLabel('排版'), '再次打开排版面板');
await sleep(1000);
check(await clickLabel('左右翻页'), '切回「左右翻页」');
await sleep(1000);
await page.keyboard.press('Escape');
await sleep(1000);
sm = await scrollMode();
check(sm.colCount === '1' && !sm.scrollable, '切回分页模式');
check(!(await hasText('底色')), '关闭排版面板');
check(JSON.parse(await page.evaluate(() => localStorage.getItem('reader_prefs') || '{}')).theme === 'sepia',
    '阅读偏好已持久化');

// 6) 翻章（工具栏保持展开）
step = 'next';
check(textStart !== textNext, '测试数据：下一章内容不同');
check(await hasText('下一章'), '换章后工具栏没有自动收起');
check(await clickLabel('下一章'), '点击「下一章」');
await waitForTextChange(info.text);
await sleep(3000);
info = await readerInfo();
label = await pageLabel();
check(textNext.startsWith(info.text.slice(0, 20)), '下一章正文已加载');
check(label?.page === 1 && info.tx === 0, `新章节从第 1 页开始（${label?.raw}）`);

// 7) 目录跳转
step = 'toc';
check(await clickLabel('目录'), '打开目录');
await sleep(1200);
const tocTitle = String(chapters[tocIndex]?.title ?? '');
await page.screenshot({ path: SHOTS + 'books-6-toc.png' });
check(tocTitle.length === 0 || (await hasText(tocTitle)), '目录显示章节名');
check(await clickLabel(tocTitle || `第 ${tocIndex + 1} 章`), `点击目录中的第 ${tocIndex + 1} 章`);
// 点的就是当前章时只是回到章首，不会重新加载
if (tocIndex !== nextIndex) await waitForTextChange(info.text);
await sleep(3000);
info = await readerInfo();
check(textToc.startsWith(info.text.slice(0, 20)), `第 ${tocIndex + 1} 章正文已加载`);

// 8) 进度已写回；重开书回到上次读到的页
step = 'progress';
const prog = (await api(`/books/${first.stable_id}/progress`, token)).progress;
check(prog && prog.chapter === tocIndex, `进度已同步（chapter=${prog?.chapter}）`);
if (tocIsLong) {
  await tapZone('right');
  await sleep(1500);
  label = await pageLabel();
  check(label?.page === 2, `翻到本章第 2 页（${label?.raw}）`);
} else {
  console.log('SKIP  目录目标章不足两页，跳过「翻到第 2 页」');
}
await page.keyboard.press('Escape');
await sleep(1500);
// 书库页的标志：右上角「重新扫描书库」按钮（搜索框的 hint 不进语义树）
check(await hasText('重新扫描书库') || await hasText('书库'), '返回书库');
// 本机保存的页内位置（调试用：重开后要按它回到同一页）
console.log('   [anchor]', await page.evaluate(() => {
  const k = Object.keys(localStorage).find((x) => x.startsWith('reader_anchor_'));
  return k ? localStorage.getItem(k) : null;
}));
check(await clickLabel(first.title), '重新打开同一本书');
await page.waitForSelector('#chord-reader-columns p', { timeout: 20000 }).catch(() => {});
// 等页码出现并稳定（打开书要拉目录+进度+正文；字体分片到位后还会重排一次）
await page.waitForFunction(() => [...document.querySelectorAll('flt-semantics')]
  .some((el) => /第 \d+ 页，共 \d+ 页/.test(el.textContent || '')), null, { timeout: 20000 }).catch(() => {});
let lastPage = -1;
for (let i = 0; i < 12; i++) {
  await sleep(500);
  const p = (await pageLabel())?.page;
  if (p === lastPage && p !== undefined) break;
  lastPage = p;
}
label = await pageLabel();
info = await readerInfo();
check(textToc.startsWith(info.text.slice(0, 20)), '重开后仍在刚才那一章');
check(label?.page === (tocIsLong ? 2 : 1), `重开后回到上次读到的页（${label?.raw}）`);

// 9) 章节插图：找到一本正文里有图片的书，打开含图的那一章，断言图片真的渲染出来
step = 'images';
let imgBook = null;
let imgChapter = -1;
for (const b of books.items) {
  if (!b.readable || b.chapter_count < 1) continue;
  for (let i = 0; i < Math.min(b.chapter_count, 6); i++) {
    const c = await api(`/books/${b.stable_id}/content?chapter=${i}`, token);
    if ((c.blocks || []).some((x) => x.type === 'image')) {
      imgBook = b;
      imgChapter = i;
      break;
    }
  }
  if (imgBook) break;
}
check(!!imgBook, imgBook ? `找到带插图的章节（第 ${imgChapter + 1} 章）` : '书库里没有带插图的书，跳过');
if (imgBook) {
  await apiPost(`/books/${imgBook.stable_id}/progress`, token,
    { chapter: imgChapter, offset: 0, percent: 0.05, status: 'reading' });
  await page.keyboard.press('Escape');
  await sleep(1500);
  check(await clickLabelInGrid(imgBook.title), '打开带插图的测试书');
  await page.waitForSelector('#chord-reader-columns img', { timeout: 20000 }).catch(() => {});
  await sleep(1500);
  const imgs = await page.evaluate(() => [...document.querySelectorAll('#chord-reader-columns img')]
    .map((im) => ({ w: im.naturalWidth, h: im.naturalHeight, cw: im.clientWidth, ch: im.clientHeight, src: im.src.slice(0, 24) })));
  check(imgs.length > 0, `阅读页渲染出 ${imgs.length} 张插图`);
  check(imgs.every((i) => i.w > 0 && i.h > 0), `插图已解码（${imgs.map((i) => i.w + 'x' + i.h).join(', ')}）`);
  check(imgs.every((i) => i.cw > 40 && i.ch > 40), `插图有实际显示尺寸（${imgs.map((i) => i.cw + 'x' + i.ch).join(', ')}）`);
  check(imgs.every((i) => i.src.startsWith('data:image/')), '插图经后端取字节后内联渲染（不暴露书库地址）');
  await page.screenshot({ path: SHOTS + 'books-8-image.png' });
}

// 10) 版式选项：双页 / 单页 / 页边距 / 行距 / 对齐 / 无动画
step = 'columns';
const colsOf = () => page.evaluate(() => {
  const inner = document.getElementById('chord-reader-columns');
  const sc = document.getElementById('chord-reader-scroller');
  const root = document.getElementById('chord-reader-text');
  const cs = getComputedStyle(inner);
  return {
    columns: cs.columnCount,
    lineHeight: cs.lineHeight,
    align: cs.textAlign,
    padding: getComputedStyle(root).paddingLeft,
    scrollerWidth: Math.round(sc.getBoundingClientRect().width),
    page: (document.querySelector('flt-semantics') ? null : null),
  };
});
await ensureChrome();
check(await clickLabel('排版'), '打开排版面板（版式选项）');
await sleep(1000);
const sheetLabels2 = await labels();
const want2 = ['单页', '双页', '自动', '行距', '页边距', '窄', '标准', '宽', '两端对齐', '左对齐', '滑动', '无动画'];
check(want2.every((w) => sheetLabels2.some((x) => x.includes(w))),
    `排版面板包含分栏/行距/边距/对齐/动画（缺：${want2.filter((w) => !sheetLabels2.some((x) => x.includes(w))).join('、') || '无'}）`);
let before = await colsOf();
check(before.columns === '1', `默认单页（column-count=${before.columns}）`);
check(await clickLabel('双页'), '切换到「双页」');
await sleep(1200);
let after = await colsOf();
check(after.columns === '2', `双页：两栏并排（column-count=${after.columns}）`);
check(after.scrollerWidth > before.scrollerWidth * 1.5,
    `双页一屏有两栏宽（${before.scrollerWidth} → ${after.scrollerWidth}px）`);
await page.screenshot({ path: SHOTS + 'books-9-double.png' });
check(await clickLabel('单页'), '切回「单页」');
await sleep(1000);
after = await colsOf();
check(after.columns === '1', '单页：一栏');
check(await clickLabel('宽'), '页边距切「宽」');
await sleep(1000);
after = await colsOf();
check(after.padding === '32px', `页边距生效（padding=${after.padding}）`);
check(await clickLabel('左对齐'), '对齐切「左对齐」');
await sleep(1000);
after = await colsOf();
check(after.align === 'start', `左对齐生效（text-align=${after.align}）`);
check(await clickLabel('两端对齐'), '切回「两端对齐」');
await sleep(800);
check(await clickLabel('标准'), '页边距切回「标准」');
await sleep(800);
await page.keyboard.press('Escape');
await sleep(800);
const prefs = JSON.parse(await page.evaluate(() => localStorage.getItem('reader_prefs') || '{}'));
check(prefs.columnMode === 'single' && prefs.align === 'justify' && prefs.sideMargin === 16,
    `版式偏好已持久化（${JSON.stringify({ columnMode: prefs.columnMode, align: prefs.align, sideMargin: prefs.sideMargin })}）`);

// 11) 书库管理：导入 TXT（API）→ 点「重新扫描书库」出现在列表 → 从卡片删除
step = 'manage';
await page.keyboard.press('Escape');
await sleep(1500);
check(await hasText('书库') || await hasText('刷新'), '回到书库页');
const NL = String.fromCharCode(10);
// 首行要符合 talebook-go 的章节正则（第X章…），书名就取这一行，方便在网格里认出来
const marker = '第一章 E2E导入测试';
const body = [marker, ...Array(40).fill('这是端到端测试导入的正文段落。'), '第二章 结尾', '结束。'].join(NL) + NL;
const beforeTotal = (await api('/books?size=100', token)).total;
const fd = new FormData();
fd.append('file', new Blob([body], { type: 'text/plain' }), 'e2e-upload.txt');
const impRes = await fetch(API + '/books/import', {
  method: 'POST', headers: { Authorization: 'Bearer ' + token }, body: fd,
});
const impJson = await impRes.json();
check(impRes.ok && impJson.book, `导入接口成功（${impRes.status}，新增《${String(impJson.book?.title ?? '').slice(0, 10)}》）`);
const afterImport = await api('/books?size=100', token);
check(afterImport.total === beforeTotal + 1, `导入后书库多一本（${beforeTotal} → ${afterImport.total}）`);
const imported = afterImport.items.find((b) => b.stable_id === impJson.book?.stable_id);

// UI：点「重新扫描书库」刷新列表，新书应出现在网格里
check(await clickLabel('重新扫描书库'), '点击「重新扫描书库」');
await sleep(2500);
check(!!imported && (await hasText(imported.title)), '网格里出现新导入的书');

if (imported) {
  // 点这本书卡片上的删除按钮（同一张卡片里离书名最近的那个「删除书籍」）
  const title = imported.title;
  const clicked = await page.evaluate(([title, tip]) => {
    const sem = [...document.querySelectorAll('flt-semantics')];
    const titleEl = sem.find((e) => (e.textContent || '').includes(title));
    const dels = sem.filter((e) => (e.getAttribute('aria-label') || '').includes(tip));
    if (!titleEl || !dels.length) return false;
    const tr = titleEl.getBoundingClientRect();
    let best = null;
    for (const d of dels) {
      const r = d.getBoundingClientRect();
      const dist = Math.abs(r.x - tr.x) + Math.abs(r.y - tr.y);
      if (!best || dist < best.dist) best = { dist, r };
    }
    if (!best) return false;
    const cx = best.r.x + best.r.width / 2, cy = best.r.y + best.r.height / 2;
    return { x: cx, y: cy };
  }, [title, '删除书籍']);
  if (clicked) await page.mouse.click(clicked.x, clicked.y);
  else {
    const del = await rectOf('删除书籍');
    if (del) await page.mouse.click(del.x + del.w / 2, del.y + del.h / 2);
  }
  await sleep(1200);
  check(await hasText('删除书籍'), '弹出删除确认');
  check(await clickLabel('删除'), '确认删除');
  await sleep(2500);
  const afterDelete = await api('/books?size=100', token);
  check(afterDelete.total === beforeTotal, `删除后书库恢复（${afterDelete.total} 本）`);
  check(!(afterDelete.items || []).some((b) => (b.title || '').includes(marker)), '列表里已没有这本书');
}

// 12) 书库流程不依赖外网资源（主界面原有请求与阅读无关）// 12) 书库流程不依赖外网资源（主界面原有请求与阅读无关）
const afterBooks = external.filter((e) => e.step !== 'main');
check(afterBooks.length === 0, `书库流程无外部请求（${afterBooks.length} 个）`);
for (const e of afterBooks) console.log('   [external]', e.step, e.url.split('/').pop().slice(0, 60));
if (failed.length) console.log('失败请求:', failed.slice(0, 5));
await page.screenshot({ path: SHOTS + 'books-7-reopened.png' });

await browser.close();
console.log(failures === 0 ? '\nALL PASS' : `\n${failures} FAILURES`);
process.exit(failures === 0 ? 0 : 1);
