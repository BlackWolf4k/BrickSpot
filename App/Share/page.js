// BrickSpot in the browser of an iPad. The Mac knows everything: which page is open, where its pieces are, and what the camera sees. This page
// shows it, and tells the Mac what the fingers do. The Mac's side of it is in WebShare.swift.
'use strict';

const $ = id => document.getElementById(id);
const pause = ms => new Promise(done => setTimeout(done, ms));
const moves = !matchMedia('(prefers-reduced-motion: reduce)').matches;
const me = Math.random().toString(36).slice(2, 12);
/** What the Mac has said last. */
let state = null;

// ---------------------------------------------------------------------------------------------------------------------------------------------
// Talking to the Mac

/** Which state of the Mac this page shows. With 0 it gets the whole state again. */
let version = 0;
/** Questions that wait for news end when the page comes back into view: whatever they were connected to may be gone. */
let waiting = new AbortController();

function comeBack() {
  if (document.hidden) return;
  version = 0;
  waiting.abort();
  waiting = new AbortController();
}
for (const [what, event] of [[document, 'visibilitychange'], [window, 'pageshow'], [window, 'online']]) what.addEventListener(event, comeBack);

/** Only comes back with an answer that is of use. */
async function ask(path, options = {}, seconds = 12) {
  const end = AbortSignal.timeout(seconds * 1000), signal = options.signal ? AbortSignal.any ? AbortSignal.any([options.signal, end]) : options.signal : end;
  const answer = await fetch(path, { credentials: 'same-origin', ...options, signal });
  if (answer.ok) return answer;
  throw Object.assign(new Error('The Mac says ' + answer.status), { status: answer.status });
}

async function tell(what, more = {}) {
  try {
    const answer = await ask('/do', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ what, me, ...more }) });
    return answer.status === 200 ? await answer.json() : {};
  } catch {
    // This page may already show what the Mac never heard of.
    comeBack();
    return null;
  }
}

/** Codes that the Mac did not take. Asking again would not change that. */
const refused = new Set();

/** The code that lets this browser in is the end of the address. It stays there, so that the page can be put on the home screen. */
async function enter() {
  for (const code of new Set([location.hash.slice(1), remembered()])) {
    if (!code || refused.has(code)) continue;
    try {
      await ask('/enter', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ code }) });
      try { localStorage.setItem('code', code); } catch { /* A private window forgets it. */ }
      return true;
    } catch (problem) {
      // Any other trouble is not about the code.
      if (problem.status !== 403) throw problem;
      refused.add(code);
    }
  }
  return false;
}

// Another code in the address does not load the page again by itself.
addEventListener('hashchange', () => location.reload());

function remembered() { try { return localStorage.getItem('code'); } catch { return null; } }

function away(title, text) {
  $('away').hidden = !title;
  if (title) { $('away').querySelector('b').textContent = title; $('away').querySelector('p').textContent = text; }
}

async function follow() {
  let misses = 0, entries = 0;
  for (;;) {
    try {
      const news = await (await ask(`/state?after=${version}&me=${me}`, { signal: waiting.signal }, 32)).json();
      version = news.version;
      misses = entries = 0;
      away();
      if (news.state) { state = news.state; show(); }
    } catch (problem) {
      if (problem.status === 401) {
        let isIn = false;
        try { isIn = await enter(); } catch { /* The next try will tell. */ }
        if (!isIn) { away('This iPad needs a code', 'Open BrickSpot’s settings on the Mac, and point the camera of this iPad at the code there.'); await pause(3000); } else if (++entries > 3) { away('This browser forgets the code', 'BrickSpot needs a cookie to know this iPad again. Please allow cookies in Safari’s settings.'); await pause(3000); }
        continue;
      }
      if (document.hidden) { await pause(500); continue; }
      version = 0;
      misses += 1;
      if (misses > 2) away('The Mac doesn’t answer', 'BrickSpot has to be open there, and both have to be in the same Wi-Fi. This page goes on by itself.');
      await pause(Math.min(3000, 250 * misses));
    }
  }
}

// ---------------------------------------------------------------------------------------------------------------------------------------------
// Building bits of the page

function make(kind, name = '', text = null, ...inside) {
  const e = document.createElement(kind);
  if (name) e.className = name;
  if (text !== null) e.textContent = text;
  e.append(...inside);
  return e;
}

function draw(kind, attributes = {}, ...inside) {
  const e = document.createElementNS('http://www.w3.org/2000/svg', kind);
  for (const [name, value] of Object.entries(attributes)) e.setAttribute(name, value);
  e.append(...inside);
  return e;
}

function button(text, action, name = '') {
  const b = make('button', name, text);
  b.addEventListener('click', action);
  return b;
}

