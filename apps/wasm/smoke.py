"""Exercise the built site in Chromium: python smoke.py [screenshot folder]"""
import functools, http.server, os, pathlib, re, sys, threading
from playwright.sync_api import sync_playwright

here = pathlib.Path(__file__).parent
TOP = 34                                 # height of the title line
shots = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else None

class Quiet(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *args): pass

server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(Quiet, directory=here / "dist"))
threading.Thread(target=server.serve_forever, daemon=True).start()
url = f"http://127.0.0.1:{server.server_port}/?test"

def shot(page, name):
    if shots: page.screenshot(path=shots / f"{name}.png")

def report(page): return page.evaluate("report")
def settle(page, ms=600): page.wait_for_timeout(ms)

with sync_playwright() as p:
    browser = p.chromium.launch(executable_path=os.environ.get("CHROMIUM"))
    errors = []
    # A phone, with touch.
    context = browser.new_context(viewport={"width": 390, "height": 760}, device_scale_factor=2, has_touch=True, is_mobile=True)
    page = context.new_page()
    page.on("pageerror", lambda e: errors.append(str(e)))
    page.goto(url)
    page.wait_for_function("globalThis.report?.frames > 5", timeout=60000)
    settle(page, 6000)
    r = report(page)
    print("phone", r)
    assert r["time"] > 0.5 and 20 < r["T"][0] < 34
    shot(page, "phone")
    version = re.search(r'^version = "(.+)"$', (here / "../../Project.toml").read_text(), re.M)[1]
    assert page.locator("#version").inner_text() == "v" + version
    assert page.locator("header a").get_attribute("href") == "https://github.com/rmsrosa/RoomFlowApp.jl"
    # Drag the fan of room A one meter to the right.
    box = page.locator("#scene canvas").bounding_box()
    before = r["x"][1]
    room = page.evaluate("""() => { const c = document.querySelector('#scene canvas').getBoundingClientRect(); return [c.width, c.height] }""")
    k = min(room[0] - 16, (room[1]/2 - 32)/0.6)/5
    fan = (box["x"] + (room[0] - 5*k)/2 + before*k, box["y"] + 24 + (room[1]/2 - 32 - 3*k)/2 + 1.5*k)
    page.mouse.move(*fan); page.mouse.down(); page.mouse.move(fan[0] + k/2, fan[1]); page.mouse.move(fan[0] + k, fan[1]); 
    settle(page); page.mouse.up(); settle(page)
    after = report(page)["x"][1]
    print("fan", before, "->", after)
    assert abs(after - before - 1) < 0.25
    shot(page, "phone_selected")
    # Tap Pause in the panel: the clock stops.
    panel = page.locator("#panel canvas").bounding_box()
    z = panel["width"]/360
    page.touchscreen.tap(panel["x"] + 90*z, panel["y"] + 34*z); settle(page)
    t = report(page)["time"]; settle(page)
    assert report(page)["time"] == t, "pause"
    page.touchscreen.tap(panel["x"] + 90*z, panel["y"] + 34*z); settle(page)
    assert report(page)["time"] > t, "play"
    # Delete the selected fan with the button, then with nothing selected.
    n = len(report(page)["x"])
    page.touchscreen.tap(panel["x"] + 290*z, panel["y"] + 78*z); settle(page)
    assert len(report(page)["x"]) == n - 1, "delete"
    context.close()

    page = browser.new_page(viewport={"width": 1280, "height": 800})
    page.on("pageerror", lambda e: errors.append(str(e)))
    page.goto(url)
    page.wait_for_function("globalThis.report?.time > 6", timeout=90000)
    print("desktop", report(page))
    shot(page, "desktop")
    # Nothing is selected, so the add buttons start higher. Add a heater.
    n = len(report(page)["x"])
    page.mouse.click(64, TOP + 162); settle(page)
    shot(page, "desktop_added")
    assert len(report(page)["x"]) == n + 1, "add"
    page.keyboard.press("Delete"); settle(page)
    assert len(report(page)["x"]) == n, "delete key"
    page.mouse.move(180, TOP + 500); page.mouse.wheel(0, 500); settle(page)
    shot(page, "desktop_scrolled")
    page.close()

    # Copy a link, open it elsewhere, and get the same scene.
    context = browser.new_context(viewport={"width": 1280, "height": 1000}, permissions=["clipboard-read", "clipboard-write"])
    def visit(address):
        page = context.new_page()
        page.on("pageerror", lambda e: errors.append(str(e)))
        page.goto(address)
        page.wait_for_function("globalThis.report?.frames > 5", timeout=60000)
        settle(page)
        return page
    page = visit(url)
    original = report(page)["code"]
    page.mouse.click(64, TOP + 162); settle(page)           # add a heater
    page.keyboard.press("Escape"); page.mouse.click(400, TOP + 5); settle(page)
    # The row of saved scenes and links follows the ready-made scenes.
    row = page.locator("#panel canvas").bounding_box()["y"] + 294
    page.mouse.click(250, row); settle(page)
    shot(page, "link")
    link = page.evaluate("navigator.clipboard.readText()")
    print(link)
    changed = report(page)["code"]
    assert changed != original and link.endswith("#s=" + changed)
    other = visit(link)
    assert report(other)["code"] == changed, "link"
    # Save under a name, change the scene through a pasted link, and come back.
    other.mouse.click(90, row); settle(other)
    other.fill("#name", "With <b>heater</b>"); other.keyboard.press("Backspace"); other.keyboard.type(">")
    other.keyboard.press("Enter"); settle(other)
    shot(other, "scenes")
    other.fill("#link", url + "#s=" + original); other.click("#open"); settle(other)
    assert report(other)["code"] == original, "paste"
    other.reload(); other.wait_for_function("globalThis.report?.frames > 5"); settle(other)
    other.evaluate("location.hash = ''"); other.evaluate("location.hash = 's=" + original + "'"); settle(other)
    assert report(other)["code"] == original, "hash"
    other.mouse.click(90, row); settle(other)
    other.click("li .name"); settle(other)
    assert report(other)["code"] == changed, "saved scene"
    other.evaluate("location.hash = 's=1.2.3'"); settle(other)
    assert other.locator("#toast").is_visible() and report(other)["code"] == changed, "bad link"
    other.mouse.click(90, row); settle(other)
    other.click("li button:last-child"); settle(other)
    assert other.locator("li").count() == 0, "delete saved"
    other.click("#close"); settle(other)
    # Hang an air conditioner and divide the room with a wall.
    n = len(report(other)["x"])
    other.mouse.click(270, TOP + 118); settle(other)
    shot(other, "conditioner")
    assert len(report(other)["x"]) == n + 1 and ".7.1." in report(other)["code"], "air conditioner"
    other.mouse.click(400, TOP + 5); settle(other)
    other.mouse.click(168, TOP + 162); settle(other, 3000)
    shot(other, "two_rooms")
    assert len(report(other)["x"]) == n + 2 and ".8.1." in report(other)["code"], "wall"
    # A window on the right wall of a room whose grid is padded.
    parts = changed.split(".")
    parts[14 + 1] = "h2"                               # room A becomes 6.14 m wide
    parts[14 + 4 + 1] = "2"                            # and its window moves to the right
    other.evaluate("location.hash = 's=" + ".".join(parts) + "'"); settle(other, 8000)
    r = report(other)
    assert r["code"].split(".")[15] == "h2" and r["time"] > 1 and 15 < r["T"][0] < 40, "right window"
    context.close()
    assert not errors, errors
    browser.close()
print("ok")
