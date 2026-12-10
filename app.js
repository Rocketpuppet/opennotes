import { strokeHit, smooth, segment, segStart, tailStart } from './geom.js';

const W = 1240, H = 1754; // logical page size (A4 ratio); PDF pages keep their own height
const $ = s => document.querySelector(s);
const COLORS = ['#111111', '#1d4ed8', '#dc2626', '#16a34a', '#9333ea', '#f59e0b'];
const PDFJS = 'https://cdn.jsdelivr.net/npm/pdfjs-dist@4.10.38/build/';

// ---------- storage: IndexedDB, one record per notebook ----------
const dbp = new Promise((res, rej) => {
  const r = indexedDB.open('opennotes', 1);
  r.onupgradeneeded = () => r.result.createObjectStore('notebooks', { keyPath: 'id' });
  r.onsuccess = () => res(r.result);
  r.onerror = () => rej(r.error);
});
async function tx(mode, fn) {
  const db = await dbp;
  return new Promise((res, rej) => {
    const t = db.transaction('notebooks', mode);
    const req = fn(t.objectStore('notebooks'));
    t.oncomplete = () => res(req.result);
    t.onerror = () => rej(t.error);
  });
}
const store = {
  all: () => tx('readonly', s => s.getAll()),
  put: nb => tx('readwrite', s => s.put(nb)),
  del: id => tx('readwrite', s => s.delete(id)),
};
navigator.storage?.persist?.(); // ask the browser not to evict notes

let saveTimer = null;
function scheduleSave() {
  nb.updated = Date.now();
  clearTimeout(saveTimer);
  saveTimer = setTimeout(flushSave, 400);
}
function flushSave() {
  if (!saveTimer || !nb) return;
  clearTimeout(saveTimer);
  saveTimer = null;
  store.put(nb).catch(e => alert('Could not save your notes: ' + e.message + '\nUse Backup to keep a copy.'));
}
document.addEventListener('visibilitychange', () => document.hidden && flushSave());

// ---------- state ----------
let nb = null, pageIdx = 0;
let tool = 'ballpoint', lastInk = 'ballpoint', color = COLORS[0], size = 4, fingerDraw = false;
let undoStack = [], redoStack = [];
let cur = null, activePointer = null, erasing = false, eraseStartLen = 0;
let scale = 1;
const ink = $('#ink'), live = $('#live'), tip = $('#tip'), wet = $('#wet'), pageEl = $('#page');
const ictx = ink.getContext('2d'), lctx = live.getContext('2d'), tctx = tip.getContext('2d');
const page = () => nb.pages[pageIdx];
const pageH = p => p.h || H;
const newNotebook = (name, pages = [{ strokes: [] }]) =>
  ({ id: crypto.randomUUID(), name, paper: 'lined', pages, updated: Date.now() });

// ---------- library ----------
async function showLibrary() {
  endPlacing();
  flushSave();
  nb = null;
  $('#editor').hidden = true;
  $('#library').hidden = false;
  const list = (await store.all()).sort((a, b) => b.updated - a.updated);
  const grid = $('#grid');
  grid.replaceChildren();
  if (!list.length) grid.append(Object.assign(document.createElement('p'), { className: 'empty', textContent: 'No notebooks yet. Create one or import a PDF.' }));
  for (const n of list) {
    const card = document.createElement('div');
    card.className = 'card';
    const open = Object.assign(document.createElement('button'), { className: 'open' });
    open.append(Object.assign(document.createElement('strong'), { textContent: n.name }),
      Object.assign(document.createElement('span'), { textContent: `${n.pages.length} page${n.pages.length > 1 ? 's' : ''} · ${new Date(n.updated).toLocaleDateString()}` }));
    open.onclick = () => openNotebook(n);
    const ren = Object.assign(document.createElement('button'), { textContent: 'Rename' });
    ren.onclick = async () => {
      const name = prompt('Notebook name', n.name);
      if (name?.trim()) { n.name = name.trim(); await store.put(n); showLibrary(); }
    };
    const del = Object.assign(document.createElement('button'), { textContent: 'Delete', className: 'danger' });
    del.onclick = async () => {
      if (confirm(`Delete "${n.name}"? This cannot be undone.`)) { await store.del(n.id); showLibrary(); }
    };
    card.append(open, ren, del);
    grid.append(card);
  }
}