/** Drawn for this page, by the names that the Mac uses for its own. */
const symbols = {
  'scope': 'M12 3v4M12 17v4M3 12h4M17 12h4M12 6a6 6 0 1 0 0 12a6 6 0 1 0 0-12',
  'checkmark.circle': 'M12 3a9 9 0 1 0 0 18a9 9 0 1 0 0-18M8 12.5l3 3l5-6',
  'checkmark.circle.fill': 'M12 3a9 9 0 1 0 0 18a9 9 0 1 0 0-18M8 12.5l3 3l5-6',
  'questionmark.circle': 'M12 3a9 9 0 1 0 0 18a9 9 0 1 0 0-18M9.5 9.5a2.5 2.5 0 1 1 3.6 2.2c-.8.4-1.1.9-1.1 1.8M12 16.6v.1',
  'questionmark.square.dashed': 'M4 8V4h4M16 4h4v4M20 16v4h-4M8 20H4v-4M9.5 9.5a2.5 2.5 0 1 1 3.6 2.2c-.8.4-1.1.9-1.1 1.8M12 16.6v.1',
  'eye': 'M2.5 12c5-8 14-8 19 0c-5 8-14 8-19 0M12 9a3 3 0 1 0 0 6a3 3 0 1 0 0-6',
  'eye.slash': 'M2.5 12c5-8 14-8 19 0c-5 8-14 8-19 0M4 4l16 16',
  'pause.circle': 'M12 3a9 9 0 1 0 0 18a9 9 0 1 0 0-18M10 9v6M14 9v6',
  'moon.zzz': 'M20 14.5A8.5 8.5 0 0 1 9.5 4a8.5 8.5 0 1 0 10.5 10.5',
  'lock': 'M6 11h12v9H6zM8.5 11V8a3.5 3.5 0 0 1 7 0v3',
  'iphone.slash': 'M7 3h10v18H7zM4 4l16 16',
  'shippingbox': 'M4 8l8-4l8 4v8l-8 4l-8-4zM4 8l8 4l8-4M12 12v8',
  'cube.transparent': 'M4 8l8-4l8 4v8l-8 4l-8-4zM4 8l8 4l8-4M12 12v8',
};

function sentence(words) {
  const line = make('div', 'words ' + words.kind);
  line.append(words.kind === 'busy' ? make('i', 'spinner') : draw('svg', { viewBox: '0 0 24 24' }, draw('path', { d: symbols[words.symbol] ?? symbols['questionmark.circle'] })), make('span', '', words.text));
  return line;
}

/** A part as drawn in the manual, with its outline lit up if that is known. `most` is how large it may get. */
function partTile(part, most = null) {
  const picture = new Image(), frame = make('div', '', null, picture), tile = make('div', 'part', null, frame);
  picture.alt = part.name;
  if (part.outline) {
    frame.append(draw('svg', { viewBox: '0 0 1 1', preserveAspectRatio: 'none' }, draw('path', { class: 'glow', d: part.outline }), draw('path', { d: part.outline })));
    tile.style.width = most.width + 'px';
    tile.style.height = most.height + 'px';
    // The artwork is small, and larger than this it only gets blurry.
    picture.addEventListener('load', () => {
      const k = Math.min(1.6, (most.width - 28) / picture.naturalWidth, (most.height - 28) / picture.naturalHeight);
      picture.style.width = picture.naturalWidth * k + 'px';
      picture.style.height = picture.naturalHeight * k + 'px';
      picture.style.maxWidth = 'none';
    });
  }
  picture.src = `/part?n=${part.id}&of=${encodeURIComponent(state.manual.id)}`;
  return tile;
}

// ---------------------------------------------------------------------------------------------------------------------------------------------
// The whole window, divided between the manual and the table as in the app

/** What the last update has drawn, by what it was about. Nothing is drawn again that has not changed. */
const drawn = {};
function hasChanged(what, value) {
  const text = JSON.stringify(value);
  if (drawn[what] === text) return false;
  drawn[what] = text;
  return true;
}

function show() {
  arrange();
  showManual();
  showTable();
}

const foot = 78;

function insets() {
  const style = getComputedStyle(document.documentElement), number = name => parseFloat(style.getPropertyValue(name)) || 0;
  return { top: number('--top'), bottom: number('--bottom') };
}

function arrange() {
  const width = innerWidth, height = innerHeight, isTall = height > width, { top, bottom } = insets(), page = state.manual ?? { width: 552.8, height: 496 }, shape = page.width / page.height;
  if (!hasChanged('window', [width, height, top, bottom, shape, Boolean(state.manual), state.camera.proportion, state.camera.turns])) return;
  const manual = $('manual').style, table = $('table').style;
  $('manual').hidden = !state.manual;
  let size = isTall ? { width, height: Math.round(Math.min(width / shape + foot + top, height * 0.525)) } : { width: Math.round(Math.min(height * shape, width * 0.525)), height };
  if (!state.manual) size = { width: 0, height: isTall ? 0 : height };
  manual.width = size.width + 'px';
  manual.height = size.height + 'px';
  $('slider').style.bottom = (14 + (isTall ? 0 : bottom)) + 'px';
  const room = { width: isTall ? width : width - size.width, height: isTall ? height - size.height : height };
  table.width = room.width + 'px';
  table.height = room.height + 'px';
  table.paddingTop = (isTall ? 0 : top) + 'px';
  table.paddingBottom = Math.max(12, bottom) + 'px';

  // Whatever there is to say goes below the picture or beside it, wherever that leaves the picture larger.
  const turned = state.camera.turns % 2 ? 1 / state.camera.proportion : state.camera.proportion;
  const inside = { width: room.width - 24, height: room.height - 62 - (isTall ? 0 : top) - Math.max(12, bottom) };
  const fit = (w, h) => { const best = Math.max(40, Math.min(h, w / turned)); return { width: best * turned, height: best }; };
  const below = fit(inside.width, inside.height - 112), beside = fit(inside.width - 240, inside.height), isBeside = beside.height > below.height, picture = isBeside ? beside : below;
  const card = isBeside ? { width: inside.width - picture.width, height: picture.height } : { width: inside.width, height: Math.min(210, inside.height - picture.height) };
  $('rest').className = isBeside ? 'beside' : '';
  $('rest').classList.toggle('short', card.height <= 180);
  $('picture').style.width = picture.width + 'px';
  $('picture').style.height = picture.height + 'px';
  $('card').style.width = card.width + 'px';
  $('card').style.height = card.height + 'px';
  plan.picture = picture;
  plan.card = card;
  plan.isBeside = isBeside;
  drawn.lights = drawn.card = null;
  view.top = top;
  view.bottom = foot + (isTall ? 0 : bottom);
  place();
  sharpen(120);
}

