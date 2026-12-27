// Runs the Julia module. The host asks for one frame at a time, and each frame
// advances the simulation for as long as the time budget allows.
let ex, state;
const BUDGET = 28;                       // milliseconds of simulation per frame
let last = 0, lag = 0, drawnPanel = 0;
let window_ = {wall:0, simulated:0};
const size = {scene:{}, panel:{}};

async function init({wasm, atlas}) {
  const {instance} = await WebAssembly.instantiate(wasm, {
    dart: {stackTraceGetCurrent: () => new Error().stack, print: () => {}, stringFromAsciiBytes: () => ''}
  });
  ex = instance.exports;
  ex.reserve(atlas.byteLength);
  new Uint8Array(ex.memory.buffer).set(new Uint8Array(atlas));
  state = ex.start(atlas.byteLength);
}

function resize(name, slot, {w, h, scale}) {
  const width = Math.round(w*scale), height = Math.round(h*scale);
  const s = size[name];
  if (s.width === width && s.height === height) return;
  Object.assign(s, {w, h, scale, width, height});
  ex.resize(state, slot, width, height);
}

function pixels({width, height}) {
  return new ImageData(new Uint8ClampedArray(ex.memory.buffer, 0, 4*width*height).slice(), width, height);
}

// A setup is a list of integers in Julia and text such as 1.1.-2s here: the
// integers in base 36, joined by dots, all safe in a link.
function save() {
  const n = ex.save(state);
  return Array.from(new Int32Array(ex.memory.buffer, 0, n), x => x.toString(36)).join('.');
}
function restore(code) {
  if (!/^-?[0-9a-z]{1,6}(\.-?[0-9a-z]{1,6}){10,900}$/.test(code)) return false;
  const values = code.split('.').map(x => parseInt(x, 36));
  if (values.some(x => Math.abs(x) > 2147483647)) return false;
  ex.reserve(4*values.length);
  new Int32Array(ex.memory.buffer).set(values);
  return ex.restore(state, values.length) === 1;
}

function simulate() {
  const now = performance.now();
  const elapsed = Math.min(now - last, 100)/1000;
  last = now;
  const rate = ex.rate(state);
  // Time that cannot be recovered is dropped: slow devices run slower.
  lag = Math.min(lag + elapsed*rate, 0.05*Math.max(rate, 1));
  let steps = 0;
  while (lag > 1e-4 && performance.now() - now < BUDGET) {
    const dt = ex.advance(state, lag);
    if (!dt) break;
    lag -= dt;
    window_.simulated += dt;
    steps++;
  }
  window_.wall += elapsed;
  if (window_.wall > 1) {
    ex.measured(state, window_.simulated/window_.wall);
    window_ = {wall:0, simulated:0};
  }
  return steps;
}

onmessage = async ({data}) => {
  try {
    if (data.init) {
      await init(data.init);
      last = performance.now();
      return postMessage({ready:true});
    }
    const start = performance.now();
    resize('scene', 1, data.scene);
    resize('panel', 2, data.panel);
    for (const [phase, x, y] of data.points) ex.point(state, phase, x, y);
    if (data.remove) ex.remove(state);
    const out = {};
    if (data.restore) out.restored = restore(data.restore);
    // Each entry is one frame of the interface: Strata needs press and release apart.
    let panelDrawn = false;
    for (const {x, y, flags, wheel} of data.inputs) {
      ex.panel(state, x, y, flags, wheel, size.panel.h, size.panel.scale);
      panelDrawn = true;
    }
    if (!panelDrawn && (data.settle || start - drawnPanel > 500)) {
      const {x, y, flags} = data.pointer;
      ex.panel(state, x, y, flags, 0, size.panel.h, size.panel.scale);
      panelDrawn = true;
    }
    if (panelDrawn) {
      drawnPanel = start;
      out.panel = pixels(size.panel);
    }
    out.request = ex.request(state);
    if (out.request || data.save) out.code = save();
    const a = performance.now();
    out.steps = simulate();
    const b = performance.now();
    ex.scene(state, size.scene.w, size.scene.h, size.scene.scale);
    out.scene = pixels(size.scene);
    const c = performance.now();
    out.rooms = ex.rooms(state);
    out.ms = {panel:a - start, simulation:b - a, scene:c - b};
    if (data.test) {
      out.state = {time:ex.clock(state), code:save(), T:[ex.temperature(state, 1), ex.temperature(state, 2)],
                   x:Array.from({length:ex.items(state)}, (_, i) => ex.item_x(state, i+1))};
    }
    postMessage(out, [out.scene.data.buffer, ...(out.panel ? [out.panel.data.buffer] : [])]);
  } catch (error) {
    postMessage({error:String(error)});
  }
};
