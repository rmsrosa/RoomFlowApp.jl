// node parity.mjs: fixed steps outside the browser. Compare with parity.jl.
import fs from 'node:fs';
const {instance:{exports:ex}} = await WebAssembly.instantiate(fs.readFileSync(new URL('dist/app.wasm', import.meta.url)),
  {dart:{stackTraceGetCurrent:() => new Error().stack, print() {}, stringFromAsciiBytes:() => ''}});
const atlas = fs.readFileSync(new URL('dist/atlas.bin', import.meta.url));
ex.reserve(atlas.length);
new Uint8Array(ex.memory.buffer).set(atlas);
const b = ex.start(atlas.length);
const start = performance.now();
let n = 0;
while (ex.clock(b) < 5) { ex.advance(b, 0.02); n++; }
console.error(`${n} steps of two rooms, ${((performance.now()-start)/n).toFixed(2)} ms each`);
console.log(ex.clock(b), ex.temperature(b, 1), ex.temperature(b, 2));