const plan = { picture: { width: 0, height: 0 }, card: { width: 0, height: 0 }, isBeside: false };

addEventListener('resize', () => { if (state) { closePopover(); show(); } });

// ---------------------------------------------------------------------------------------------------------------------------------------------
// The page of the manual

/** `x` and `y` are the point of the page in the middle of the view, `k` is how many points of the screen one of the page takes. */
const view = { page: 0, zoom: 1, x: 0, y: 0, k: 1, left: 0, top: 0, bottom: foot, originX: 0, originY: 0 };
const dots = () => Math.min(3, devicePixelRatio || 1);

function place() {
  const m = state.manual, box = $('manual').getBoundingClientRect();
  if (!m || !box.width) return;
  const room = { width: box.width, height: Math.max(1, box.height - view.top - view.bottom) };
  const k = Math.min(room.width / m.width, room.height / m.height) * view.zoom;
  const settle = (v, length, space) => space >= length - 0.5 ? length / 2 : Math.min(Math.max(v, space / 2), length - space / 2);
  view.x = settle(view.x, m.width, room.width / k);
  view.y = settle(view.y, m.height, room.height / k);
  view.k = k;
  view.originX = Math.round((room.width / 2 - view.x * k) * dots()) / dots();
  view.originY = Math.round((view.top + room.height / 2 - view.y * k) * dots()) / dots();
  const sheet = $('sheet').style;
  sheet.width = m.width * k + 'px';
  sheet.height = m.height * k + 'px';
  sheet.transform = `translate(${view.originX}px, ${view.originY}px)`;
  placeTag();
}

/** A point of the page, in its own points; nothing beside it. */
function pagePoint(x, y) {
  const box = $('manual').getBoundingClientRect(), m = state.manual, p = { x: (x - box.left - view.originX) / view.k, y: (y - box.top - view.originY) / view.k };
  return p.x >= 0 && p.y >= 0 && p.x <= m.width && p.y <= m.height ? p : null;
}

/** Painted pages, by number and width. */
const prints = new Map();

function printed(n, width) {
  const key = `${state.manual.id} ${n} ${width}`;
  let print = prints.get(key);
  if (print) { prints.delete(key); prints.set(key, print); return print; }
  print = (async () => {
    const answer = await ask(`/page?n=${n}&w=${width}`, {}, 25), url = URL.createObjectURL(await answer.blob()), picture = new Image();
    picture.src = url;
    // Unpacked beforehand it does not flicker. A browser that is not painting at the moment would take forever, though.
    await Promise.race([picture.decode().catch(() => {}), pause(400)]);
    return { url, edge: answer.headers.get('X-Edge') };
  })();
  prints.set(key, print);
  print.then(done => { print.done = done; }, () => prints.delete(key));
  if (prints.size > 24) { const [oldest, old] = prints.entries().next().value; prints.delete(oldest); old.then(p => setTimeout(() => URL.revokeObjectURL(p.url), 5000), () => {}); }
  return print;
}

/** The best version of a page that is here already. */
function ready(n) {
  const all = [...prints.entries()].filter(([key, p]) => p.done && key.startsWith(`${state.manual.id} ${n} `));
  return all.sort(([a], [b]) => Number(a.split(' ').pop()) - Number(b.split(' ').pop())).pop()?.[1].done;
}

const wantedWidth = () => Math.min(3600, Math.ceil(state.manual.width * view.k * dots() / 40) * 40);

/** Puts another picture onto the sheet. It is ready to be shown, so nothing flickers. */
function put(print) {
  if ($('print').src === print.url) return;
  const next = new Image();
  next.id = 'print';
  next.alt = '';
  next.src = print.url;
  $('print').replaceWith(next);
  if (print.edge) $('manual').style.backgroundColor = print.edge;
}

let sharpening = 0;
/** Gets the open page as sharp as this screen can show it, and then the ones next to it, so that turning a page never waits. */
async function sharpen(delay = 0) {
  const turn = ++sharpening, n = view.page;
  if (!n) return;
  if (delay) await pause(delay);
  if (turn !== sharpening) return;
  const width = wantedWidth();
  try {
    if (!ready(n)) { const small = await printed(n, 360); if (n === view.page && !turning) put(small); }
    const sharp = await printed(n, width);
    if (turn !== sharpening) return;
    if (!turning) put(sharp);
    if (view.zoom > 1) return;
    for (const other of [n + 1, n - 1]) if (other >= 1 && other <= state.manual.pages && turn === sharpening) await printed(other, width);
  } catch { if (turn === sharpening) sharpen(1500); }
}