$('#newNb').onclick = async () => {
  const name = prompt('Notebook name', 'Untitled');
  if (!name?.trim()) return;
  const n = newNotebook(name.trim());
  await store.put(n);
  openNotebook(n);
};

// ---------- editor ----------
function openNotebook(n) {
  nb = n;
  $('#library').hidden = true;
  $('#editor').hidden = false;
  $('#title').textContent = n.name;
  $('#paper').value = n.paper;
  goPage(0);
}
function goPage(i) {
  endPlacing();
  pageIdx = Math.max(0, Math.min(nb.pages.length - 1, i));
  undoStack = []; redoStack = [];
  $('#pageNo').textContent = `${pageIdx + 1} / ${nb.pages.length}`;
  layout();
  $('#scroller').scrollTop = 0;
}
function layout() {
  const cssW = Math.min($('#scroller').clientWidth - 24, 1100);
  const cssH = cssW * pageH(page()) / W;
  pageEl.style.width = cssW + 'px';
  pageEl.style.height = cssH + 'px';
  const dpr = devicePixelRatio || 1;
  for (const c of [ink, live, tip]) { c.width = Math.round(cssW * dpr); c.height = Math.round(cssH * dpr); }
  scale = (cssW * dpr) / W;
  render();
}
addEventListener('resize', () => nb && layout());

function render() {
  ictx.setTransform(scale, 0, 0, scale, 0, 0);
  renderPage(ictx, page(), nb.paper, render);
}

// Decoded images for PDF page backgrounds and inserted pictures (items with tool 'image').
const imgCache = new WeakMap();
function imgOf(o, src) {
  let img = imgCache.get(o);
  if (!img) { img = new Image(); img.src = src; imgCache.set(o, img); }
  return img;
}
const pageImages = p => [...(p.bg ? [imgOf(p, p.bg)] : []), ...p.strokes.filter(s => s.tool === 'image').map(s => imgOf(s, s.src))];
function drawImg(c, img, x, y, w, h, onReady) {
  if (!img.complete) img.onload = () => onReady?.();
  else if (img.naturalWidth) c.drawImage(img, x, y, w, h); // skip broken images instead of throwing
}
// Draws a page; if an image on it is still loading, calls onReady once it has.
function renderPage(c, p, paper, onReady) {
  const h = pageH(p);
  c.fillStyle = '#fff';
  c.fillRect(0, 0, W, h);
  if (p.bg) drawImg(c, imgOf(p, p.bg), 0, 0, W, h, onReady);
  else drawPaper(c, paper, h);
  for (const s of p.strokes) {
    if (s.tool === 'image') drawImg(c, imgOf(s, s.src), s.x, s.y, s.w, s.h, onReady);
    else drawStroke(c, s);
  }
}

function drawPaper(c, paper, h) {
  const g = 62;
  c.strokeStyle = '#cfdcec';
  c.fillStyle = '#aab8cc';
  c.lineWidth = 2;
  c.beginPath();
  if (paper === 'lined') {
    for (let y = 186; y < h; y += g) { c.moveTo(0, y); c.lineTo(W, y); }
    c.stroke();
    c.strokeStyle = '#f2b8b8';
    c.beginPath(); c.moveTo(150, 0); c.lineTo(150, h);
  } else if (paper === 'grid') {
    for (let x = g; x < W; x += g) { c.moveTo(x, 0); c.lineTo(x, h); }
    for (let y = g; y < h; y += g) { c.moveTo(0, y); c.lineTo(W, y); }
  } else if (paper === 'dots') {
    for (let x = g; x < W; x += g) for (let y = g; y < h; y += g) c.fillRect(x - 2, y - 2, 4, 4);
  }
  c.stroke();
}

// 'pen' is what pressure strokes were saved as before the Pen/Pencil split.
const isPressure = s => s.tool === 'pencil' || s.tool === 'pen';

