"""Pack dist/ into one HTML file that needs no server: python bundle.py output.html"""
import base64, gzip, pathlib, sys

dist = pathlib.Path(__file__).parent / "dist"
page = (dist / "index.html").read_text()
pack = lambda name: base64.b64encode(gzip.compress((dist / name).read_bytes(), 9)).decode()
loader = """<script>
const roomFlowData = {'app.wasm':'%s', 'atlas.bin':'%s'};
globalThis.roomFlowAsset = async name => {
  const bytes = Uint8Array.from(atob(roomFlowData[name]), c => c.charCodeAt(0));
  return new Response(new Blob([bytes]).stream().pipeThrough(new DecompressionStream('gzip'))).arrayBuffer();
};
globalThis.roomFlowWorker = URL.createObjectURL(new Blob([%r], {type:'text/javascript'}));
</script>
<script>
%s
</script>""" % (pack("app.wasm"), pack("atlas.bin"), (dist / "worker.js").read_text(), (dist / "host.js").read_text())
marker = '<script src="./host.js"></script>'
assert marker in page
pathlib.Path(sys.argv[1]).write_text(page.replace(marker, loader))