function showManual() {
  const m = state.manual;
  if (!m) return;
  if (hasChanged('page', [m.id, m.page])) {
    const old = view.page, isNear = Math.abs(m.page - old) === 1 && view.zoom === 1;
    view.page = m.page;
    closePopover();
    leave();
    light($('kept'), null);
    drawn.kept = null;
    const next = ready(m.page);
    if (old && isNear && next && moves && $('print').src && !document.hidden) turnTo(next, m.page > old); else if (next) { land(); put(next); } else land();
    place();
    sharpen();
  }
  if (hasChanged('title', [m.title, m.page, m.pages])) {
    $('title').textContent = m.title;
    $('count').textContent = `${m.page} of ${m.pages}`;
    $('back').disabled = m.page <= 1;
    $('forward').disabled = m.page >= m.pages;
    if (!isSliding) slideTo(m.page);
  }
  if (hasChanged('kept', m.kept)) light($('kept'), m.kept);
  $('reading').hidden = !state.reading;
  if (state.reading && hasChanged('reading', state.reading)) {
    $('reading').querySelector('span').textContent = state.reading.detail;
    $('reading').querySelector('progress').value = state.reading.share;
  }
}

/** The page that is being turned: like in a ring binder, it swings around its left edge. */
let turning = null;

function turnTo(next, isForward) {
  land();
  const flying = new Image();
  flying.className = 'flying';
  flying.src = isForward ? $('print').src : next.url;
  if (isForward) put(next);
  $('marks').before(flying);
  const flat = { transform: 'rotateY(0deg)', filter: 'brightness(1)' }, upright = { transform: 'rotateY(-90deg)', filter: 'brightness(0.6)' };
  const flight = flying.animate(isForward ? [flat, upright] : [upright, flat], { duration: 260, easing: isForward ? 'cubic-bezier(.45,.05,.8,.7)' : 'cubic-bezier(.2,.3,.3,1)', fill: 'forwards' });
  const mine = turning = { flying, next }, end = () => { if (turning === mine) { land(); sharpen(); } };
  flight.finished.then(end, () => {});
  // A browser that saves power may never finish it.
  setTimeout(end, 700);
}

function land() {
  if (!turning) return;
  const { flying, next } = turning;
  turning = null;
  put(next);
  flying.remove();
}

function light(group, outline) {
  $('marks').setAttribute('viewBox', `0 0 ${state.manual.width} ${state.manual.height}`);
  if (outline) for (const path of group.children) path.setAttribute('d', outline);
  group.classList.toggle('on', Boolean(outline));
}

/** Shows at once where the manual is going. */
function openPage(n) {
  const page = Math.min(Math.max(1, n), state.manual.pages);
  if (page !== state.manual.page) { state.manual = { ...state.manual, page, kept: null, title: page === state.manual.page ? state.manual.title : '' }; showManual(); tell('show', { page }); }
}

$('back').addEventListener('click', () => openPage(state.manual.page - 1));
$('forward').addEventListener('click', () => openPage(state.manual.page + 1));

let isSliding = false, slid = 0;
function slideTo(n) {
  const leaf = $('leaf');
  leaf.max = state.manual.pages;
  leaf.value = n;
  leaf.style.setProperty('--share', 100 * (n - 1) / Math.max(1, state.manual.pages - 1) + '%');
}
$('leaf').addEventListener('input', () => {
  isSliding = true;
  clearTimeout(slid);
  slid = setTimeout(() => { isSliding = false; slideTo(state.manual.page); }, 600);
  const n = Number($('leaf').value);
  slideTo(n);
  openPage(n);
});

addEventListener('keydown', e => {
  if (!state?.manual || e.target === $('leaf')) return;
  if (e.key === 'ArrowRight') openPage(state.manual.page + 1);
  else if (e.key === 'ArrowLeft') openPage(state.manual.page - 1);
  else if (e.key === 'Escape') closePopover();
});

// ---------------------------------------------------------------------------------------------------------------------------------------------
// Fingers on the page: a tap picks a piece, a finger that stays looks around, a swipe turns the page, and two fingers zoom

const fingers = new Map();
/** What the fingers are up to: `press` until that is clear, then `look`, `swipe`, `pan` or `pinch`; and `over` until all are lifted. */
let deed = null, pressing = 0, pinch = null;

/** Where somebody points, and whether by hovering with a pencil or a mouse. Only one question about that is on its way at a time. */
const pointing = { at: null, isBusy: false, found: null, isHovering: false };

function look(x, y, isHovering) {
  pointing.at = { x, y };
  pointing.isHovering = isHovering;
  if (!pointing.isBusy) keepLooking();
}

async function keepLooking() {
  pointing.isBusy = true;
  let last = null;
  while (pointing.at && pointing.at !== last) {
    last = pointing.at;
    const p = pagePoint(last.x, last.y), reply = p ? await tell('point', { page: state.manual.page, ...p, slack: slack(pointing.isHovering) }) : (await tell('leave'), {});
    if (!pointing.at) break;
    pointing.found = reply?.piece ?? null;
    light($('pointed'), pointing.found?.outline === state.manual.kept ? null : pointing.found?.outline);
    placeTag();
  }
  pointing.isBusy = false;
  if (!pointing.at) tell('leave');
}

function leave() {
  const wasThere = pointing.at;
  pointing.at = null;
  pointing.found = null;
  if (state.manual) light($('pointed'), null);
  placeTag();
  if (wasThere && !pointing.isBusy) tell('leave');
}