// Pencil: dense samples drawn as round-capped polylines, split only where the width (rounded
// to 0.2 units, far below a pixel) changes: width follows pressure without one draw per sample.
const diameter = (s, q) => Math.round(s.width * (0.4 + 1.2 * q[2]) * 5) / 5;
function pressureRuns(s, samples) {
  const runs = [];
  let run = null, last = samples[0];
  for (const q of samples) {
    const w = diameter(s, q);
    if (!run || run.w !== w) {
      run = { w, path: new Path2D() };
      run.path.moveTo(last[0], last[1]);
      if (!runs.length) run.path.lineTo(last[0] + 0.01, last[1]); // lets a tap show as a dot
      runs.push(run);
    }
    run.path.lineTo(q[0], q[1]);
    last = q;
  }
  return runs;
}
// Pen and highlighter: one constant-width curve through segment midpoints.
function curvePath(s) {
  const p = s.points, path = new Path2D();
  path.moveTo(p[0][0], p[0][1]);
  if (p.length === 1 || p.every(q => q[0] === p[0][0] && q[1] === p[0][1])) {
    path.arc(p[0][0], p[0][1], 0.1, 0, 2 * Math.PI); // a tap -> round dot
    return path;
  }
  for (let i = 1; i < p.length - 1; i++) {
    path.quadraticCurveTo(p[i][0], p[i][1], (p[i][0] + p[i + 1][0]) / 2, (p[i][1] + p[i + 1][1]) / 2);
  }
  path.lineTo(p.at(-1)[0], p.at(-1)[1]);
  return path;
}
const pathCache = new WeakMap(); // finished strokes never change, so build each path once
function inkStyle(c, s) {
  c.strokeStyle = s.color;
  c.lineWidth = s.width;
  c.lineCap = c.lineJoin = 'round';
}
// shape: a Path2D (pen, highlighter) or pencil width runs
function paint(c, shape) {
  if (shape instanceof Path2D) return c.stroke(shape);
  for (const r of shape) { c.lineWidth = r.w; c.stroke(r.path); }
}
function drawStroke(c, s) {
  let shape = pathCache.get(s);
  if (!shape) pathCache.set(s, shape = isPressure(s) ? pressureRuns(s, smooth(s.points)) : curvePath(s));
  inkStyle(c, s);
  c.globalAlpha = s.tool === 'hl' ? 0.35 : 1;
  paint(c, shape);
  c.globalAlpha = 1;
}

// ---------- input: Apple Pencil draws, fingers scroll (palm rejection) ----------
// iPad Safari reports the Pencil through touch events at a higher rate than pointer events,
// so there the Pencil is read from touches (touchType 'stylus') and pen pointer events are ignored.
const iosStylus = typeof Touch !== 'undefined' && 'touchType' in Touch.prototype;
const canDraw = e => (e.pointerType === 'pen' && !iosStylus) || (e.pointerType === 'mouse' && e.button === 0) || (e.pointerType === 'touch' && fingerDraw);
const round2 = v => Math.round(v * 100) / 100;
let rect = null, predicted = [], frame = 0, liveDone = 0, renderFrame = 0;
let tipBox = null; // device-pixel area the tip layer last drew into: only that is cleared each frame
let vel = [0, 0], lastPos = null, lastT = 0; // pen velocity (page units / ms) for predicting the tip
const PREDICT_MS = 12, PREDICT_MAX = 20; // draw ~1 frame ahead of the pen, never far
function toPage(x, y, pressure) { // rect is read once per stroke: the page can't scroll mid-stroke
  return [Math.round((x - rect.left) / rect.width * W * 10) / 10,
    Math.round((y - rect.top) / rect.height * pageH(page()) * 10) / 10, pressure];
}
function snapshot() { undoStack.push(page().strokes.slice()); redoStack = []; }
function eraseAt(pt) {
  const before = page().strokes.length;
  page().strokes = page().strokes.filter(s => s.tool === 'image' || !strokeHit(s, pt[0], pt[1], size * 3 + 6)); // the eraser leaves pictures alone
  if (page().strokes.length !== before) renderFrame ||= requestAnimationFrame(() => { renderFrame = 0; render(); }); // one repaint per frame
}
function clear(c) {
  c.setTransform(1, 0, 0, 1, 0, 0);
  c.clearRect(0, 0, c.canvas.width, c.canvas.height);
}
const clearLive = () => { clear(lctx); clear(tctx); tipBox = null; };
// Draw at most once per display frame, however fast samples arrive. Work per frame stays
// constant however long the stroke gets: finished curve pieces are drawn once onto the live
// layer, and only the short unfinished end (plus predicted points) is redrawn on the tip layer.
// The wet layers are drawn opaque; the highlighter's transparency is the #wet group's CSS opacity.
const requestLive = () => { frame ||= requestAnimationFrame(drawLive); };
function drawLive() {
  frame = 0;
  if (!cur) return;
  const p = cur.points, n = p.length, pr = isPressure(cur);
  lctx.setTransform(scale, 0, 0, scale, 0, 0);
  inkStyle(lctx, cur);
  for (let i = liveDone + 1; i <= n - 2; i++) {
    const a = segStart(p, i);
    if (pr) paint(lctx, pressureRuns(cur, [a, ...segment(p, i)]));
    else {
      const path = new Path2D();
      path.moveTo(a[0], a[1]);
      path.quadraticCurveTo(p[i][0], p[i][1], (p[i][0] + p[i + 1][0]) / 2, (p[i][1] + p[i + 1][1]) / 2);
      paint(lctx, path);
    }
  }
  liveDone = Math.max(liveDone, n - 2);
  tctx.setTransform(1, 0, 0, 1, 0, 0);
  if (tipBox) tctx.clearRect(...tipBox); else clear(tctx);
  const tail = [tailStart(p), p[n - 1], ...predicted];
  const xs = tail.map(q => q[0]), ys = tail.map(q => q[1]), pad = cur.width * 1.6 + 2;
  const x0 = Math.min(...xs) - pad, y0 = Math.min(...ys) - pad;
  tipBox = [x0 * scale, y0 * scale, (Math.max(...xs) + pad - x0) * scale, (Math.max(...ys) + pad - y0) * scale];
  tctx.setTransform(scale, 0, 0, scale, 0, 0);
  inkStyle(tctx, cur);
  paint(tctx, pr ? pressureRuns(cur, tail) : curvePath({ points: tail }));
}

