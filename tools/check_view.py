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
    assert page.evaluate("[gridW,gridH]")==[288,180]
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
    # A growing nest must fit below the surface even after rotation.
    page.evaluate("() => {while(clock<7500){check(engine.step());clock++}read(true)}")
    assert page.evaluate("stats[11]>31 && stats[12]===124")
    assert page.evaluate("stats[13]>0 && stats[33]>0")
    assert page.evaluate("rooms.filter(r=>r.peer).length===2*stats[13]")
    assert page.evaluate("rooms.every(r=>!r.peer || rooms[r.peer].peer===r.id)")
    page.click("#right")
    assert page.evaluate("rooms.every(r=>r.y+r.ry<worldH)")
    page.click("#options")
    assert page.input_value("#moisture") == "45"
    assert page.input_value("#compaction") == "60"
    page.press("#moisture","End")
    page.press("#compaction","Home")
    page.click("#close")
    page.evaluate("() => {for(let i=0;i<600;i++)check(engine.step());read(true)}")
    assert page.evaluate("stats[34]>0 && stats[35]>0 && stats[35]===debris.filter(Boolean).length")
    assert page.evaluate("stats[38] > 0 && stats[38] === pools.reduce((a,b)=>a+b,0)")
    assert page.evaluate("stats[39] > 0 && stats[41] > 0 && stats[42] === 1")
    assert page.evaluate("stats[17]+stats[34]===stats[5]+stats[19]+stats[31]+stats[35]")
    page.click("#options")
    assert "Collapses" in page.inner_text("#observations")
    assert "Water in tunnels" in page.inner_text("#observations")
    page.click("#close")
    # Use an empty meadow to avoid protected moving ants under the brush.
    page.evaluate("() => {start(7n,0,0);pause(true)}")
    page.click("#top")
    page.click("#labels")
    page.click("#in")
    # Fast strokes should stay connected, without panning or resampling
    # the meadow. Use the same diagonal in reverse to erase.
    def stroke(x1,y1,x2,y2):
        bounds=page.locator("#scene").bounding_box()
        def go(x,y):
            dx,dy=page.evaluate("""([x,y])=>[
                panX+zoom*(board.x+(x+.5)*board.s),
                panY+zoom*(board.y+(y+.5)*board.s)
            ]""",[x,y])
            page.mouse.move(bounds["x"]+dx,bounds["y"]+dy)
        go(x1,y1)
        page.mouse.down()
        go(x2,y2)
        page.mouse.up()

    for zoom in (1.5,1,0.67):
        page.evaluate("x=>magnify(x)",zoom)
        page.click('[data-tool="1"]')
        page.evaluate("""() => {window.beforeWall = {x:panX,y:panY,
            layer:base.toDataURL(),poses:previous}}""")
        stroke(128,72,145,78)
        assert page.evaluate("terrain.filter(t=>t===1).length===24")
        page.click('[data-tool="2"]')
        stroke(145,78,128,72)
        assert page.evaluate("!terrain.includes(1)")
        assert page.evaluate("""beforeWall.x===panX && beforeWall.y===panY &&
            beforeWall.poses===previous && beforeWall.layer===base.toDataURL()""")
    page.evaluate("magnify(20)")
    assert page.evaluate("zoom===18")
    page.evaluate("magnify(1.5)")
    page.click('[data-tool="0"]')
    initial = page.evaluate("stats[3]")
    page.locator("#scene").click(position={"x": 660, "y": 375})
    assert page.evaluate("stats[3]") > initial
    page.click("#options")
    assert page.input_value("#decay") == "1.00"
    assert page.get_attribute("#decay", "type") == "number"
    for invalid in ("", "0", "0.001", "20.01"):
        page.fill("#decay", invalid)
        page.press("#decay", "Enter")
        assert page.evaluate("stats[6]===100")
    page.fill("#decay", "0.37")
    page.press("#decay", "Enter")
    assert page.evaluate("stats[6]===37")
    page.click("#close")
    page.click("#options")
    assert page.input_value("#decay") == "0.37"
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

    page.fill("#decay", "2.5")
    restart(0, 1)
    assert page.evaluate("stats[6]===250")
    assert page.evaluate("layout.length") == 1
    page.evaluate("() => { for(let i=0;i<820;i++)check(engine.step());read(true); }")
    assert page.evaluate("stats[0] >= 6 && stats[17] > 11")
    page.click("#inspect")
    assert page.is_visible("#family")
    assert "Queen" in page.inner_text("#queenState")
    assert page.evaluate("family[7] > 0 && family[17] >= 6")
    assert page.evaluate("current.some((flag,i)=>i%4===3 && (flag&512))")
    page.click("#options")
    page.press("#temperature", "End")
    page.press("#humidity", "Home")
    page.click("#close")
    assert page.evaluate("[family[4],family[5]]") == [38, 35]
    page.evaluate("() => { for(let i=0;i<310;i++)check(engine.step());read(true); }")
    assert "Died of heat" in page.inner_text("#queenState")
    page.click("#dismiss")
    page.click("#options")
    page.set_input_files("#file", snapshot)
    page.wait_for_selector("#panel", state="hidden")
    assert page.evaluate("[clock,stats[3]]") == saved
    assert page.evaluate("stats[6]===37")
    assert page.evaluate("[family[4],family[5]]") == [25, 80]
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