/** A finger is wider than a pointer. */
const slack = isPrecise => (isPrecise ? 1.5 : 5) / Math.max(1, view.zoom);

function placeTag() {
  const tag = $('tag'), found = pointing.found;
  tag.hidden = !found;
  if (!found) return;
  tag.querySelector('b').textContent = found.title;
  tag.querySelector('span').textContent = found.detail;
  const outline = $('pointed').lastElementChild, box = outline.getAttribute('d') === found.outline ? outline.getBBox() : $('kept').lastElementChild.getBBox(), side = $('manual').getBoundingClientRect();
  const x = view.originX + (box.x + box.width / 2) * view.k, half = tag.offsetWidth / 2 + 8;
  let y = view.originY + box.y * view.k - 10;
  // Above the finger, which would hide it otherwise.
  if (!pointing.isHovering && pointing.at) y = Math.min(y, pointing.at.y - side.top - 44);
  if (y - tag.offsetHeight < view.top + 6) y = pointing.isHovering ? view.originY + (box.y + box.height) * view.k + 10 + tag.offsetHeight : view.top + 6 + tag.offsetHeight;
  tag.style.left = Math.min(Math.max(x, half), side.width - half) + 'px';
  tag.style.top = y + 'px';
}

async function pick(x, y) {
  const p = pagePoint(x, y), page = state.manual.page, reply = p ? await tell('pick', { page, ...p, slack: slack(false) }) : {};
  pointing.at = null;
  pointing.found = null;
  placeTag();
  light($('pointed'), null);
  if (!reply || state.manual.page !== page) return;
  if (reply.question) return askWhich(reply.question);
  if (reply.piece) { state.manual.kept = reply.piece.outline; showManual(); flash(); return; }
  // Nothing is there: the edges turn the page, and anywhere else the piece is put away.
  const box = $('manual').getBoundingClientRect();
  if (view.zoom === 1 && x - box.left < 60 && page > 1) openPage(page - 1);
  else if (view.zoom === 1 && box.right - x < 60 && page < state.manual.pages) openPage(page + 1);
  else if (state.manual.kept || state.card.part) tell('putAway');
}

/** Confirms a tap. */
function flash() { if (moves) $('kept').lastElementChild.animate([{ fill: 'rgba(0, 181, 255, .95)' }, { fill: 'rgba(0, 181, 255, .3)' }], 350); }

function zoomTo(zoom, x, y) {
  const box = $('manual').getBoundingClientRect(), px = (x - box.left - view.originX) / view.k, py = (y - box.top - view.originY) / view.k, before = view.k / view.zoom;
  view.zoom = Math.min(Math.max(zoom, 1), 7);
  if (view.zoom < 1.02) view.zoom = 1;
  const k = before * view.zoom, middleY = view.top + (box.height - view.top - view.bottom) / 2;
  view.x = px - (x - box.left - box.width / 2) / k;
  view.y = py - (y - box.top - middleY) / k;
  place();
  sharpen(140);
}

function pan(dx, dy) {
  view.x -= dx / view.k;
  view.y -= dy / view.k;
  place();
}

const manual = $('manual');
const isOnPage = e => state?.manual && !e.target.closest('#slider, #reading');

manual.addEventListener('pointerdown', e => {
  if (!isOnPage(e) || e.button > 0) return;
  manual.setPointerCapture(e.pointerId);
  fingers.set(e.pointerId, { x: e.clientX, y: e.clientY, startX: e.clientX, startY: e.clientY });
  clearTimeout(pressing);
  if (fingers.size === 1) {
    deed = 'press';
    if (e.pointerType === 'mouse') return;
    pressing = setTimeout(() => { if (deed === 'press') { deed = 'look'; const f = [...fingers.values()][0]; if (f) look(f.x, f.y, false); } }, 250);
  } else if (fingers.size === 2) {
    leave();
    deed = 'pinch';
    pinch = null;
  }
});

manual.addEventListener('pointermove', e => {
  const f = fingers.get(e.pointerId);
  if (!f) {
    // Hovering
    if (e.pointerType !== 'touch') { if (isOnPage(e)) look(e.clientX, e.clientY, true); else leave(); }
    return;
  }
  const dx = e.clientX - f.x, dy = e.clientY - f.y;
  f.x = e.clientX;
  f.y = e.clientY;
  const farX = f.x - f.startX, farY = f.y - f.startY;
  if (deed === 'press' && Math.hypot(farX, farY) > 9) {
    clearTimeout(pressing);
    leave();
    deed = view.zoom > 1 ? 'pan' : 'swipe';
    if (deed === 'pan') pan(farX, farY);
  } else if (deed === 'pan') pan(dx, dy);
  if (deed === 'look') look(f.x, f.y, false);
  // One page per swipe, however long it is.
  if (deed === 'swipe' && Math.abs(farX) > 45 && Math.abs(farX) > Math.abs(farY)) { deed = 'over'; openPage(state.manual.page + (farX < 0 ? 1 : -1)); }
  if (deed === 'pinch' && fingers.size === 2) {
    const [a, b] = [...fingers.values()], middle = { x: (a.x + b.x) / 2, y: (a.y + b.y) / 2 }, distance = Math.max(20, Math.hypot(a.x - b.x, a.y - b.y));
    if (!pinch) pinch = { zoom: view.zoom, distance, middle };
    pan(middle.x - pinch.middle.x, middle.y - pinch.middle.y);
    pinch.middle = middle;
    zoomTo(pinch.zoom * distance / pinch.distance, middle.x, middle.y);
  }
});