function begin(id, x, y, pressure, eraseButton) {
  if (activePointer !== null) return false;
  activePointer = id;
  rect = live.getBoundingClientRect();
  const pt = toPage(x, y, round2(pressure));
  if (tool === 'eraser' || eraseButton) {
    snapshot();
    erasing = true;
    eraseStartLen = page().strokes.length;
    eraseAt(pt);
    return true;
  }
  cur = { tool, color, width: tool === 'hl' ? size * 5 : tool === 'ballpoint' ? size * 0.8 : size, points: [pt] };
  predicted = [];
  liveDone = 0;
  vel = [0, 0];
  lastPos = null;
  wet.style.opacity = tool === 'hl' ? 0.35 : 1;
  requestLive();
  return true;
}
// samples / pred: [[clientX, clientY, pressure], ...]; t: event time in ms
function move(id, samples, pred, t) {
  if (id !== activePointer) return;
  for (const [x, y, pr] of samples) {
    if (erasing) { eraseAt(toPage(x, y, 0)); continue; }
    const last = cur.points.at(-1);
    const pt = toPage(x, y, round2(last[2] + 0.35 * (pr - last[2]))); // ease pressure so width doesn't flicker
    if (Math.hypot(pt[0] - last[0], pt[1] - last[1]) >= 0.4) cur.points.push(pt); // skip sub-pixel jitter
  }
  if (!cur) return;
  const last = cur.points.at(-1), dt = t - lastT;
  if (pred.length) predicted = pred.map(([x, y]) => toPage(x, y, last[2]));
  else { // Safari has no predicted events: extrapolate from smoothed velocity
    if (lastPos && dt > 0 && dt < 50) vel = [0.6 * (last[0] - lastPos[0]) / dt + 0.4 * vel[0], 0.6 * (last[1] - lastPos[1]) / dt + 0.4 * vel[1]];
    const ax = vel[0] * PREDICT_MS, ay = vel[1] * PREDICT_MS, k = Math.min(1, PREDICT_MAX / (Math.hypot(ax, ay) || 1));
    predicted = [[last[0] + ax * k, last[1] + ay * k, last[2]]];
  }
  lastPos = last;
  lastT = t;
  requestLive();
}
function end(id) {
  if (id !== activePointer) return;
  activePointer = null;
  if (erasing) {
    erasing = false;
    if (page().strokes.length === eraseStartLen) undoStack.pop(); // nothing erased
    else scheduleSave();
    return;
  }
  cancelAnimationFrame(frame);
  frame = 0;
  snapshot();
  page().strokes.push(cur);
  ictx.setTransform(scale, 0, 0, scale, 0, 0);
  drawStroke(ictx, cur);
  cur = null;
  clearLive();
  scheduleSave();
}

