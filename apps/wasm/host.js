(async () => {
const PANEL_WIDTH = 360;
const MAX_PIXELS = 700000;               // of the scene, to keep fast screens affordable
const scene = document.querySelector('#scene canvas');
const panel = document.querySelector('#panel canvas');
const status = document.querySelector('#status');
const contexts = {scene:scene.getContext('2d', {alpha:false}), panel:panel.getContext('2d', {alpha:false})};
const test = location.search === '?test';
let worker, started = false, busy = true, rooms = 2, settle = 12;
let points = [], inputs = [], remove = false, restore = null;
let pointer = {x:-1, y:-1, flags:0};

function problem(message) {
  if (started) {
    worker.terminate();
    say('The simulator stopped because of an internal error. Reload the page to start again. ' + message, true);
    return;
  }
  worker?.terminate();
  status.hidden = false;
  status.textContent = 'The simulator could not start. It needs a recent browser with WebAssembly garbage collection. ' + message;
}

const load = globalThis.roomFlowAsset ?? (async name => {
  const response = await fetch('./' + name);
  if (!response.ok) throw Error(name + ' ' + response.status);
  return response.arrayBuffer();
});

function geometry() {
  const portrait = innerHeight > innerWidth;
  document.body.classList.toggle('portrait', portrait);
  if (portrait) {
    const wanted = rooms*(0.6*(innerWidth - 16) + 32);
    document.querySelector('#scene').style.height = Math.round(Math.min(wanted, 0.62*innerHeight)) + 'px';
  } else {
    document.querySelector('#scene').style.height = '';
  }
  const a = scene.parentElement.getBoundingClientRect(), b = panel.parentElement.getBoundingClientRect();
  const dpr = Math.min(devicePixelRatio || 1, 2);
  const w = Math.max(200, Math.floor(a.width)), h = Math.max(150, Math.floor(a.height));
  const zoom = b.width/PANEL_WIDTH;
  return {
    scene:{w, h, scale:Math.min(dpr, Math.sqrt(MAX_PIXELS/(w*h)))},
    panel:{w:PANEL_WIDTH, h:Math.max(120, Math.floor(b.height/zoom)), scale:Math.min(zoom*dpr, 2)}
  };
}

// Ask for the next frame as soon as one arrives, at most 60 times per second,
// so that the worker never waits for the screen.
let sent = 0;
function schedule() {
  if (document.hidden) return setTimeout(schedule, 300);
  const wait = 15 - (performance.now() - sent);
  wait > 0 ? setTimeout(frame, wait) : frame();
}

function frame() {
  if (busy) return;
  busy = true;
  sent = performance.now();
  worker.postMessage({...geometry(), points, inputs, remove, restore, pointer, settle:settle > 0, test});
  if (settle) settle--;
  points = []; inputs = []; remove = false; restore = null;
}

function paint(name, canvas, image) {
  if (canvas.width !== image.width || canvas.height !== image.height) {
    canvas.width = image.width;
    canvas.height = image.height;
  }
  contexts[name].putImageData(image, 0, 0);
}

function receive({data}) {
  if (data.error) return problem(data.error);
  busy = false;
  if (data.ready) return schedule();
  paint('scene', scene, data.scene);
  if (data.panel) paint('panel', panel, data.panel);
  started = true;
  rooms = data.rooms;
  status.hidden = true;
  if (data.restored === false) say('This link does not hold a scene for this simulator.');
  if (data.request === 1) copyLink(data.code);
  if (data.request === 2) openScenes(data.code);
  if (data.request === 3) say('The calculation became unstable, so the air was restarted. This is a bug: please report the scene with Copy link.');
  if (test) {
    globalThis.report = {...data.state, ms:data.ms, steps:data.steps, frames:(globalThis.report?.frames ?? 0) + 1};
  }
  schedule();
}

// Links and saved scenes. The worker turns the setup into a short code. A link
// carries it after the #, which never leaves the browser.
const dialog = document.querySelector('#scenes');
const toast = document.querySelector('#toast');
const form = dialog.querySelector('form'), list = dialog.querySelector('ul');
const nameField = form.elements.name, linkField = dialog.querySelector('#link');
const KEY = 'roomflow-scenes';
// An embedding site may not pass the # on, so there only the code is shared.
const framed = globalThis.top !== globalThis;
let code = '', saved = [], persistent = true, toastTimer;

function say(message, stay=false) {
  (dialog.open ? dialog : document.body).append(toast);   // above an open dialog
  toast.textContent = message;
  toast.hidden = false;
  clearTimeout(toastTimer);
  if (!stay) toastTimer = setTimeout(() => { toast.hidden = true; }, 1500 + 60*message.length);
}
const codeIn = text => text.trim().match(/(?:^|#s=)(-?[0-9a-z]+(?:\.-?[0-9a-z]+)+)$/)?.[1];
const linkFor = code => framed ? '#s=' + code : location.href.split('#')[0] + '#s=' + code;

async function copyLink(newest) {
  code = newest;
  if (!framed) history.replaceState(null, '', '#s=' + code);
  try {
    await navigator.clipboard.writeText(linkFor(code));
    say(framed ? 'Scene code copied. Paste it under My scenes to open it.' : 'Link copied.');
  } catch {
    openScenes(code);
    linkField.value = linkFor(code);
    linkField.focus();
    linkField.select();
  }
}

function readSaved() {
  try {
    const found = JSON.parse(localStorage.getItem(KEY) ?? '[]');
    saved = Array.isArray(found) ? found.filter(s => typeof s?.name === 'string' && typeof s.code === 'string') : [];
  } catch { persistent = false; }
}
function writeSaved() {
  try {
    localStorage.setItem(KEY, JSON.stringify(saved));
  } catch { persistent = false; }
}
function open(newCode) {
  restore = newCode;
  settle = 12;
  dialog.close();
}
function button(text, label, action) {
  const b = document.createElement('button');
  b.type = 'button';
  b.textContent = text;
  b.setAttribute('aria-label', label);
  b.onclick = action;
  return b;
}
function showSaved() {
  dialog.querySelector('#empty').hidden = saved.length > 0;
  dialog.querySelector('#volatile').hidden = persistent;
  list.replaceChildren(...saved.map((s, i) => {
    const row = document.createElement('li');
    const remove = button('Delete', 'Delete ' + s.name, () => {
      readSaved();
      saved = saved.filter(other => other.name !== s.name);
      writeSaved();
      showSaved();
    });
    const load = button(s.name, 'Open ' + s.name, () => open(s.code));
    load.className = 'name';
    row.append(load, remove);
    return row;
  }));
}
function openScenes(newest) {
  code = newest;
  if (persistent) readSaved();
  nameField.value = '';
  linkField.value = '';
  showSaved();
  if (!dialog.open) dialog.showModal();
}
form.onsubmit = e => {
  e.preventDefault();
  const name = nameField.value.trim();
  if (!name) return nameField.focus();
  if (persistent) readSaved();
  const replaced = saved.some(s => s.name === name);
  saved = [{name, code}, ...saved.filter(s => s.name !== name)];
  writeSaved();
  nameField.value = '';
  showSaved();
  say(replaced ? 'Replaced “' + name + '”.' : 'Saved “' + name + '”.');
};
dialog.querySelector('#open').onclick = () => {
  const found = codeIn(linkField.value);
  found ? open(found) : say('Paste a link made with Copy link.');
};
dialog.querySelector('#close').onclick = () => dialog.close();
addEventListener('hashchange', () => {
  const found = codeIn(location.hash);
  if (found) restore = found;
});

// Objects in the scene.
const place = (e, box, w) => {
  const r = box.getBoundingClientRect();
  return [(e.clientX - r.left)*w/r.width, (e.clientY - r.top)*w/r.width];
};
const inScene = e => place(e, scene, Math.floor(scene.parentElement.getBoundingClientRect().width));
let dragging = false;
scene.onpointerdown = e => {
  if (!e.isPrimary || e.button) return;
  scene.setPointerCapture(e.pointerId);
  dragging = true;
  points.push([1, ...inScene(e)]);
  settle = 12;
};
scene.onpointermove = e => {
  if (!dragging || !e.isPrimary) return;
  if (points.at(-1)?.[0] === 2) points.pop();
  points.push([2, ...inScene(e)]);
};
scene.onpointerup = scene.onpointercancel = e => {
  if (!dragging) return;
  dragging = false;
  points.push([3, ...inScene(e)]);
  settle = 12;
};
addEventListener('keydown', e => {
  if (dialog.open) return;
  if (e.key === 'Delete' || e.key === 'Backspace') { remove = true; settle = 12; }
});

// The Strata panel. A vertical swipe scrolls, also when it starts on a slider.
function input(x, y, flags, wheel=0) {
  const previous = inputs.at(-1);
  if (previous && !flags === !previous.flags && !(flags & 2) && !(previous.flags & 2)) {
    previous.x = x; previous.y = y; previous.wheel += wheel;
  } else {
    inputs.push({x, y, flags, wheel});
  }
  pointer = {x, y, flags:flags & 1};
  settle = 12;
}
const inPanel = e => place(e, panel, PANEL_WIDTH);
let touch = null;
function press(x, y) {
  input(x, y, 0);                        // hover first, so that the widget is ready
  input(x, y, 3);
}
panel.onpointerdown = e => {
  if (!e.isPrimary || e.button) return;
  panel.setPointerCapture(e.pointerId);
  const [x, y] = inPanel(e);
  touch = {x, y, lastY:y, mode:e.pointerType === 'touch' ? 'undecided' : 'control'};
  if (touch.mode === 'control') press(x, y);
};
panel.onpointermove = e => {
  if (!e.isPrimary) return;
  const [x, y] = inPanel(e);
  if (!touch) return input(x, y, 0);
  if (touch.mode === 'undecided' && Math.hypot(x - touch.x, y - touch.y) > 6) {
    touch.mode = Math.abs(y - touch.y) > Math.abs(x - touch.x) ? 'scroll' : 'control';
    if (touch.mode === 'control') press(touch.x, touch.y);
  }
  if (touch.mode === 'scroll') input(180, 60, 0, (y - touch.lastY)/36);
  if (touch.mode === 'control') input(x, y, 1);
  touch.lastY = y;
};
panel.onpointerup = panel.onpointercancel = e => {
  if (!touch) return;
  const [x, y] = inPanel(e);
  if (touch.mode === 'undecided' && e.type === 'pointerup') press(touch.x, touch.y);
  if (touch.mode !== 'scroll') input(x, y, 0);
  if (e.pointerType === 'touch') input(-1, -1, 0);
  touch = null;
};
panel.onpointerleave = () => { if (!touch) input(-1, -1, 0); };
panel.addEventListener('wheel', e => {
  e.preventDefault();
  const pixels = e.deltaMode === 1 ? 36*e.deltaY : e.deltaY;
  input(...inPanel(e), 0, -pixels/36);
}, {passive:false});

try {
  const [wasm, atlas] = await Promise.all([load('app.wasm'), load('atlas.bin')]);
  worker = new Worker(globalThis.roomFlowWorker ?? './worker.js');
  worker.onmessage = receive;
  worker.onerror = e => problem(e.message ?? '');
  restore = codeIn(location.hash) ?? null;
  worker.postMessage({init:{wasm, atlas}}, [wasm, atlas]);
} catch (error) {
  problem(error.message);
}
})();