function lift(e) {
  const f = fingers.get(e.pointerId);
  if (!f) return;
  fingers.delete(e.pointerId);
  clearTimeout(pressing);
  const isTap = e.type === 'pointerup' && (deed === 'press' || deed === 'look');
  if (isTap) pick(f.x, f.y); else if (deed === 'look') leave();
  deed = fingers.size ? 'over' : null;
}
manual.addEventListener('pointerup', lift);
manual.addEventListener('pointercancel', lift);
manual.addEventListener('pointerleave', e => { if (!fingers.has(e.pointerId) && e.pointerType !== 'touch') leave(); });
manual.addEventListener('wheel', e => {
  if (!isOnPage(e)) return;
  e.preventDefault();
  if (e.ctrlKey) zoomTo(view.zoom * Math.exp(-e.deltaY / 120), e.clientX, e.clientY); else if (view.zoom > 1) pan(-e.deltaX, -e.deltaY);
}, { passive: false });
// The browser has gestures and menus of its own.
for (const name of ['gesturestart', 'gesturechange', 'contextmenu', 'dblclick']) document.addEventListener(name, e => e.preventDefault(), { passive: false });
manual.addEventListener('touchmove', e => { if (isOnPage(e)) e.preventDefault(); }, { passive: false });

// ---------------------------------------------------------------------------------------------------------------------------------------------
// The question which part a piece is, and the menus

let closing = null;
/** Lays something over the page next to a place on the screen. A tap anywhere else puts it away. */
function popover(content, box, whenClosed = null) {
  closePopover();
  closing = whenClosed;
  const cover = $('cover');
  cover.hidden = false;
  cover.append(content);
  const w = content.offsetWidth, h = content.offsetHeight, { top, bottom } = insets(), low = innerHeight - bottom - 10, clamp = (v, least, most) => Math.max(least, Math.min(v, most));
  let x = box.left + box.width / 2 - w / 2, y = box.bottom + 12;
  if (y + h > low) y = box.top - 12 - h;
  if (y < top + 10) { y = box.top + box.height / 2 - h / 2; x = box.right + 14 + w < innerWidth ? box.right + 14 : box.left - 14 - w; }
  content.style.left = clamp(x, 10, innerWidth - w - 10) + 'px';
  content.style.top = clamp(y, top + 10, Math.max(top + 10, low - h)) + 'px';
}

function closePopover() {
  if ($('cover').hidden) return;
  $('cover').hidden = true;
  $('cover').replaceChildren();
  const then = closing;
  closing = null;
  then?.();
}
$('cover').addEventListener('pointerdown', e => { if (e.target === $('cover')) { e.preventDefault(); closePopover(); } });

function askWhich(question) {
  light($('pointed'), question.piece.outline);
  const outline = $('pointed').lastElementChild.getBoundingClientRect(), card = make('div', 'popover');
  function fill(parts, columns, rest) {
    const grid = make('div', 'grid');
    grid.style.gridTemplateColumns = `repeat(${columns}, 118px)`;
    for (const part of parts) {
      const b = button(null, () => { closePopover(); tell('answer', { id: question.id, part: part.id }); });
      b.textContent = '';
      b.setAttribute('aria-label', part.name);
      b.append(partTile(part), make('span', '', part.name));
      grid.append(b);
    }
    card.replaceChildren(make('h1', '', 'Which piece is it?'), grid);
    if (rest.length) card.append(button('None of these…', () => { fill([...parts, ...rest], Math.min(4, Math.floor((innerWidth - 60) / 126)), []); popoverAgain(); }, 'more'));
  }
  const likely = question.likely.slice(0, 9), popoverAgain = () => popover(card, outline, () => light($('pointed'), null));
  fill(likely, Math.min(3, Math.max(1, likely.length)), question.others);
  popoverAgain();
}

function menu(items, box) {
  const list = make('div', 'popover menu');
  for (const item of items) {
    if (!item) list.append(make('hr'));
    else if (typeof item === 'string') list.append(make('h2', '', item));
    else {
      const b = button(item.text, () => { closePopover(); item.action(); });
      if (item.isOn) b.append(make('span', '', '✓'));
      b.disabled = Boolean(item.isOff);
      list.append(b);
    }
  }
  popover(list, box);
}

$('menu').addEventListener('click', () => {
  const m = state.manual;
  menu([
    'Go to',
    { text: 'First Step', isOff: !m?.firstStep, action: () => openPage(m.firstStep) },
    { text: 'Parts List', isOff: !m?.partsList, action: () => openPage(m.partsList) },
    null,
    { text: 'Look Again', action: () => tell('lookAgain') },
    { text: 'Turn the Picture', action: () => tell('turn') },
    ...(state.camera.hasFlash ? [{ text: 'Use the Flash When Needed', isOn: state.camera.usesFlash, action: () => tell('flash', { isOn: !state.camera.usesFlash }) }] : []),
  ], $('menu').getBoundingClientRect());
});

$('source').addEventListener('click', () => {
  menu(['Look through', ...state.camera.sources.map(s => ({ text: s.name, isOn: s.isChosen, action: () => tell('source', { name: s.id }) }))], $('source').getBoundingClientRect());
});

// ---------------------------------------------------------------------------------------------------------------------------------------------
// The live picture