// Pointer events: mouse, Windows/Android pens (incl. the eraser end), fingers in finger mode.
const sample = e => [e.clientX, e.clientY, e.pointerType === 'pen' ? e.pressure : 0.5];
live.addEventListener('pointerdown', e => {
  if (canDraw(e) && begin('p' + e.pointerId, ...sample(e), (e.buttons & 32) !== 0)) live.setPointerCapture(e.pointerId);
});
live.addEventListener('pointermove', e => {
  if ('p' + e.pointerId !== activePointer) return;
  const co = e.getCoalescedEvents?.(); // every hardware sample, not just one per frame
  move(activePointer, (co?.length ? co : [e]).map(sample), (e.getPredictedEvents?.() ?? []).map(sample), e.timeStamp);
});
for (const type of ['pointerup', 'pointercancel']) live.addEventListener(type, e => end('p' + e.pointerId));

// Touch events: the Apple Pencil on iPad, and blocking scroll / the magnifier while drawing.
const stylusIn = list => [...list].find(t => t.touchType === 'stylus');
live.addEventListener('touchstart', e => {
  if (fingerDraw || stylusIn(e.touches)) e.preventDefault();
  const t = iosStylus && stylusIn(e.changedTouches);
  if (t) begin('t' + t.identifier, t.clientX, t.clientY, t.force, false);
}, { passive: false });
live.addEventListener('touchmove', e => {
  if (fingerDraw || stylusIn(e.touches)) e.preventDefault();
  const t = [...e.changedTouches].find(t => 't' + t.identifier === activePointer);
  if (t) move(activePointer, [[t.clientX, t.clientY, t.force]], [], e.timeStamp);
}, { passive: false });
for (const type of ['touchend', 'touchcancel']) {
  live.addEventListener(type, e => { for (const t of e.changedTouches) end('t' + t.identifier); });
}

// Apple Pencil Pro squeeze, sent by the native iPad app (ios/): erase while squeezing,
// then go back to the tool in use before.
let toolBeforeSqueeze = null;
window.opennotesSqueeze = phase => {
  if (!nb) return;
  if (phase === 'began' && toolBeforeSqueeze === null) {
    toolBeforeSqueeze = tool;
    $('[data-tool="eraser"]').click();
  } else if (phase === 'ended' && toolBeforeSqueeze !== null) {
    $(`[data-tool="${toolBeforeSqueeze}"]`).click();
    toolBeforeSqueeze = null;
  }
};

// ---------- toolbar ----------
for (const b of document.querySelectorAll('[data-tool]')) {
  b.onclick = () => {
    tool = b.dataset.tool;
    if (tool !== 'eraser') lastInk = tool;
    document.querySelectorAll('[data-tool]').forEach(x => x.setAttribute('aria-pressed', x === b));
  };
}
for (const c of COLORS) {
  const b = document.createElement('button');
  b.className = 'swatch';
  b.style.background = c;
  b.setAttribute('aria-label', 'Color ' + c);
  b.setAttribute('aria-pressed', c === color);
  b.onclick = () => {
    color = c;
    if (tool === 'eraser') $(`[data-tool="${lastInk}"]`).click();
    document.querySelectorAll('.swatch').forEach(x => x.setAttribute('aria-pressed', x === b));
  };
  $('#colors').append(b);
}
$('#size').onchange = e => { size = +e.target.value; };
$('#finger').onclick = e => {
  fingerDraw = !fingerDraw;
  e.currentTarget.setAttribute('aria-pressed', fingerDraw);
};
$('#paper').onchange = e => { nb.paper = e.target.value; render(); scheduleSave(); };
$('#undo').onclick = () => {
  if (!undoStack.length) return;
  redoStack.push(page().strokes);
  page().strokes = undoStack.pop();
  render(); scheduleSave();
};
$('#redo').onclick = () => {
  if (!redoStack.length) return;
  undoStack.push(page().strokes);
  page().strokes = redoStack.pop();
  render(); scheduleSave();
};
$('#back').onclick = showLibrary;
$('#prev').onclick = () => goPage(pageIdx - 1);
$('#next').onclick = () => goPage(pageIdx + 1);
$('#addPage').onclick = () => {
  nb.pages.splice(pageIdx + 1, 0, { strokes: [] });
  scheduleSave();
  goPage(pageIdx + 1);
};
$('#delPage').onclick = () => {
  if (nb.pages.length === 1) return alert('A notebook needs at least one page.');
  if (!confirm(`Delete page ${pageIdx + 1}? This cannot be undone.`)) return;
  nb.pages.splice(pageIdx, 1);
  scheduleSave();
  goPage(pageIdx);
};
addEventListener('keydown', e => {
  if (!nb || !(e.ctrlKey || e.metaKey) || e.key.toLowerCase() !== 'z') return;
  e.preventDefault();
  (e.shiftKey ? $('#redo') : $('#undo')).click();
});

