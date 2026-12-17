"""Optional browser smoke test. Run after zig build web with Playwright installed."""
from pathlib import Path
from shutil import which
from playwright.sync_api import sync_playwright


def check(browser):
    page = browser.new_page(viewport={"width": 1320, "height": 810})
    errors = []
    page.on("pageerror", lambda exc: errors.append(str(exc)))
    page.set_default_timeout(10000)
    page.set_content(Path("zig-out/web/ant-simulator.html").read_text(encoding="utf-8"))
    page.wait_for_function("clock >= 1320")
    page.click("#pause")
    # Zoom out, rotate and resize at the camera limit on both views.
    for tab in ("#top", "#cut"):
        page.click(tab)
        for _ in range(6):
            page.click("#out")
        page.wait_for_function("zoom === 0.1")
        assert page.is_disabled("#out") and page.inner_text("#fit") == "10%"
        page.set_viewport_size({"width": 900, "height": 660})
        page.wait_for_function("worldW===900 && Math.abs(panX-405)<.1")
        if tab == "#cut":
            page.click("#right")
            page.click("#zero")
        else:
            page.click('[data-tool="0"]')
            before = page.evaluate("stats[3]")
            page.locator("#scene").click(position={"x": 110, "y": 220})
            assert page.evaluate("stats[3]") == before
            page.click('[data-tool="4"]')
        page.set_viewport_size({"width": 1320, "height": 810})
        page.click("#fit")
        page.wait_for_function("zoom===1 && panX===0 && panY===0")
    page.keyboard.press("-")
    assert page.evaluate("zoom < 1")
    page.keyboard.press("Home")
    page.click("#labels")
    page.click("#right")
    page.wait_for_function("angle === 15 && !positionsDirty")
    page.click("#zero")
    page.click("#labels")
    page.click("#in")
    page.wait_for_function("zoom > 1")
    page.mouse.move(520, 440)
    page.mouse.down()
    page.mouse.move(605, 493, steps=6)
    page.mouse.up()
    assert page.evaluate("panX > -worldW/4")
    page.click("#fit")
    page.wait_for_function("zoom === 1 && !positionsDirty")
    # Pick a visible ant inside a passage.
    x, y = page.evaluate("""() => {
      for(let i=0;i<current.length;i+=4)
        if(current[i+1]>7) return [hit[i/2], hit[i/2+1]];
    }""")
    page.locator("#scene").click(position={"x": x, "y": y})
    page.wait_for_selector("#tracker")
    assert "Fatigue" in page.inner_text("#condition")
    selected = page.evaluate("trackedKey.toString()")
    page.click("#in")
    page.click("#step")
    assert page.evaluate("tracked >= 0")
    assert page.evaluate("trackedKey.toString()") == selected
    page.click("#release")
    page.click("#top")
    page.click("#labels")
    page.click("#in")
    page.click('[data-tool="0"]')
    initial = page.evaluate("stats[3]")
    page.locator("#scene").click(position={"x": 660, "y": 375})
    assert page.evaluate("stats[3]") > initial
    page.click("#options")
    with page.expect_download() as transfer:
        page.click("#save")
    snapshot = transfer.value.path()
    saved = page.evaluate("[clock,stats[3]]")

    def restart(n, layers):
        page.fill("#population", str(n))
        page.locator("#layers").evaluate("""(el,value)=>{
            el.value=value;el.dispatchEvent(new Event("input"))
        }""", layers)
        page.click("#new button")
        page.click("#pause")
        assert page.evaluate("[stats[0],stats[16]]") == [n, layers]

    restart(0, 1)
    assert page.evaluate("layout.length") == 1
    page.evaluate("() => { for(let i=0;i<820;i++)check(engine.step());read(true); }")
    assert page.evaluate("stats[0] >= 6 && stats[17] > 11")
    page.click("#options")
    page.set_input_files("#file", snapshot)
    page.wait_for_selector("#panel", state="hidden")
    assert page.evaluate("[clock,stats[3]]") == saved
    for n, layers in ((3000, 11), (5000, 41)):
        page.click("#options")
        restart(n, layers)
        page.evaluate("() => { for(let i=0;i<600;i++)check(engine.step());read(true); }")
        assert page.evaluate("layout.some(n=>n[2]!==0)")
        page.click("#right")
        page.click("#options")
        page.press("#slice", "Home")
        page.click("#close")
        assert page.evaluate("depth === 1")
        page.click("#options")
        page.press("#slice", "End")
        page.click("#close")
        page.click("#pause")
        start = page.evaluate("clock")
        page.wait_for_function("start=>clock>=start+12", arg=start)
        page.click("#pause")
        print(n, "initial workers,", layers, "layers,", page.evaluate("clock"), "ticks")
    page.set_viewport_size({"width": 390, "height": 824})
    page.click("#top")
    page.click("#cut")
    page.click("#options")
    page.click("#close")
    assert page.evaluate("document.documentElement.scrollWidth <= innerWidth")
    assert not errors, errors


if __name__ == "__main__":
    with sync_playwright() as p:
        browser = p.chromium.launch(executable_path=which("chromium"))
        check(browser)
        browser.close()