/** Where something of the live picture is on the screen, after its quarter turns. */
function onScreen(x, y) {
  const [u, v] = [[x, y], [1 - y, x], [1 - x, 1 - y], [y, 1 - x]][state.camera.turns % 4];
  return [u * plan.picture.width, v * plan.picture.height];
}

/** The other way round, in shares of the picture as the camera takes it. */
function inPicture(px, py) {
  const u = px / plan.picture.width, v = py / plan.picture.height;
  return [[u, v], [v, 1 - u], [1 - u, 1 - v], [1 - v, u]][state.camera.turns % 4];
}

let newest = null;
function paint() {
  if (!newest) return;
  const turns = state.camera.turns % 4, canvas = $('live'), isOdd = turns % 2 === 1, w = newest.width, h = newest.height;
  const width = isOdd ? h : w, height = isOdd ? w : h;
  if (canvas.width !== width || canvas.height !== height) { canvas.width = width; canvas.height = height; }
  const pen = canvas.getContext('2d', { alpha: false });
  pen.setTransform(...[[1, 0, 0, 1, 0, 0], [0, 1, -1, 0, width, 0], [-1, 0, 0, -1, width, height], [0, -1, 1, 0, 0, height]][turns]);
  pen.drawImage(newest, 0, 0);
}

/** One picture after the other, as fast as they come and only while somebody looks. */
async function watch() {
  let number = 0, misses = 0;
  for (;;) {
    if (!state || document.hidden || state.camera.state !== 'live') { await pause(200); continue; }
    try {
      const width = Math.round(plan.picture.width * dots() * (state.camera.turns % 2 ? state.camera.proportion : 1) / 160) * 160;
      const answer = await ask(`/table?after=${number}&w=${Math.min(1600, width)}`, { signal: waiting.signal }, 20);
      misses = 0;
      if (answer.status !== 200) continue;
      number = Number(answer.headers.get('X-Number'));
      const next = await createImageBitmap(await answer.blob());
      newest?.close?.();
      newest = next;
      paint();
    } catch { misses += 1; await pause(Math.min(2000, 150 * misses)); }
  }
}

function showTable() {
  const c = state.camera;
  if (hasChanged('header', [c.name, c.sample, state.marks])) {
    $('source').textContent = c.name;
    $('sample').hidden = !c.sample;
    $('sample').querySelector('span').textContent = c.sample ?? '';
    showMarks();
  }
  if (hasChanged('turns', c.turns)) paint();
  if (hasChanged('notice', [c.state, c.words, c.sources])) showNotice();
  $('sweep').hidden = !c.isSearching;
  if (hasChanged('lights', [state.lights, c.turns])) showLights();
  if (hasChanged('card', [state.card, state.manual?.id])) showCard();
}

$('sample').firstElementChild.addEventListener('click', () => tell('sample', { id: -1 }));
$('sample').lastElementChild.addEventListener('click', () => tell('sample', { id: 1 }));

/** Takes the place of the live picture while there is none, and says why. */
function showNotice() {
  const c = state.camera, box = $('notice');
  box.hidden = c.state === 'live';
  $('live').style.visibility = c.state === 'live' || c.state === 'resting' ? '' : 'hidden';
  box.replaceChildren();
  if (c.words) box.append(sentence(c.words));
  if (c.state === 'resting') box.append(button('Wake It Up', () => tell('wake'), 'pill strong'));
  if (c.state === 'missing') box.append(button('Try Again', () => tell('wake'), 'pill'));
  if (c.state === 'choosing' || c.state === 'missing') {
    if (c.state === 'choosing') box.append(make('b', '', 'Which camera looks at your bricks?'));
    for (const s of c.sources.filter(s => !s.isChosen)) {
      const b = button(s.name, () => tell('source', { name: s.id }), 'choice');
      b.append(make('span', '', s.hint));
      box.append(b);
    }
  }
}

const lit = new Map();
/** Lights up the found pieces on the live picture, while everything around them steps back. */
function showLights() {
  const { width, height } = plan.picture, all = $('lights').lastElementChild, now = new Set(state.lights.map(l => l.id));
  $('lights').setAttribute('viewBox', `0 0 ${width} ${height}`);
  for (const [id, e] of lit) if (!now.has(id)) { lit.delete(id); e.style.opacity = 0; setTimeout(() => e.remove(), 250); }
  let veil = `M0 0H${width}V${height}H0Z`, isAny = false;
  for (const l of state.lights) {
    const points = [];
    for (let i = 0; i + 1 < l.outline.length; i += 2) points.push(onScreen(l.outline[i], l.outline[i + 1]));
    const outline = 'M' + points.map(p => p.map(v => v.toFixed(1)).join(' ')).join('L') + 'Z', [x, y] = onScreen(...l.middle);
    const xs = points.map(p => p[0]), ys = points.map(p => p[1]), size = Math.max(Math.max(...xs) - Math.min(...xs), Math.max(...ys) - Math.min(...ys));
    let e = lit.get(l.id);
    if (!e) {
      e = draw('g', {}, draw('path', { class: 'glow' }), draw('path', { class: 'glow' }), draw('path', { class: 'line' }), draw('circle'), draw('g', { class: 'check' }, draw('circle', { class: 'disc', r: 21 }), draw('path', { class: 'tick', d: 'M-9 1l6 6l12-13' })));
      lit.set(l.id, e);
      all.append(e);
    }
    const [far, near, line, ring, check] = e.children;
    for (const path of [far, near, line]) path.setAttribute('d', outline);
    ring.setAttribute('cx', x);
    ring.setAttribute('cy', y);
    // Small pieces get a ring around them, or they would be easy to miss.
    ring.setAttribute('r', Math.max(54, size * 1.5) / 2);
    for (const part of check.children) part.setAttribute('transform', `translate(${x} ${y})`);
    e.setAttribute('class', ['light', l.state, l.isSure ? 'sure' : 'maybe', size < 38 ? 'small' : ''].join(' '));
    if (l.state !== 'taken') { veil += outline; isAny = true; }
  }
  if (isAny) $('veil').setAttribute('d', veil);
  $('veil').classList.toggle('on', isAny);
}