// ---------- export to PDF (via the print sheet: iPad "Save to Files" / "Print to PDF") ----------
$('#export').onclick = async () => {
  const out = $('#print');
  out.replaceChildren();
  for (const p of nb.pages) {
    await Promise.all(pageImages(p).map(img => img.decode().catch(() => {})));
    const c = document.createElement('canvas');
    c.width = W; c.height = pageH(p);
    renderPage(c.getContext('2d'), p, nb.paper);
    out.append(Object.assign(document.createElement('img'), { src: c.toDataURL('image/jpeg', 0.9) }));
  }
  const old = document.title;
  document.title = nb.name; // becomes the suggested PDF file name
  if (window.webkit?.messageHandlers?.print) window.webkit.messageHandlers.print.postMessage(nb.name); // native iPad app
  else window.print();
  document.title = old;
};

// ---------- PDFs (lecture slides, worksheets) and pictures ----------
async function pdfPages(file) {
  const status = $('#status');
  try {
    status.textContent = 'Loading PDF reader…';
    // shortcut: pdf.js comes from a CDN, so the first import needs internet; vendor it if offline import matters.
    const pdfjs = await import(PDFJS + 'pdf.min.mjs');
    pdfjs.GlobalWorkerOptions.workerSrc = PDFJS + 'pdf.worker.min.mjs';
    const doc = await pdfjs.getDocument({ data: await file.arrayBuffer() }).promise;
    const pages = [];
    for (let i = 1; i <= doc.numPages; i++) {
      status.textContent = `Importing page ${i} of ${doc.numPages}…`;
      const pg = await doc.getPage(i);
      const vp = pg.getViewport({ scale: 1600 / pg.getViewport({ scale: 1 }).width });
      const c = document.createElement('canvas');
      c.width = vp.width; c.height = vp.height;
      await pg.render({ canvasContext: c.getContext('2d'), viewport: vp }).promise;
      pages.push({ h: Math.round(W * vp.height / vp.width), bg: c.toDataURL('image/jpeg', 0.85), strokes: [] });
    }
    return pages;
  } finally {
    status.textContent = '';
  }
}
const pickedFile = e => { const f = e.target.files[0]; e.target.value = ''; return f; };
$('#pdfIn').onchange = async e => {
  const file = pickedFile(e);
  if (!file) return;
  try {
    const n = newNotebook(file.name.replace(/\.pdf$/i, ''), await pdfPages(file));
    await store.put(n);
    openNotebook(n);
  } catch (err) {
    alert('Could not import that PDF: ' + err.message);
  }
};
$('#addPdfIn').onchange = async e => {
  const file = pickedFile(e), target = nb;
  if (!file) return;
  try {
    const pages = await pdfPages(file);
    const at = nb === target ? pageIdx + 1 : target.pages.length; // the user may have left the notebook meanwhile
    target.pages.splice(at, 0, ...pages);
    target.updated = Date.now();
    await store.put(target);
    if (nb === target) goPage(at);
  } catch (err) {
    alert('Could not add that PDF: ' + err.message);
  }
};

// Pictures are page items ({ tool: 'image', src, x, y, w, h }) kept with the strokes, so undo,
// redo, saving and export already handle them. A new picture can be dragged and resized
// until "Place" is tapped.
// shortcut: a placed picture can't be moved again (only undone), add selection if users ask.
let placing = null, drag = null;
const place = $('#place');
async function shrinkImage(file) { // longest side at most 1600 px keeps notebooks small
  const img = new Image(), url = URL.createObjectURL(file);
  try { img.src = url; await img.decode(); } finally { URL.revokeObjectURL(url); }
  const k = Math.min(1, 1600 / Math.max(img.naturalWidth, img.naturalHeight));
  const c = document.createElement('canvas');
  c.width = Math.max(1, Math.round(img.naturalWidth * k));
  c.height = Math.max(1, Math.round(img.naturalHeight * k));
  c.getContext('2d').drawImage(img, 0, 0, c.width, c.height);
  return { src: c.toDataURL(file.type === 'image/png' ? 'image/png' : 'image/jpeg', 0.85), ratio: c.height / c.width };
}
function showPlace() {
  const k = pageEl.clientWidth / W;
  Object.assign(place.style, { left: placing.x * k + 'px', top: placing.y * k + 'px', width: placing.w * k + 'px', height: placing.h * k + 'px' });
}
function endPlacing() { placing = drag = null; place.hidden = true; }
$('#imageIn').onchange = async e => {
  const file = pickedFile(e);
  if (!file) return;
  try {
    const { src, ratio } = await shrinkImage(file);
    const h = pageH(page()), sr = $('#scroller').getBoundingClientRect(), pr = pageEl.getBoundingClientRect();
    let w = W * 0.5;
    if (w * ratio > h * 0.6) w = h * 0.6 / ratio;
    const cy = ((sr.top + sr.bottom) / 2 - pr.top) / pr.height * h; // middle of what's on screen
    placing = { tool: 'image', src, w, h: w * ratio, x: (W - w) / 2, y: Math.max(0, Math.min(h - w * ratio, cy - w * ratio / 2)) };
    place.querySelector('img').src = src;
    place.hidden = false;
    showPlace();
  } catch (err) {
    alert('Could not add that image: ' + err.message);
  }
};
place.addEventListener('pointerdown', e => {
  if (e.target.closest('button')) return;
  e.preventDefault();
  place.setPointerCapture(e.pointerId);
  drag = { id: e.pointerId, resize: e.target.classList.contains('handle'), x: e.clientX, y: e.clientY, start: { ...placing } };
});
place.addEventListener('pointermove', e => {
  if (drag?.id !== e.pointerId) return;
  const k = W / pageEl.clientWidth, dx = (e.clientX - drag.x) * k, dy = (e.clientY - drag.y) * k, o = drag.start;
  if (drag.resize) {
    placing.w = Math.max(60, o.w + dx);
    placing.h = placing.w * o.h / o.w;
  } else {
    placing.x = o.x + dx;
    placing.y = o.y + dy;
  }
  showPlace();
});
for (const type of ['pointerup', 'pointercancel']) place.addEventListener(type, () => { drag = null; });
$('#placeOk').onclick = () => {
  const { src, x, y, w, h } = placing, r = v => Math.round(v * 10) / 10;
  snapshot();
  page().strokes.push({ tool: 'image', src, x: r(x), y: r(y), w: r(w), h: r(h) });
  endPlacing();
  render();
  scheduleSave();
};
$('#placeCancel').onclick = endPlacing;

// ---------- backup / restore (all notebooks as one JSON file) ----------
$('#backup').onclick = async () => {
  const blob = new Blob([JSON.stringify(await store.all())], { type: 'application/json' });
  const a = Object.assign(document.createElement('a'), {
    href: URL.createObjectURL(blob),
    download: `opennotes-backup-${new Date().toISOString().slice(0, 10)}.json`,
  });
  a.click();
  setTimeout(() => URL.revokeObjectURL(a.href), 10000);
};
const validNotebook = n => n && typeof n.id === 'string' && typeof n.name === 'string' && Array.isArray(n.pages) &&
  n.pages.every(p => p && Array.isArray(p.strokes) && (p.bg === undefined || isDataImage(p.bg)) &&
    p.strokes.every(s => s && (s.tool !== 'image' || isDataImage(s.src))));
const isDataImage = v => typeof v === 'string' && v.startsWith('data:image/');
$('#restoreIn').onchange = async e => {
  const file = e.target.files[0];
  e.target.value = '';
  if (!file) return;
  try {
    const list = JSON.parse(await file.text());
    if (!Array.isArray(list) || !list.every(validNotebook)) throw new Error('not an OpenNotes backup');
    if (!confirm(`Restore ${list.length} notebook(s)? Notebooks with the same id will be replaced.`)) return;
    for (const n of list) await store.put({ paper: 'lined', updated: Date.now(), ...n });
    showLibrary();
  } catch (err) {
    alert('Could not restore: ' + err.message);
  }
};

if ('serviceWorker' in navigator) navigator.serviceWorker.register('sw.js');
showLibrary();