/** Says in words what there is to know about the piece that is lit up, or about the open page. */
function showCard() {
  const c = state.card, card = $('card'), texts = make('div', 'texts', null, make('h1', '', c.title));
  card.replaceChildren();
  if (!state.manual) { texts.firstElementChild.textContent = 'Open a building manual on the Mac first.'; card.append(texts); return; }
  if (c.part) {
    const height = plan.isBeside ? Math.min(174, plan.card.height * 0.28 + 44) : Math.min(150, plan.card.height - 24);
    card.append(partTile(c.part, { width: plan.isBeside ? Math.min(194, plan.card.width - 18) : height * 1.15, height }));
  }
  if (c.detail) {
    const line = make('div', 'soft', c.detail + '  ');
    if (c.canCorrect) line.append(button('Not this piece?', async () => { const reply = await tell('correct'); if (reply?.question) askWhich(reply.question); }));
    texts.append(line);
  }
  if (c.words) texts.append(sentence(c.words));
  if (c.canUndo) texts.append(button('Wrong piece?', () => tell('wrongTaken')));
  if (c.words?.note) texts.append(make('div', 'soft', c.words.note));
  if (c.hint && (plan.isBeside || plan.card.height > 130)) texts.append(make('div', 'hint', c.hint));
  card.append(texts);
  if (c.others.length) card.append(make('div', 'several soft', c.othersTitle, make('div', '', null, ...c.others.map(p => partTile(p)))));
}

// ---------------------------------------------------------------------------------------------------------------------------------------------
// While calibrating: what the user says about the lights

function showMarks() {
  const m = state.marks, save = $('save'), note = $('note');
  save.hidden = !m;
  note.hidden = !m?.note;
  if (!m) return;
  save.textContent = { no: m.count ? `Save ${m.count} Mark${m.count === 1 ? '' : 's'}` : 'Save', underway: 'Saving…', late: 'Waiting for the Storage…', done: 'Saved' }[m.saving];
  save.disabled = !m.canSave && m.saving !== 'done';
  save.classList.toggle('strong', m.canSave && m.count > 0);
  if (m.note) note.replaceChildren(make('span', '', { missed: 'Noted as missed', wrong: 'Noted as wrong' }[m.note.kind] ?? 'Noted as right'), button('Undo', () => tell('takeBack')));
}
$('save').addEventListener('click', () => { if (state.marks?.canSave) tell('save'); });

/** The light that somebody means who touches the picture there. */
function lightAt(px, py) {
  let best = null, least = 34;
  for (const l of state.lights) {
    if (l.state === 'taken') continue;
    const path = lit.get(l.id)?.querySelector('.line'), point = $('lights').createSVGPoint(), [x, y] = onScreen(...l.middle);
    point.x = px;
    point.y = py;
    const far = path?.isPointInFill(point) ? 0 : Math.hypot(x - px, y - py);
    if (far < least) { best = l; least = far; }
  }
  return best;
}

let touch = null, lastTap = null;
$('picture').addEventListener('pointerdown', e => {
  if (!state?.marks || state.camera.state !== 'live' || e.target.closest('button')) return;
  const box = $('picture').getBoundingClientRect(), x = e.clientX - box.left, y = e.clientY - box.top;
  clearTimeout(touch?.timer);
  // A finger that stays on a light opens its menu.
  const timer = setTimeout(() => {
    const light = lightAt(x, y);
    touch = null;
    if (light) menu([{ text: 'Right Piece', action: () => tell('right', { id: light.id }) }, { text: 'Wrong Piece', action: () => tell('wrong', { id: light.id }) }], { left: e.clientX - 20, right: e.clientX + 20, top: e.clientY - 20, bottom: e.clientY + 20, width: 40, height: 40 });
  }, 450);
  touch = { x, y, timer };
});
$('picture').addEventListener('pointermove', e => {
  if (!touch) return;
  const box = $('picture').getBoundingClientRect();
  if (Math.hypot(e.clientX - box.left - touch.x, e.clientY - box.top - touch.y) > 12) { clearTimeout(touch.timer); touch = null; }
});
$('picture').addEventListener('pointerup', () => {
  if (!touch) return;
  clearTimeout(touch.timer);
  const { x, y } = touch, now = performance.now();
  touch = null;
  if (lastTap && now - lastTap.time < 400 && Math.hypot(x - lastTap.x, y - lastTap.y) < 30) {
    lastTap = null;
    const [u, v] = inPicture(x, y);
    tell('mark', { x: u, y: v });
  } else lastTap = { x, y, time: now };
});
$('picture').addEventListener('pointercancel', () => { clearTimeout(touch?.timer); touch = null; });

follow();
watch();
