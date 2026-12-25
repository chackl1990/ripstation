"""Run against an isolated copy in simulation mode. Requires Playwright and Chromium."""
import json
import os
import re
import shutil
import socket
import subprocess
import tempfile
import time
from pathlib import Path
from playwright.sync_api import sync_playwright, expect


def assert_drive_rows(page, expected):
    grid = page.locator("#drives")
    expect(grid.locator(".drive")).to_have_count(sum(expected))
    bounds = grid.evaluate("""grid => [grid, ...grid.children].map(element => {
        const {left, right, top, width} = element.getBoundingClientRect()
        return {left, right, top, width}
    })""")
    container, *cards = bounds
    rows = {}
    for card in cards:
        rows.setdefault(card["top"], []).append(card)
    assert [len(row) for row in rows.values()] == expected, (expected, rows)
    for row in rows.values():
        assert abs(row[0]["left"] - container["left"]) < 1
        assert abs(row[-1]["right"] - container["right"]) < 1
        assert all(abs(card["width"] - row[0]["width"]) < 1 for card in row)


def check_system(page):
    expect(page.locator("nav a")).to_have_count(4)
    page.locator('nav a[href="#settings"]').click()
    page.locator("input[name=name]").fill("Unsaved station")
    page.locator('[data-tab=system]').click()
    versions = page.locator("#system-versions")
    output = page.locator("#ruby-console")
    follow = page.get_by_role("checkbox", name="Auto-scroll")
    expect(versions).to_contain_text("Puma 8.2.0")
    expect(versions).to_contain_text("Installer Ruby")
    expect(versions).not_to_contain_text("Unknown")
    expect(page.locator("#ruby-path")).to_contain_text("ruby")
    expect(output).to_have_attribute("readonly", "")
    expect(follow).to_be_checked()
    assert "[stderr] RipStation" in output.input_value()

    sample = page.request.get(f"http://127.0.0.1:{port}/api/system").json()
    sample.update(installed="a"*40, started="2026-01-02T10:11:12Z",
                  windows={"name":"Windows 11 Pro", "release":"25H2", "build":"26200.123"})
    sample["encoders"] = {
        "CPU": dict(h264_half=True, h264_full=True, h265_half=True, h265_full=True),
        "Intel QSV": dict(h264_half=True, h265_full="Driver <example> unavailable"),
        "NVIDIA NVENC": {}, "AMD AMF": {}
    }
    requests = []

    def console_update(route):
        requests.append(time.monotonic())
        lines = [f"[stdout] Message {n} <text>" for n in range(110+len(requests))]
        sample["console"] = dict(cursor=str(len(requests)), first=0, text="\n".join(lines))
        route.fulfill(json=sample)

    page.route("**/api/system*", console_update)
    expect(versions).to_contain_text("Build 26200.123")
    expect(versions).to_contain_text("main · aaaaaaaa")
    matrix = page.locator("#encoder-matrix")
    expect(matrix.locator("tbody tr")).to_have_count(4)
    expect(matrix.locator(".green")).to_have_count(5)
    expect(matrix.locator(".amber")).to_have_count(1)
    matrix.locator("summary").click()
    expect(matrix).to_contain_text("Driver <example> unavailable")
    assert output.evaluate("o => o.scrollTop > 0 && o.scrollHeight-o.clientHeight-o.scrollTop < 2")
    follow.uncheck()
    output.evaluate("o => {o.setSelectionRange(10,17); o.scrollTop = 42}")
    expect(output).to_have_value(re.compile(r"Message 111 "))
    assert output.evaluate("o => [o.scrollTop,o.selectionStart,o.selectionEnd]") == [42,10,17]
    assert requests[1] - requests[0] >= 1.5
    follow.check()
    assert output.evaluate("o => o.scrollTop > 42 && o.scrollHeight-o.clientHeight-o.scrollTop < 2")
    for width in [1280, 1151, 960, 621, 498, 390, 320, 1280]:
        page.set_viewport_size({"width":width, "height":900})
        assert page.locator(".brand span").evaluate("el => el.scrollWidth <= el.clientWidth"), width
        assert page.evaluate("document.body.scrollWidth <= innerWidth"), width
    page.unroute("**/api/system*", console_update)
    page.locator('[data-tab=general]').click()
    expect(page.locator("input[name=name]")).to_have_value("Unsaved station")
    expect(page.locator("#ruby-console")).to_have_count(0)
    page.goto(f"http://127.0.0.1:{port}/#system")
    expect(versions).to_contain_text("Puma 8.2.0")
    expect(page.locator("[data-tab=system]")).to_have_class("tab active")
    page.locator('nav a[href="#dashboard"]').click()
    expect(page.locator("#ruby-console")).to_have_count(0)


def smoke(page):
    errors = []
    # LAN HTTP has getRandomValues, but no secure-context SubtleCrypto.
    page.add_init_script("Object.defineProperty(crypto,'subtle',{value:undefined})")
    secrets = []
    page.on("request", lambda r: secrets.append(r.post_data) if r.method == "POST" and
            r.url.endswith(("/api/setup", "/api/login", "/api/smb/connect")) else None)
    page.on("pageerror", lambda exc: errors.append(str(exc)))
    page.set_default_timeout(8000)
    page.goto(f"http://127.0.0.1:{port}/")
    expect(page.locator("h1")).to_have_text("Set admin password")
    expect(page.get_by_role("checkbox", name="Stay signed in")).not_to_be_checked()
    page.get_by_label("Admin password").fill("Test station admin")
    page.get_by_label("Confirm password").fill("not matching")
    page.get_by_role("button", name="Set password and sign in").click()
    expect(page.locator("#error")).to_contain_text("do not match")
    page.get_by_label("Confirm password").fill("Test station admin")
    page.get_by_role("button", name="Set password and sign in").click()
    expect(page.locator(".drive")).to_have_count(3)
    version = (root / "VERSION").read_text().strip()
    expect(page.locator("#version")).to_have_text(f"RipStation {version} · ALFA")
    expect(page.locator("#release-stage")).to_have_text("ALFA")
    expect(page.locator(".drive .running")).to_have_count(2)
    expect(page.locator("[data-processes]")).to_be_empty()
    cpu = page.locator("#cpu-usage strong")
    ram = page.locator("#ram-usage strong")
    expect(cpu).to_have_text("28%")
    expect(ram).to_have_text("38%")
    expect(page.locator(".gpu-usage strong")).to_have_text(["62%", "7%"])
    expect(page.locator(".gpu-usage").first).to_have_attribute("title", re.compile("Intel UHD"))
    expect(page.locator("#ram-usage")).to_have_attribute("title", "Simulation · 6.0 of 16.0 GiB RAM in use")
    def meter_rows():
        return page.locator(".usage-meter").evaluate_all("""meters => {
            const rows = new Map()
            for (const meter of meters) {
                rows.set(meter.offsetTop, (rows.get(meter.offsetTop) || 0) + 1)
            }
            return Array.from(rows.values())
        }""")

    for width in [1400, 1240, 1221, 1051, 960, 820, 781, 700, 620, 390, 320]:
        page.set_viewport_size({"width":width, "height":900})
        rows = meter_rows()
        assert rows in ([4], [2, 2]), (width, rows)
        if width == 1400:
            assert rows == [4]
        if width == 320:
            assert rows == [2, 2]
        expect(page.locator("#release-stage")).to_be_visible()
        expect(cpu).to_be_visible()
        expect(ram).to_be_visible()
        assert page.locator(".brand span").evaluate("el => el.scrollWidth <= el.clientWidth"), width
        assert page.evaluate("document.body.scrollWidth <= innerWidth"), width
    page.set_viewport_size({"width":1280, "height":850})

    # A fast update or failure must not disturb the main dashboard connection.
    page.route("**/api/usage", lambda route: route.fulfill(json={"cpu_percent":0, "ram_percent":100,
                "gpus":[{"name":"Card <1>", "percent":0}]}))
    expect(cpu).to_have_text("0%")
    expect(ram).to_have_text("100%")
    expect(page.locator(".gpu-usage strong")).to_have_text("0%")
    expect(page.locator(".gpu-usage span")).to_have_text("GPU")
    for width in [320, 781, 1221, 1400]:
        page.set_viewport_size({"width":width, "height":900})
        assert meter_rows() == [3], width
        sizes = page.locator(".usage-meter").evaluate_all("meters => meters.map(m => m.offsetWidth)")
        assert max(sizes) - min(sizes) <= 1, (width, sizes)
        assert page.evaluate("document.body.scrollWidth <= innerWidth"), width
    page.set_viewport_size({"width":1280, "height":850})
    page.unroute("**/api/usage")
    page.route("**/api/usage", lambda route: route.abort())
    expect(cpu).to_have_text("—")
    expect(ram).to_have_text("—")
    expect(page.locator(".gpu-usage strong")).to_have_text("—")
    expect(page.locator("#connection")).to_have_text("Online")
    page.unroute("**/api/usage")
    expect(cpu).to_have_text("28%")
    check_system(page)

    def click(text):
        page.get_by_role("button", name=text, exact=True).first.click()

    for drive, kind, start, title, filename in [
        ("X", "movie", "Sample Film", "Film: Abend (2024)", "Film - Abend (2024).iso"),
        ("Y", "album", "Sample Album", "Licht: Über <uns>", "Licht - Über uns"),
    ]:
        card = page.locator(f'[data-drive="{drive}"]')
        edit = card.get_by_role("button", name=f"Edit {kind} title on drive {drive}")
        edit.click()
        expect(page.locator("#output-name")).to_have_value(start)
        page.locator("#output-name").fill(title)
        expect(page.locator("#name-preview")).to_have_text(filename)
        click("Save title")
        expect(card.locator("h3")).to_have_text(title)
        edit.click()
        expect(page.locator("#output-name")).to_have_value(title)
        page.keyboard.press("Escape")
    # Keep the real search request and selection logic. Only the artwork
    # identifiers and local preview responses are simulated for this test.
    preview = page.locator(".brand").screenshot()

    def posters(route):
        hits = route.fetch().json()
        hits[0]["poster"] = "MV5test@@"
        hits[1]["poster"] = "missing"
        route.fulfill(json=hits)

    def artwork(route):
        if route.request.url.endswith("/missing"):
            route.fulfill(status=404, body="")
        else:
            route.fulfill(content_type="image/png", body=preview)

    page.route("**/api/movie-search", posters)
    page.route("**/api/artwork/**", artwork)
    click("Change movie")
    page.get_by_label("Movie title on IMDb").fill("Sample Film")
    click("Search IMDb")
    expect(page.locator("#movie-results h3")).to_have_text(["Sample Film (1998)", "Sample Film (2024)"])
    expect(page.locator('[data-drive="X"] h3')).to_have_text("Sample Film (1998)")
    expect(page.locator("#movie-results .chosen [data-movie]")).to_have_text("Selected")
    expect(page.locator("#movie-results .poster img.loaded")).to_have_count(1)
    expect(page.locator("#movie-results .poster").last.locator("img")).to_have_count(0)
    for width in [320, 390, 1280]:
        page.set_viewport_size({"width":width, "height":900})
        assert page.locator("#modal").evaluate("el=>el.scrollWidth <= el.clientWidth + 1")
        assert page.locator("#movie-results").evaluate("el=>el.scrollWidth <= el.clientWidth + 1")
    page.locator("#movie-results [data-movie]").nth(1).click()
    expect(page.locator('[data-drive="X"] h3')).to_have_text("Sample Film (2024)")
    click("Change movie")
    expect(page.locator("#movie-results .chosen h3")).to_have_text("Sample Film (2024)")
    click("Edit title")
    expect(page.locator("#output-name")).to_have_value("Sample Film (2024)")
    page.keyboard.press("Escape")
    click("Rename")
    page.locator("#output-name").fill(r"..\other")
    expect(page.locator("#name-preview")).to_contain_text("without a path")
    expect(page.locator("#rename-form [type=submit]")).to_be_disabled()
    page.locator("#output-name").fill('Example Film: Chapter Two (2024) - IMDb')
    expect(page.locator("#name-preview")).to_have_text("Example Film - Chapter Two (2024).iso")
    expect(page.locator("#imdb-search")).to_have_attribute("href", "https://www.imdb.com/find/?s=tt&q=Example%20Film%3A%20Chapter%20Two%20(2024)")
    click("Save name")
    expect(page.locator('[data-drive="X"] h3')).to_have_text("Example Film - Chapter Two (2024).iso")
    page.locator('[data-drive="Y"] [data-action="rename"]').click()
    expect(page.locator("#imdb-search")).to_have_count(0)
    page.locator("#output-name").fill('Example Artist: Über Nacht?')
    expect(page.locator("#name-preview")).to_have_text("Example Artist - Über Nacht")
    click("Save name")
    expect(page.locator('[data-drive="Y"] h3')).to_have_text("Licht: Über <uns>")
    page.locator('[data-drive="Y"] .drive-controls [data-action="rename"]').click()
    expect(page.locator("#output-name")).to_have_value("Example Artist - Über Nacht")
    page.keyboard.press("Escape")
    click("Pause queue")
    click("Insert")
    page.locator("#discKind").select_option("dvd")
    click("Insert disc")
    expect(page.locator('[data-drive="Z"] .tag')).to_have_text("Queued")
    click("Resume queue")
    expect(page.locator('[data-drive="Z"] .tag')).to_have_text("Ripping")
    page.locator('[data-drive="Z"] [data-action="cancel"]').click()
    click("Confirm")
    expect(page.locator('[data-drive="Z"] .tag')).to_have_text("Cancelled")
    click("Retry")
    expect(page.locator('[data-drive="Z"] .tag')).to_have_text("Ripping")
    click("Details")
    click("Drive events")
    expect(page.locator("#letter")).to_have_value("X")
    expect(page.locator(".event .tag").first).to_have_text("Drive X")
    page.set_viewport_size({"width":320,"height":800})
    assert page.locator(".record-tabs").evaluate("el => el.scrollWidth <= el.clientWidth")
    page.set_viewport_size({"width":1280,"height":900})
    click("Drive text log")
    expect(page.locator("#job-text")).to_have_value(re.compile("Drive X:"))
    with page.expect_download() as save:
        page.locator("#modal [download]").click()
    assert save.value.suggested_filename == "RipStation-X.txt"
    assert "Drive X:" in save.value.path().read_text()
    page.keyboard.press("Escape")
    page.locator('.record-tabs a[href="#history"]').click()
    expect(page.locator(".job .tag").first).to_have_text("Cancelled")
    page.locator('.job [data-action="job-log"]').first.click()
    expect(page.locator("#job-text")).to_have_value(re.compile("cancelled"))
    page.keyboard.press("Escape")
    page.locator("#query").fill("no-such-job")
    expect(page.locator(".empty-state")).to_have_text("No matching records")
    page.locator('a[href="#settings"]').click()
    installs = []
    def updates(route):
        packages = [dict(tag=v, ref=v, token=v+'-test', source="custom", older=i==1, digest="f"*64,
                         url="https://github.com/chackl1990/ripstation") for i,v in enumerate(["v1.0.0","v0.0.0"])]
        runtime = dict(tag="Ruby 4.0.10-1", installed="4.0.9-1", token="runtime", newer=True,
                       source="ruby", url="https://github.com/oneclick/rubyinstaller2")
        route.fulfill(json=dict(enabled=True,installed='v'+version,phase='idle',revision=0,history=[],ruby_updates=True,
                                checks=dict(ruby=dict(items=[runtime]),custom=dict(time="2026-01-02T03:04:05Z",items=packages))))
    def install(route):
        installs.append(route.request.post_data_json)
        route.fulfill(json={"ok":True})
    page.route("**/api/updates", updates)
    page.route("**/api/updates/install", install)
    click("Updates")
    expect(page.get_by_label("Automatic checks")).to_have_value("notify")
    expect(page.get_by_label("Notification source")).to_have_value("release")
    page.get_by_label("Automatic checks").select_option("off")
    expect(page.get_by_label("Notification source")).to_be_disabled()
    page.get_by_label("Automatic checks").select_option("notify")
    expect(page.locator("#update-target option")).to_have_count(4)
    page.locator("#update-target").select_option("custom")
    page.get_by_label("Published release").select_option("v0.0.0")
    expect(page.locator("#release")).to_contain_text("Older version")
    for width in [820, 390, 320, 1280]:
        page.set_viewport_size({"width":width, "height":900})
        assert page.evaluate("document.body.scrollWidth <= innerWidth"), width
    click("Install update")
    expect(page.locator("#modal")).to_contain_text("older than")
    page.set_viewport_size({"width":320,"height":920})
    assert page.locator("#modal").evaluate("el => el.scrollWidth <= el.clientWidth")
    page.set_viewport_size({"width":1280,"height":850})
    assert not installs
    with page.expect_response("**/api/updates/install"):
        click("Install and restart")
    assert installs == [{"token":"v0.0.0-test", "confirm":True}]
    expect(page.locator("#ruby-current")).to_contain_text("4.0.9-1")
    click("Update Ruby")
    expect(page.locator("#modal")).to_contain_text("runtime and its gems")
    with page.expect_response("**/api/updates/install"):
        click("Install and restart")
    assert installs[-1] == {"token":"runtime","confirm":True}
    page.unroute("**/api/updates")
    page.unroute("**/api/updates/install")
    click("General")
    expect(page.locator("#general select[name=format]")).to_have_count(0)
    expect(page.locator("select[name=movie_naming]")).to_have_value("imdb")
    expect(page.locator("select[name=movie_naming] option[value=imdb]")).to_have_text("Disc metadata and IMDb")
    expect(page.locator("select[name=movie_naming] option[value=tmdb_imdb]")).to_have_text("Disc metadata, TMDB and IMDb")
    expect(page.locator("#manage-token")).to_be_disabled()
    page.locator("input[name=name]").fill('My <station>')
    click("Audio CDs")
    expect(page.locator("#audio .encoder")).to_contain_text("normaliced_noise_5s.wav")
    output = page.locator("#audio select").first
    expect(output).to_have_attribute("name", "format")
    expect(output).to_have_value("wav")
    expect(output.locator('optgroup[label="Lossless"] option')).to_have_count(5)
    expect(output.locator('optgroup[label="Lossy"] option')).to_have_count(5)
    output.select_option("mp3")
    page.locator("[name=mp3_mode]").select_option("cbr")
    page.locator("[name=mp3_bitrate]").select_option("320")
    expect(page.locator("[name=mp3_quality]")).to_have_count(0)
    if os.name != 'nt' and shutil.which("ffmpeg"):
        with page.expect_response("**/api/audio-test", timeout=240000) as response:
            page.locator("#audio-test").click()
        assert response.value.ok
        expect(page.locator(".spectrum polyline")).to_have_count(2)
        result = response.value.json()
        rate = round(result["bytes"] * 8 / (result["duration"] * 1000))
        expect(page.locator(".test-summary")).to_contain_text("Bitrate 320 kb/s")
        expect(page.locator(".test-summary")).to_contain_text(f"{rate} kb/s including container")
        expect(page.locator(".test-summary")).to_contain_text("Applied gain")
        expect(page.locator(".measurement")).to_contain_text("50 complete 100 ms RMS windows")
        page.locator(".spectrum").press("End")
        expect(page.locator("[data-hz]")).to_contain_text("20000 Hz")
        page.locator(".spectrum").press("Home")
        expect(page.locator("[data-hz]")).to_contain_text("20.0 Hz")
    output.select_option("flac")
    page.locator("[name=flac_level]").select_option("12")
    if os.name != 'nt' and shutil.which("ffmpeg"):
        expect(page.locator("#test-state")).to_contain_text("Settings changed")
        with page.expect_response("**/api/audio-test", timeout=240000) as response:
            page.locator("#audio-test").click()
        assert response.value.ok
        expect(page.locator(".spectrum polyline")).to_have_count(1)
        expect(page.locator("#test-result")).to_contain_text("Bit-exact")
        expect(page.locator("#test-result")).to_contain_text("220,500 stereo frames match before level adjustment")
        expect(page.locator(".test-summary")).to_contain_text("Applied gain 0.0000 dB")
        expect(page.locator(".difference-metrics")).to_contain_text("−∞")
        page.locator(".measurement summary").click()
        expect(page.locator(".measurement")).to_contain_text("more than 17,000 songs")
        expect(page.locator(".measurement")).to_contain_text("Float64")
        expect(page.locator(".measurement")).to_contain_text("100 ms RMS windows")
    expect(page.locator("#audio select").nth(2)).to_have_attribute("name", "audio_passes")
    expect(page.locator("#audio")).to_contain_text("Burst with C2 off")
    passes = page.locator("select[name=audio_passes]")
    expect(passes).to_have_value("5")
    multi = page.locator("input[name=audio_always]")
    expect(multi).not_to_be_checked()
    multi.check()
    metadata = page.get_by_label("Look up album tags and front cover")
    expect(metadata).to_be_checked()
    metadata.uncheck()
    command_x = page.get_by_label("Drive X speed command")
    command_y = page.get_by_label("Drive Y speed command")
    expect(command_x).to_have_value("auto")
    expect(page.locator('[data-speed-drive="X"]')).to_contain_text("LG BH16NS55")
    command_x.select_option("standard")
    command_y.select_option("streaming")
    passes.select_option("7")
    page.get_by_label("Drive X speed mode").select_option("fixed")
    page.get_by_label("Drive X repeat speed").select_option("8")
    page.get_by_label("Drive Y pass 7").select_option("12")
    expect(page.get_by_label("Drive Y pass 2")).to_have_value("4")
    for width in [1280, 720, 390, 320, 1280]:
        page.set_viewport_size({"width":width, "height":900})
        assert page.evaluate("document.body.scrollWidth <= innerWidth"), width
    click("Destinations")
    expect(page.locator("[data-test]:visible")).to_have_count(10)
    destination = page.locator("input[name=path_audio]")
    # Local destinations remain usable if Windows network discovery fails.
    page.route("**/api/smb/discover", lambda route: route.abort())
    destination.fill(r"D:\Rips\{LABEL}")
    page.locator('[data-folder="audio"] [data-browse]').click()
    expect(page.locator("#network-note")).to_contain_text("Discovery unavailable")
    expect(page.locator("#iso-location")).to_have_text(r"D:\Rips")
    page.locator("#iso-files button", has_text="Music").click()
    expect(page.locator("#iso-location")).to_have_text(r"D:\Rips\Music")
    click("Select folder")
    expect(destination).to_have_value(r"D:\Rips\Music\{LABEL}")
    page.unroute("**/api/smb/discover")
    destination.fill(r"\\Studio")
    page.locator('[data-folder="audio"] [data-browse]').click()
    expect(page.locator("#smb-login")).to_contain_text(r"\\Studio")
    page.locator("#smb-user").fill("demo-user")
    page.locator("#smb-password").fill("demo-secret")
    expect(page.locator("#smb-save")).not_to_be_checked()
    click("Test connection")
    expect(page.locator("#smb-result")).to_contain_text("Simulation")
    page.locator("#smb-save").check()
    page.locator("#smb-login").get_by_role("button", name="Connect", exact=True).click()
    expect(page.locator("#iso-files button")).to_have_count(3)
    expect(page.locator("#iso-start")).to_be_disabled()
    page.locator("#file-search").fill("mus")
    expect(page.locator("#iso-files button")).to_have_count(1)
    page.locator("#iso-files button").click()
    expect(page.locator("#iso-location")).to_have_text(r"\\Studio\Music")
    click("New folder")
    page.get_by_label("Folder name", exact=True).fill("Rips")
    click("Create")
    expect(page.locator("#iso-location")).to_have_text(r"\\Studio\Music\Rips")
    page.locator("#file-back").click()
    expect(page.locator("#iso-location")).to_have_text(r"\\Studio\Music")
    page.locator("#file-forward").click()
    expect(page.locator("#iso-location")).to_have_text(r"\\Studio\Music\Rips")
    page.locator('[data-manage="studio"]').click()
    page.get_by_label("Display name", exact=True).fill("Music NAS")
    click("Save")
    expect(page.locator('[data-host="studio"]')).to_have_text("Music NAS")
    click("Select folder")
    expect(destination).to_have_value(r"\\Studio\Music\Rips")
    expect(page.locator("select[name=output_bluray_3d]")).to_have_value("iso")
    page.locator("input[name=path_bluray_3d]").fill(r"D:\Images")
    dvd = page.locator("select[name=output_dvd_video]")
    dvd.select_option("ffmpeg_copy")
    expect(page.locator("input[name=path_dvd_video_mkv]")).to_be_visible()
    expect(page.locator("#flat-profile")).to_be_hidden()
    dvd.select_option("ffmpeg_encode")
    page.locator("select[name=video2d_codec]").select_option("h265")
    page.locator("select[name=video2d_quality]").select_option("custom")
    page.locator("input[name=video2d_crf]").fill("23")
    page.locator("input[name=video2d_test]").check()
    page.locator("input[name=video2d_test_minutes]").fill("3")
    page.locator("input[name=path_dvd_video_mkv]").fill(r"D:\DVD")
    page.locator("select[name=output_bluray_3d]").select_option("mkv_2d")
    expect(page.locator("#stereo")).to_be_hidden()
    expect(page.locator("#base-info")).to_be_visible()
    expect(page.locator("input[name=path_bluray_video_mkv]")).to_be_visible()
    page.locator("select[name=output_bluray_3d]").select_option("mkv")
    expect(page.locator("input[name=path_bluray_video_mkv]")).to_be_hidden()
    expect(page.locator("input[name=path_bluray_3d]")).to_be_hidden()
    page.locator("input[name=path_bluray_3d_mkv]").fill(r"\\nas\3D\{LABEL}")
    page.locator("select[name=sbs]").select_option("full")
    expect(page.locator("select[name=bd3d_codec]")).to_have_value("h264")
    expect(page.locator("input[name=bd3d_crf]")).to_have_value("18")
    expect(page.locator("input[name=bd3d_test]")).not_to_be_checked()
    page.locator("select[name=bd3d_codec]").select_option("h265")
    expect(page.locator("input[name=bd3d_crf]")).to_have_value("20")
    page.locator("select[name=bd3d_quality]").select_option("custom")
    page.locator("input[name=bd3d_crf]").fill("19")
    video_encoder = page.locator("select[name=bd3d_encoder]")
    expect(video_encoder).to_have_value("cpu")
    expect(page.locator("#stereo")).to_contain_text("MVC threads · Auto")
    memory = page.locator("select[name=bd3d_memory_gb]")
    expect(memory).to_have_value("8")
    memory.select_option("custom")
    page.locator("#stereo").get_by_label("Custom limit (GB)").fill("13")
    for option, field in [("amf","qvbr"), ("nvenc","cq"), ("qsv","icq")]:
        video_encoder.select_option(option)
        target = page.locator(f"input[name=bd3d_{field}]")
        expect(target).to_be_editable()
        target.fill("25")
        page.locator("select[name=bd3d_quality]").select_option("high")
        expect(target).to_be_disabled()
        page.locator("select[name=bd3d_quality]").select_option("custom")
        expect(target).to_have_value("25")
    page.locator("select[name=bd3d_preset]").select_option("quality")
    test_minutes = page.locator("input[name=bd3d_test_minutes]")
    expect(test_minutes).to_be_hidden()
    page.locator("input[name=bd3d_test]").check()
    expect(test_minutes).to_have_value("10")
    test_minutes.fill("3")
    expect(page.locator("#test-info")).to_contain_text("up to 3 min")
    suffix = page.locator("input[name=bd3d_suffix]")
    expect(suffix).to_have_value(".3D.SBS")
    example = page.locator("[data-suffix-preview]")
    expect(example).to_have_text("Sample.TEST.3D.SBS.mkv")
    half_suffix = page.locator("input[name=bd3d_half_suffix]")
    expect(half_suffix).to_have_value(".3D.HSBS")
    page.locator("select[name=sbs]").select_option("half")
    expect(example).to_have_text("Sample.TEST.3D.HSBS.mkv")
    half_suffix.fill("_HSBS")
    expect(example).to_have_text("Sample.TEST_HSBS.mkv")
    page.locator("select[name=sbs]").select_option("full")
    expect(example).to_have_text("Sample.TEST.3D.SBS.mkv")
    expect(half_suffix).to_have_value("_HSBS")
    half_suffix.fill(".3D.HSBS")
    suffix.fill("")
    expect(example).to_have_text("Sample.TEST.mkv")
    suffix.fill("SBS")
    expect(example).to_have_text("Sample.TEST.SBS.mkv")
    suffix.fill(".3D.SBS")
    page.locator("input[name=min_minutes]").fill("12")
    uhd = page.locator("select[name=output_bluray_uhd]")
    prepare = page.locator("input[name=uhd_stage_playlist]")
    expect(prepare).to_be_hidden()
    uhd.select_option("mkvmerge")
    expect(prepare).to_be_hidden()
    expect(page.locator("select[name=output_dvd_video] option[value=mkvmerge]")).to_have_count(0)
    uhd.select_option("ffmpeg_copy")
    expect(prepare).to_be_visible()
    expect(prepare).to_be_checked()
    prepare.uncheck()
    uhd.select_option("mkv")
    expect(prepare).to_be_hidden()
    page.locator("input[name=path_bluray_uhd_mkv]").fill(r"D:\Films UHD")
    for width in [1280, 620, 390, 320, 1280]:
        page.set_viewport_size({"width":width, "height":900})
        assert page.evaluate("document.body.scrollWidth <= innerWidth"), width
    page.locator("input[name=path_dvd]").fill(r"D:\Rips\{LABEL}")
    page.locator("input[name=path_audio]").fill(r"\\nas\Music")
    click("Automation")
    expect(page.locator("#jobs .sub")).to_contain_text("apply to running jobs at the next check")
    for key, limit in [("copy", "4"), ("encode", "1")]:
        expect(page.locator(f"input[name=max_{key}_jobs]")).to_have_value(limit)
    short_iso = page.locator("input[name=accept_short_iso]")
    expect(short_iso).to_be_checked()
    short_iso.uncheck()
    keep_failed = page.locator("input[name=keep_failed_iso]")
    expect(keep_failed).not_to_be_checked()
    keep_failed.check()
    page.locator("input[name=retries]").fill("3")
    click("Tools & processes")
    expect(page.locator("[data-processes]")).to_be_empty()
    expect(page.locator("[data-repair]")).to_have_count(0)
    repair_state = {"mvc": "missing", "avisynth": "setup", "mkvmerge": "installed"}

    def tool_status(route):
        data = route.fetch().json()
        data.update(demo=False, tool_status=repair_state, tool_versions={"mvc":"0.17.2", "mkvmerge":"104.0"})
        route.fulfill(json=data)

    def repair(route):
        assert route.request.post_data_json == {"tool": "mvc"}
        repair_state["mvc"] = "repairing"
        route.fulfill(json={"ok": True})

    page.route("**/api/status", tool_status)
    page.route("**/api/tools/repair", repair)
    expect(page.locator('[data-tool="avisynth"]')).to_contain_text("Setup ready")
    expect(page.locator('[data-tool="mkvmerge"]')).to_contain_text("104.0")
    click("Retry MVCSource · 3D MKV")
    expect(page.locator('[data-tool="mvc"]')).to_contain_text("Preparing")
    repair_state["mvc"] = "installed"
    expect(page.locator('[data-tool="mvc"]')).to_contain_text("Installed")
    expect(page.locator('[data-tool="mvc"]')).to_contain_text("0.17.2")
    page.unroute("**/api/status", tool_status)
    page.unroute("**/api/tools/repair", repair)
    expect(page.locator("#tool-list [data-tool]")).to_have_count(8)
    expect(page.locator("#tools")).to_contain_text("third-party tools")
    expect(page.locator('#tools input[type="file"]')).to_have_count(0)
    with page.expect_response("**/api/processes") as process_list:
        click("Choose process")
    sample = "C:\\Sample Tools\\"
    assert process_list.value.json() == [sample+name for name in ["Audio Helper.exe", "Encoder.exe", "Player & Monitor.exe"]]
    options = page.locator("#process-options")
    expect(options.locator("label")).to_have_count(3)
    for width in [320, 390, 1280]:
        page.set_viewport_size({"width":width, "height":820})
        assert page.locator("#modal").evaluate("el => el.scrollWidth <= el.clientWidth"), width
    query = page.get_by_role("searchbox", name="Search processes")
    query.fill("encoDER")
    expect(options.locator("label")).to_have_count(1)
    options.get_by_label("Encoder.exe").check()
    query.fill("monitor")
    options.get_by_label("Player & Monitor.exe").check()
    query.fill("no matches")
    expect(options).to_contain_text("No matching processes")
    query.fill("")
    options.get_by_label("Audio Helper.exe").check()
    expect(page.locator("#process-limit")).to_have_text("3 of 32 selected")

    def refreshed_processes(route):
        route.fulfill(json=[sample+name for name in ["Encoder.exe", "New program.exe", "Player & Monitor.exe"]])

    page.route("**/api/processes", refreshed_processes)
    page.locator("#refresh-processes").click()
    expect(options).to_contain_text("New program.exe")
    expect(options).to_contain_text("Not running")
    expect(options.locator("input:checked")).to_have_count(3)
    click("Apply selection")
    page.unroute("**/api/processes", refreshed_processes)
    expect(page.locator("#chosen-processes [data-remove]")).to_have_count(3)
    click("Remove Audio Helper.exe")
    expect(page.locator("#chosen-processes [data-remove]")).to_have_count(2)
    click("Choose process")
    options.get_by_label("Encoder.exe").uncheck()
    page.locator("#process-picker").get_by_role("button", name="Cancel").click()
    expect(page.locator("#chosen-processes [data-remove]")).to_have_count(2)
    with page.expect_request("**/api/settings") as request:
        click("Save settings")
    assert request.value.post_data_json["monitored_processes"] == [
        dict(path=sample+n, enabled=True, on=True, arguments="") for n in ["Encoder.exe","Player & Monitor.exe"]]
    expect(page.locator("#notice")).to_have_text("Settings saved")
    encoder=page.get_by_role("switch", name="Encoder.exe")
    expect(encoder).to_be_checked()
    encoder.click()
    expect(encoder).not_to_be_checked()
    click("Add path")
    path = r"D:\Tools & Utilities\Player.exe"
    manual = page.locator(".program-row").last
    manual.get_by_role("button", name="Browse").click()
    expect(page.locator("#network-hosts")).to_have_count(0)
    page.locator("#iso-path").fill(r"\\NAS\Tools\Sample.exe")
    page.locator("#iso-path").press("Enter")
    expect(page.locator("#iso-note")).to_contain_text("local EXE")
    page.locator("#iso-path").fill(r"D:\Programs")
    page.locator("#iso-path").press("Enter")
    page.locator("#iso-files button",has_text="Sample Helper.exe").click()
    click("Select EXE")
    expect(manual.get_by_label("Executable path")).to_have_value(r"D:\Programs\Sample Helper.exe")
    manual.get_by_label("Executable path").fill('"'+path+'"')
    manual.get_by_label("Start arguments").fill('--title "Hello & World"')
    page.locator(".program-row").nth(1).get_by_label("Enable").uncheck()
    with page.expect_response("**/api/settings") as saved:
        click("Save settings")
    assert saved.value.ok
    page.reload()
    expect(encoder).not_to_be_checked()
    expect(page.locator("[data-processes] button")).to_have_count(2)
    expect(page.get_by_role("switch",name="Player & Monitor.exe")).to_have_count(0)
    expect(manual.get_by_label("Executable path")).to_have_value(path)
    expect(manual.get_by_label("Start arguments")).to_have_value('--title "Hello & World"')
    expect(page.locator("#chosen-processes .cut")).to_have_text(["Encoder.exe", "Player & Monitor.exe", "Player.exe"])
    for width in [320,390,1280]:
        page.set_viewport_size({"width":width, "height":820})
        assert page.evaluate("document.body.scrollWidth <= innerWidth"), width
    expect(page.locator("select[name=format]")).to_have_value("flac")
    expect(page.locator(".brand span")).to_have_text("My <station>")
    click("Audio CDs")
    expect(page.locator("[name=flac_level]")).to_have_value("12")
    output.select_option("mp3")
    expect(page.locator("[name=mp3_bitrate]")).to_have_value("320")
    output.select_option("flac")
    expect(multi).to_be_checked()
    expect(metadata).not_to_be_checked()
    expect(passes).to_have_value("7")
    expect(command_x).to_have_value("standard")
    expect(command_y).to_have_value("streaming")
    expect(page.get_by_label("Drive Z speed command")).to_have_value("auto")
    expect(page.get_by_label("Drive X repeat speed")).to_have_value("8")
    expect(page.get_by_label("Drive Y pass 7")).to_have_value("12")
    passes.select_option("3")
    expect(page.get_by_label("Drive Y pass 4")).to_have_count(0)
    click("Destinations")
    expect(page.locator("input[name=path_dvd]")).to_have_value(r"D:\Rips\{LABEL}")
    expect(page.locator("input[name=path_audio]")).to_have_value(r"\\nas\Music")
    expect(page.locator("input[name=min_minutes]")).to_have_value("12")
    expect(page.locator("select[name=sbs]")).to_have_value("full")
    expect(page.locator("select[name=bd3d_codec]")).to_have_value("h265")
    expect(video_encoder).to_have_value("qsv")
    expect(memory).to_have_value("custom")
    expect(page.locator("#stereo").get_by_label("Custom limit (GB)")).to_have_value("13")
    expect(page.locator("input[name=bd3d_icq]")).to_have_value("25")
    expect(page.locator("select[name=bd3d_preset]")).to_have_value("quality")
    video_encoder.select_option("cpu")
    expect(page.locator("input[name=bd3d_crf]")).to_have_value("19")
    expect(page.locator("input[name=bd3d_test]")).to_be_checked()
    expect(page.locator("input[name=video2d_test]")).to_be_checked()
    expect(page.locator("input[name=video2d_test_minutes]")).to_have_value("3")
    expect(page.locator("input[name=video2d_crf]")).to_have_value("23")
    expect(test_minutes).to_have_value("3")
    expect(page.locator("input[name=path_bluray_3d_mkv]")).to_have_value(r"\\nas\3D\{LABEL}")
    expect(page.locator("input[name=path_bluray_uhd_mkv]")).to_have_value(r"D:\Films UHD")
    page.locator("select[name=output_bluray_3d]").select_option("iso")
    expect(page.locator("input[name=path_bluray_3d]")).to_have_value(r"D:\Images")
    expect(page.locator("select[name=sbs]")).to_be_hidden()
    output = page.locator("select[name=output_bluray_3d]")
    assert output.locator('option').evaluate_all("opts=>opts.map(o=>o.value)") == ["iso", "mkv", "mkv_2d", "mkvmerge", "ffmpeg_copy", "ffmpeg_encode"]
    output.select_option("mkv")
    expect(page.locator("input[name=bd3d_test]")).not_to_be_checked()
    click("Save settings")
    expect(page.locator("#notice")).to_have_text("Settings saved")
    click("Automation")
    expect(page.locator("input[name=retries]")).to_have_value("3")
    expect(short_iso).not_to_be_checked()
    expect(page.locator("input[name=keep_failed_iso]")).to_be_checked()
    expect(page.locator("input[name=keep_partial]")).not_to_be_checked()
    click("Network & power")
    expect(page.locator("input[name=power]")).to_be_disabled()
    expect(page.locator("#blocked-ips")).to_contain_text("127.0.0.1")
    page.locator("#lock-rule").fill("10.0.0.1/24")
    page.once("dialog", lambda d: d.accept())
    click("Soft lock")
    expect(page.locator("#blocked-ips")).to_contain_text("10.0.0.0/24")
    page.once("dialog", lambda d: d.accept())
    page.locator("#blocked-ips [data-hard]").click()
    expect(page.locator("#blocked-ips b")).to_have_text("Hard lock")
    click("Unblock")
    expect(page.locator("#blocked-ips")).to_contain_text("No addresses")
    click("System controls")
    expect(page.locator('[data-action="shutdown"]')).to_be_disabled()
    click("Cancel all active jobs")
    click("Confirm")
    page.locator('a[href="#dashboard"]').first.click()
    expect(page.locator(".drive .cancelled")).to_have_count(3)
    click("Eject idle drives")
    click("Confirm")
    expect(page.locator(".drive .empty")).to_have_count(3)

    last_rip = page.locator('[data-drive="X"] .drive-rip')
    expect(last_rip).to_contain_text("Last rip")
    previous_log = last_rip.locator('[data-action="job-log"]')
    log_id = previous_log.get_attribute("data-log")
    previous_log.click()
    expect(page.locator("#job-text")).to_have_value(re.compile("cancelled"))
    page.keyboard.press("Escape")
    page.locator('[data-drive="X"] [data-action="details"]').click()
    expect(page.locator('#detail-actions [data-log="' + log_id + '"]')).to_be_visible()
    click("Drive history")
    expect(page.locator("#letter")).to_have_value("X")
    expect(page.locator('#records .job [data-log="' + log_id + '"]')).to_be_visible()
    page.locator('nav a[href="#jobs"]').click()
    recent = page.locator('#drive-rips [data-log="' + log_id + '"]')
    expect(recent).to_be_visible()
    page.set_viewport_size({"width":320,"height":800})
    assert page.locator("#drive-rips").evaluate("el => el.scrollWidth <= el.clientWidth + 1")
    recent.click()
    expect(page.locator("#job-text")).to_have_value(re.compile("cancelled"))
    page.keyboard.press("Escape")
    page.set_viewport_size({"width":1280,"height":900})
    page.locator('nav a[href="#dashboard"]').click()

    click("Mount ISO")
    expect(page.locator("#iso-other")).to_contain_text("Drive V:")
    click("Select ISO")
    expect(page.locator("#iso-path")).to_have_value(r"D:\Images\Sample ISO.iso")
    page.locator("#iso-other [data-action=eject-iso]").click()
    expect(page.locator("#modal")).to_contain_text("Sample ISO.iso")
    page.keyboard.press("Escape")
    click("Mount ISO")
    page.locator("#iso-files button").first.click()
    page.locator("#iso-files button", has_text="Images").click()
    page.locator("#iso-path").evaluate(r"""el => {
        el.value = '"D:\\Images\\Sample DVD.iso"'
        el.dispatchEvent(new InputEvent("input",{inputType:"insertFromPaste",bubbles:true}))
    }""")
    expect(page.locator("#iso-path")).to_have_value(r"D:\Images\Sample DVD.iso")
    expect(page.locator("#iso-files .selected")).to_contain_text("Sample DVD.iso")
    page.locator("#iso-files button", has_text="Sample Film").click()
    expect(page.locator("#iso-path")).to_have_value(r"D:\Images\Sample Film (2024).iso")
    for width in [390, 320, 1280]:
        page.set_viewport_size({"width":width, "height":900})
        assert page.locator("#modal").evaluate("m => m.scrollWidth <= m.clientWidth"), width
    page.locator("#iso-path").fill(r"\\NAS\Films\Demo.iso")
    click("Mount and rip")
    mounted = page.locator('[data-drive="E"]')
    expect(mounted.locator(".tag")).to_have_text("Ripping")
    assert_drive_rows(page, [2, 2])
    mounted.locator('[data-action="cancel"]').click()
    click("Confirm")
    expect(mounted.locator(".tag")).to_have_text("Cancelled")
    mounted.locator('[data-action="eject-iso"]').click()
    expect(page.locator("#modal")).to_contain_text(r"\\NAS\Films\Demo.iso")
    page.locator("#iso-eject").click()
    expect(mounted).to_have_count(0)
    assert_drive_rows(page, [3])

    page.locator('a[href="#jobs"]').click()
    click("Add jobs")
    path = page.locator("#iso-path")
    selected = page.locator("#iso-paths")
    film = page.locator("#iso-files button", has_text="Sample Film")
    expect(page.locator("#iso-location")).to_have_text(r"D:\Images")
    expect(path).to_have_value(r"D:\Images")
    expect(selected).to_have_value("")
    path.fill(r'"\\NAS\Films\Demo.iso"')
    click("Add ISO")
    expect(selected).to_have_value(r"\\NAS\Films\Demo.iso")
    path.fill("//nas/films/demo.ISO")
    expect(page.locator("#iso-browse")).to_be_disabled()
    path.press("Enter")
    expect(selected).to_have_value(r"\\NAS\Films\Demo.iso")
    path.fill(r"D:\Images\Sample Film (2024).iso")
    path.press("Enter")
    expect(film).to_be_disabled()
    expect(selected).to_have_value("\\\\NAS\\Films\\Demo.iso\nD:\\Images\\Sample Film (2024).iso")
    selected.fill("")
    expect(film).to_be_enabled()
    film.click()
    expect(film).to_be_disabled()
    click("Add folder")
    files = "D:\\Images\\Sample Film (2024).iso\nD:\\Images\\Sample 3D.iso\nD:\\Images\\Sample DVD.iso"
    expect(selected).to_have_value(files)
    expect(page.locator("#iso-files button", has_text="Sample 3D")).to_be_disabled()
    click("Add folder")
    expect(page.locator("#iso-note")).to_have_text("0 of 3 ISO files added.")
    expect(selected).to_have_value(files)
    selected.fill(files + '\n"d:/images/Sample 3D.ISO"')
    path.fill("D:/IMAGES/SAMPLE DVD.iso")
    click("Next")
    expect(page.locator("#job-settings summary")).to_have_text("3 ISO files")
    page.locator("#job-settings select[name=mode]").select_option("sbs")
    page.locator("#job-settings select[name=bd3d_codec]").select_option("h265")
    page.locator("#job-settings select[name=bd3d_quality]").select_option("custom")
    page.locator("#job-settings input[name=bd3d_crf]").fill("17")
    job_encoder = page.locator("#job-settings select[name=bd3d_encoder]")
    page.locator("#job-settings select[name=bd3d_memory_gb]").select_option("0")
    job_encoder.select_option("nvenc")
    page.locator("#job-settings input[name=bd3d_cq]").fill("16")
    page.locator("#job-settings select[name=bd3d_preset]").select_option("speed")
    page.locator("#job-settings input[name=bd3d_test]").check()
    page.locator("#job-settings input[name=bd3d_test_minutes]").fill("5")
    page.locator("#job-settings [data-browse]").click()
    page.locator("#iso-path").fill(r"D:\Rips")
    page.locator("#iso-path").press("Enter")
    expect(page.locator("#iso-location")).to_have_text(r"D:\Rips")
    click("Select folder")
    expect(page.locator("#job-destination")).to_have_value(r"D:\Rips")
    expect(page.locator("#job-settings input[name=bd3d_test_minutes]")).to_have_value("5")
    page.locator("#job-destination").fill("")
    click("Add to queue")
    rows = page.locator(".queue-row")
    expect(rows).to_have_count(3)
    # A new selection may intentionally queue the same file with different settings.
    page.reload()
    click("Add jobs")
    expect(page.locator("#iso-location")).to_have_text(r"D:\Images")
    expect(selected).to_have_value("")
    expect(film).to_be_enabled()
    path.fill(r"D:\Images\Sample 3D.iso")
    click("Next")
    expect(page.locator("#job-settings summary")).to_have_text("1 ISO file")
    click("Add to queue")
    expect(rows).to_have_count(4)
    rows.first.locator("[data-queue=down]").click()
    expect(rows.first).to_contain_text("Sample 3D.iso")
    expect(rows.first).to_contain_text("Test up to 5 min")
    expect(rows.first).to_contain_text("NVIDIA NVENC · CQ 16 · Speed")
    rows.first.locator("[data-queue=find-movie]").click()
    expect(page.get_by_label("Movie title on IMDb")).to_have_value("Sample 3D")
    click("Search IMDb")
    expect(rows.first.locator("h3")).to_have_text("Sample Film (1998)")
    page.locator("#movie-results [data-movie]").nth(1).click()
    expect(rows.first.locator("h3")).to_have_text("Sample Film (2024)")
    expect(rows.last.locator("h3")).to_have_text("Sample 3D.iso")
    page.reload()
    rows.first.locator("[data-queue=find-movie]").click()
    expect(page.locator("#movie-results .chosen h3")).to_have_text("Sample Film (2024)")
    page.locator("#edit-movie-title").click()
    expect(page.locator("#output-name")).to_have_value("Sample Film (2024)")
    page.keyboard.press("Escape")
    rows.first.locator("[data-queue=edit]").click()
    expect(page.locator("#job-settings input[name=name]")).to_have_value("Sample Film (2024)")
    expect(page.locator("#job-settings input[name=bd3d_test_minutes]")).to_have_value("5")
    expect(job_encoder).to_have_value("nvenc")
    expect(page.locator("#job-settings input[name=bd3d_cq]")).to_have_value("16")
    expect(page.locator("#job-settings select[name=bd3d_memory_gb]")).to_have_value("0")
    job_encoder.select_option("cpu")
    page.locator("#job-settings input[name=bd3d_test]").uncheck()
    page.locator("#job-settings input[name=name]").fill("Sample (2024)")
    click("Save changes")
    expect(rows.first).to_contain_text("Sample (2024)")
    expect(rows.first).to_contain_text("CRF 17")
    for width in [320, 390, 1280]:
        page.set_viewport_size({"width":width, "height":900})
        assert page.evaluate("document.documentElement.scrollWidth <= innerWidth"), width
    for remaining in [3, 2, 1]:
        rows.last.locator("[data-queue=remove]").click()
        expect(rows).to_have_count(remaining)
    click("Start queue")
    expect(rows.first.locator(".tag")).to_have_text("Running")
    rows.first.locator('a[href="#dashboard"]').click()
    expect(mounted.locator(".tag")).to_have_text("Ripping")
    expect(mounted.locator('[data-action="find-movie"]')).to_be_visible()
    page.locator('nav a[href="#jobs"]').click()
    rows.first.locator("[data-queue=cancel]").click()
    click("Cancel job")
    expect(rows.first.locator(".tag")).to_have_text("Cancelled")
    click("Remove")
    expect(rows).to_have_count(0)
    check_quality_series(page,click,rows)
    check_disc_folders(page,click,rows)
    page.locator('a[href="#settings"]').click()
    click("Backup & Restore")
    expect(page.locator("#include-history")).not_to_be_checked()
    expect(page.locator("#include-logs")).not_to_be_checked()
    page.locator("#include-history").check()
    page.locator("#include-logs").check()
    with page.expect_download() as downloaded:
        click("Export JSON")
    backup = json.loads(downloaded.value.path().read_text())
    assert len(backup["history"]) >= 3 and backup["logs"]["events"]
    backup["settings"]["name"] = "Restored <Kino>"
    page.locator("#backup-file").set_input_files({
        "name":"backup.json", "mimeType":"application/json", "buffer":json.dumps(backup).encode()
    })
    click("Preview changes")
    expect(page.locator("#backup-review")).to_contain_text("Restored <Kino>")
    expect(page.locator(".brand span")).to_have_text("My <station>")
    for width in [820, 390, 320, 1280]:
        page.set_viewport_size({"width":width, "height":900})
        assert page.evaluate("document.body.scrollWidth <= innerWidth"), width
    click("Import backup")
    click("Confirm import")
    expect(page.locator(".brand span")).to_have_text("Restored <Kino>")
    expect(page.locator("#version")).to_have_text(f"RipStation {version} · ALFA")
    page.locator('nav a[href="#history"]').click()
    for section in ["logs", "history"]:
        page.locator(f'.record-tabs a[href="#{section}"]').click()
        expect(page.locator("#records")).not_to_contain_text("No records yet")
        click(f"Delete {section} older than 24 hours")
        click("Cancel")
        click(f"Delete all {section}")
        click("Delete")
        expect(page.locator("#records")).to_have_text("No records yet")
    page.locator('nav a[href="#dashboard"]').click()
    expect(page.locator(".drive .empty")).to_have_count(3)
    click("Insert")
    page.locator("#discKind").select_option("bluray_3d")
    click("Insert disc")
    expect(page.locator('[data-drive="X"] .stats')).to_contain_text("Starting in ")
    automatic = page.locator('[data-drive="X"]')
    expect(automatic).to_contain_text("Saving MKV titles", timeout=15000)
    automatic.locator('[data-action="cancel"]').click()
    click("Confirm")
    expect(automatic.locator(".tag")).to_have_text("Cancelled")
    automatic.locator('[data-action="eject"]').click()
    expect(page.locator(".drive .empty")).to_have_count(3)
    page.get_by_text("Manage drives").click()
    expect(page.locator("#drive-list")).to_contain_text("Mounted ISO")
    page.locator("input[name=drive_V]").check()
    click("Refresh")
    expect(page.locator("#scan")).to_be_enabled()
    expect(page.locator("input[name=drive_V]")).to_be_checked()
    page.locator("input[name=drive_V]").uncheck()
    page.locator("input[name=drive_Z]").uncheck()
    click("Save settings")
    expect(page.locator("#notice")).to_have_text("Settings saved")
    page.locator('nav a[href="#dashboard"]').click()
    expect(page.locator(".drive")).to_have_count(2)
    assert_drive_rows(page, [2])

    def drive_count(route):
        data = route.fetch().json()
        data["drives"] = [dict(data["drives"][0], letter=chr(65+i)) for i in range(count)]
        route.fulfill(json=data)

    page.route("**/api/status", drive_count)
    for count, layout in [(1,[1]), (5,[3,2]), (6,[3,3]), (8,[3,3,2]), (9,[3,3,3]),
                          (10,[3,3,2,2]), (7,[3,2,2])]:
        page.reload()
        assert_drive_rows(page, layout)
    page.set_viewport_size({"width":820, "height":900})
    assert_drive_rows(page, [2,2,2,1])
    page.set_viewport_size({"width":390, "height":900})
    assert_drive_rows(page, [1]*7)
    page.set_viewport_size({"width":1280, "height":900})
    page.unroute("**/api/status")

    check_playlists(page)
    disc_label = "Disc-B4EC15F3DB"
    titles = [None, None]

    def identified_media(route):
        data = route.fetch().json()
        data.update(demo=False, processes=[dict(path=sample+name, on=True, running=running)
                    for name,running in [("Encoder.exe",True),("Player & Monitor.exe",False),("Unknown.exe",None)]])
        for i, kind in enumerate(["bluray_video", "audio"]):
            data["drives"][i].update(state="running", kind=kind, label=disc_label, job_id=str(i+1)*24,
                                     suffix="" if i else ".iso", path="D:\\Rips\\Temporary", output_name=None,
                                     display_title=titles[i], media_title=titles[i], percent=25, eta=120, eta_step=bool(i),
                                     suggestions=[] if i or not titles[i] else ["Sample (2025).iso"])
        route.fulfill(json=data)

    page.route("**/api/status", identified_media)
    page.reload()
    headings = page.locator(".drive h3")
    expect(headings).to_have_text([disc_label, disc_label])
    expect(page.locator(".drive .speeds").first).to_contain_text("02:00 left")
    expect(page.locator(".drive .speeds").last).to_contain_text("02:00 left in step")
    expect(page.locator("[data-processes] .green")).to_contain_text("Encoder.exe")
    expect(page.locator("[data-processes] .red").first).to_contain_text("Player & Monitor.exe")
    expect(page.locator("[data-processes]")).to_contain_text("Not running")
    headings.first.locator("button").click()
    titles[:] = ["Kino: Grüße (2024)", "Blüte & <Licht>"]
    expect(headings).to_have_text(titles)
    expect(page.locator("#output-name")).to_have_value(titles[0])
    page.locator("#movie-titles").select_option(label="Sample (2025)")
    expect(page.locator("#output-name")).to_have_value("Sample (2025)")
    page.locator("#output-name").fill("My movie")
    titles[0] = "Late match (2025)"
    expect(headings.first).to_have_text(titles[0])
    expect(page.locator("#output-name")).to_have_value("My movie")
    page.keyboard.press("Escape")
    headings.last.locator("button").click()
    expect(page.locator("#output-name")).to_have_value(titles[1])
    page.locator("#output-name").fill("My album")
    titles[1] = "Different edition"
    expect(headings.last).to_have_text(titles[1])
    expect(page.locator("#output-name")).to_have_value("My album")
    page.keyboard.press("Escape")
    page.locator('[data-drive="Y"] [data-action="rename"]').click()
    expect(page.locator("#output-name")).to_have_value(titles[1])
    page.keyboard.press("Escape")
    page.locator('.drive [data-action="details"]').last.click()
    expect(page.locator("#detail")).to_contain_text(titles[1])
    expect(page.locator("#detail")).to_contain_text(disc_label)
    titles[1] = "Second edition"
    expect(page.locator("#detail")).to_contain_text(titles[1])
    expect(headings).to_have_text(titles)
    page.keyboard.press("Escape")
    page.unroute("**/api/status")

    def short_iso_status(route):
        data = route.fetch().json()
        data["drives"][0].update(state="completed", kind="bluray_video", label="Short image",
                                 size=6840150016, bytes=6840147968, size_warning=True,
                                 percent=100 * 6840147968 / 6840150016, percent_digits=5)
        data["drives"][1].update(state="running", kind="dvd_video", label="Checking disc",
                                 size=2147483648, bytes=536870912, percent=25, mkv=False,
                                 phase="Waiting for disc check 2/3", speed=0, eta=None)
        route.fulfill(json=data)

    page.route("**/api/status", short_iso_status)
    page.reload()
    card = page.locator(".drive").first
    expect(card.locator(".tag.amber")).to_have_text("Completed · Size warning")
    expect(card.locator(".stats")).to_contain_text("2,048 bytes short")
    expect(card.locator(".stats")).to_contain_text("99.99997%")
    expect(card.get_by_role("progressbar")).to_have_attribute("aria-valuenow", "99.99997")
    waiting = page.locator(".drive").last
    expect(waiting.locator(".stats")).to_contain_text("Waiting for disc check 2/3")
    expect(waiting.locator(".stats")).to_contain_text("25.0%")
    expect(waiting.locator(".speeds")).not_to_contain_text("left")
    expect(waiting.locator('[data-action="cancel"]')).to_be_enabled()
    page.unroute("**/api/status")
    report_id = "a" * 24
    kept = r"\\nas\Music\Audio-X-0123456789ab.partial\tracks"

    def kept_album(route):
        data = route.fetch().json()
        data["drives"][0].update(state="failed", kind="audio", label="Album", tracks_retained=True,
                                 report_id=report_id, path=kept, message="Album move failed")
        route.fulfill(json=data)

    page.route("**/api/status", kept_album)
    page.reload()
    card = page.locator(".drive").first
    expect(card.locator(".handoff")).to_contain_text(kept)
    expect(card.locator('[data-action="retry"]')).to_have_count(0)
    expect(card.locator('[data-action="audio-report"]')).to_be_enabled()
    card.locator('[data-action="details"]').click()
    expect(page.locator("#detail")).to_contain_text(kept)
    page.keyboard.press("Escape")
    page.unroute("**/api/status")
    choice_id = "b" * 24
    choices = []
    album_id = "c" * 24
    albums = []

    def pending_audio(route):
        data = route.fetch().json()
        data["drives"][1].update(state="running", kind="audio", label="Reading CD", report_id=report_id,
                                phase="Reading pass 2 of 5", read_speed="3.54×", percent=31,
                                speed_request=dict(target="4×", command="SET STREAMING", response="SET STREAMING accepted"))
        data["drives"][0].update(state="running", kind="audio", label="Piano Sessions", report_id=report_id,
                                ar="No match", ctdb="Repair available", percent=85, phase="Choose audio version",
                                album_choice=dict(id=album_id, count=2, selected=1 if albums else None,
                                                  album="Blüte" if albums else None),
                                audio_choice=None if choices else dict(id=choice_id, bits=8, differing=124,
                                                                       tracks=2, changed=18, samples=4,
                                                                       differing_samples=69, changed_samples=11,
                                                                       majority_ar="No match", repaired_ar="Verified"))
        route.fulfill(json=data)

    def decide(route):
        choices.append(route.request.post_data_json)
        route.fulfill(json={"ok":True})

    def pick_album(route):
        albums.append(route.request.post_data_json)
        route.fulfill(json={"ok":True})

    report = {"summary":"Choose which WAV to encode",
              "sections":[{"title":"Bit comparison","rows":[["Differing bit positions","124"],["Bits changed vs read 1","18"]]},
                          {"title":"Read 1","rows":[["Average speed","18.7×"],["AccurateRip","No match"]]},
                          {"title":"Read 2","rows":[["Requested speed","4×"],["Average speed","8.1×"],
                                                    ["Speed check","Average more than 20% above the requested limit"]]}],
              "logs":["CUETools <example> log\nRead 1"]}
    page.route("**/api/status", pending_audio)
    page.route("**/api/audio-choice", decide)
    page.route("**/api/album-choices/*", lambda route: route.fulfill(json=[
        dict(artist="Band", album="Live", country="US", disc="1/1", tracks=[dict(title="Song")], extra={}),
        dict(artist="Artist <test>", album="Blüte", country="DE", disc="2/2", art=True,
             release="aaaaaaa2-bbbb-cccc-dddd-eeeeeeeeeeee",
             tracks=[dict(title="Waldweg")], extra=dict(date="2025", barcode="0123456789"))]))
    page.route("**/api/album-choice", pick_album)
    page.route("**/api/audio-reports/*", lambda route: route.fulfill(json=report))
    page.reload()
    expect(page.locator("#modal")).to_contain_text("The WAVs differ by 8 bits")
    expect(page.locator("#modal")).to_contain_text("124 bits differed in 69 samples on 2 tracks")
    expect(page.locator(".version-grid section").first).to_contain_text("11")
    expect(page.locator(".version-grid section").last).to_contain_text("4")
    for width in [1280, 640, 320, 1280]:
        page.set_viewport_size({"width":width, "height":900})
        assert page.locator("#modal").evaluate("el=>el.scrollWidth <= el.clientWidth + 1")
    click("Decide later")
    active = page.locator('[data-drive="Y"] .stats')
    expect(active).to_contain_text("Read 3.54×")
    expect(active).to_contain_text("Requested 4×")
    expect(active).to_contain_text("SET STREAMING")
    click("Find album")
    expect(page.locator("#album-results section")).to_have_count(2)
    expect(page.locator("#album-results .cover img.loaded")).to_have_count(1)
    search = page.get_by_label("Search matching releases")
    search.fill("blute 2025")
    expect(page.locator("#album-results section")).to_have_count(1)
    expect(page.locator("#album-results")).to_contain_text("Artist <test>")
    search.fill("Waldweg 012345")
    expect(page.locator("#album-results .cover img.loaded")).to_have_count(1)
    page.locator("#album-results summary").click()
    expect(page.locator("#album-results li")).to_have_text("Waldweg")
    for width in [320, 1280]:
        page.set_viewport_size({"width":width, "height":900})
        assert page.locator("#modal").evaluate("el=>el.scrollWidth <= el.clientWidth + 1")
    click("Use this album")
    expect(page.locator("#notice")).to_contain_text("Album selected")
    assert albums == [{"id":album_id, "choice":1}]
    click("Change album")
    expect(page.locator("#album-results .chosen .cover img.loaded")).to_have_count(1)
    click("Keep CUETools tags")
    expect(page.locator("#notice")).to_contain_text("Keeping CUETools")
    assert albums[-1] == {"id":album_id, "choice":"cue"}
    page.locator('[data-drive="X"] [data-action="audio-report"]').click()
    expect(page.locator("#report-sections")).to_contain_text("124")
    expect(page.locator("#report-sections")).to_contain_text("Average more than 20%")
    page.locator("#report-view").select_option("0")
    expect(page.locator("#audio-log")).to_contain_text("CUETools <example> log")
    page.keyboard.press("Escape")
    click("Choose version")
    click("Use bit majority")
    expect(page.locator("#notice")).to_contain_text("Bit majority selected")
    assert choices == [{"id":choice_id, "choice":"majority"}]
    # A status poll racing sign-out gets a 401 without any drive data.
    page.unroute("**/api/status", pending_audio)
    page.locator("footer").get_by_role("button",name="Sign out").click()
    expect(page.locator("h1")).to_have_text("Sign in")
    remember = page.get_by_role("checkbox",name="Stay signed in")
    expect(remember).not_to_be_checked()
    remember.check()
    page.get_by_label("Admin password").fill("Test station admin")
    page.get_by_role("button",name="Sign in").click()
    expect(page.locator("#connection")).to_have_text("Online")
    cookie = next(c for c in page.context.cookies() if c["name"] == "ripstation_session")
    assert cookie["expires"] > time.time() + 86400 and cookie["httpOnly"] and cookie["sameSite"] == "Strict"
    assert len(secrets) >= 4
    for body in secrets:
        assert set(json.loads(body)) == {"id","key","nonce","sealed"}
        assert all(text not in body for text in ["Test station admin", "demo-user", "demo-secret"])
    check_login_log(page)
    assert not errors, errors
    print("Responsive dashboard and UI controls OK")


def check_playlists(page):
    rows = [dict(name=f"{n:05d}.mpls", seconds=3610, chapters=12, segments=3, state=state,
                 repetitions=3, selected=state=="pending") for n, state in enumerate(["loop", "running", "pending"])]
    rows[1]["main_feature"] = True
    rows[2]["review"] = True
    rows.append(dict(name="00003.mpls", seconds=5, segments=1, state="short", description="Minimum length · 10 min"))
    job = "e"*24
    result = {}

    def drive(route):
        data = route.fetch().json()
        data["drives"][0].update(state="running", kind="bluray_3d", label="Sample", job_id=job, playlists=rows)
        data["drives"][0].update(result)
        route.fulfill(json=data)

    def choose(route):
        payload = route.request.post_data_json
        assert payload == dict(id=job, name="00002.mpls", selected=not rows[2]["selected"])
        rows[2]["selected"] = payload["selected"]
        route.fulfill(json={"ok": True})

    def skip(route):
        assert route.request.post_data_json == dict(id=job, name="00001.mpls")
        assert rows[1]["state"] == "running"
        rows[1]["state"] = "skipping"
        route.fulfill(json={"ok": True})

    page.route("**/api/status", drive)
    page.route("**/api/playlist", choose)
    page.route("**/api/playlist/skip", skip)
    page.reload()
    page.locator("[data-action=playlists]").click()
    expect(page.locator("#playlist-list")).to_contain_text("01:00:10")
    for label in ["Main feature", "Menu loop · 3×", "Review", "Too short", "Minimum length · 10 min"]:
        expect(page.locator("#playlist-list")).to_contain_text(label)
    expect(page.locator("#playlist-list")).not_to_contain_text("undefined")
    expect(page.get_by_label("Include 00003.mpls")).to_be_disabled()
    expect(page.get_by_label("Include 00000.mpls")).to_be_disabled()
    expect(page.get_by_label("Include 00001.mpls")).to_be_disabled()
    page.get_by_label("Include 00002.mpls").uncheck()
    expect(page.locator("#playlist-list")).to_contain_text("Will skip")
    page.get_by_label("Include 00002.mpls").check()
    expect(page.locator("#playlist-list")).to_contain_text("Pending")
    page.set_viewport_size({"width": 360, "height": 720})
    skip_title = page.get_by_role("button", name="Skip 00001.mpls")
    expect(page.locator("[data-skip]")).to_have_count(1)
    skip_title.click()
    expect(page.locator(".playlist-confirm")).to_contain_text("unfinished MKV")
    assert page.locator("#modal").evaluate("el => el.scrollWidth <= el.clientWidth")
    page.get_by_role("button", name="Keep ripping").click()
    assert rows[1]["state"] == "running"
    page.set_viewport_size({"width": 1280, "height": 900})
    skip_title.click()
    page.get_by_role("button", name="Skip title", exact=True).click()
    expect(page.locator("#playlist-list")).to_contain_text("Skipping…")
    expect(page.locator("[data-skip]")).to_have_count(0)
    expect(page.get_by_label("Include 00002.mpls")).to_be_checked()
    rows[1]["state"] = "skipped"
    rows[2]["state"] = "running"
    expect(page.get_by_role("button", name="Skip 00002.mpls")).to_be_visible()
    expect(page.locator("#playlist-list")).to_contain_text("Skipped")
    rows[2].update(state="damaged", error="First error in stream 0 at 00:01:02.125")
    expect(page.locator("#playlist-list")).to_contain_text("Completed with errors")
    expect(page.locator("#playlist-list")).to_contain_text("00:01:02.125")
    rows[2].update(incomplete=True, error="Saved as .incomplete.mkv")
    expect(page.locator("#playlist-list")).to_contain_text("Incomplete")
    expect(page.locator("[data-skip]")).to_have_count(0)
    page.get_by_role("button", name="Done", exact=True).click()
    report = "RipStation\r\nReview timing warnings\r\n" + "="*64 + "\r\nMovie.mkv\r\n---\r\nREVIEW   Audio · +96 ms"
    page.route("**/api/video-reports/*", lambda route: route.fulfill(json={"text":report}))
    result.update(state="completed", kind="bluray_video", mkv=True, phase=None, percent=50.0, video_report_id=job,
                  video_errors=True, stereo_warning=True, message="Reached 00:07:00 of 00:14:00 · Saved as .incomplete.mkv")
    expect(page.locator(".drive-title .tag").first).to_have_text("Incomplete")
    expect(page.locator(".video-errors")).to_contain_text(".incomplete.mkv")
    page.locator(".drive-controls [data-action=video-report]").first.click()
    expect(page.locator(".video-review summary")).to_have_text("Movie.mkv")
    expect(page.locator(".video-review pre")).to_contain_text("+96 ms")
    page.get_by_role("button", name="Done", exact=True).click()
    page.unroute("**/api/video-reports/*")
    page.locator(".drive-controls [data-action=again]").first.click()
    expect(page.locator("#modal")).to_contain_text("from the beginning")
    page.get_by_role("button", name="Back", exact=True).click()
    expect(page.locator(".drive-body [role=progressbar]").first).to_have_attribute("aria-valuenow", "50.0")
    page.unroute("**/api/status", drive)
    page.unroute("**/api/playlist", choose)
    page.unroute("**/api/playlist/skip", skip)


def check_login_log(page):
    origin = f"http://127.0.0.1:{port}"
    config = page.request.get(origin + "/api/settings").json()["config"]
    config["trusted_proxies"] = "127.0.0.1"
    assert page.request.post(origin + "/api/settings", data=config, headers={"X-RipStation":"1"}).ok
    ip = "2001:db8:abcd:9876:ffff:ffff:ffff:ffff"
    remote = page.context.browser.new_page(extra_http_headers={"X-Forwarded-For":ip})
    errors = []
    remote.on("pageerror", lambda exc: errors.append(str(exc)))
    remote.goto(origin + "/")
    remote.get_by_label("Admin password").fill("invalid login")
    remote.get_by_role("button", name="Sign in").click()
    expect(remote.locator("#error")).to_contain_text("Incorrect admin password", timeout=12000)
    remote.get_by_label("Admin password").fill("Test station admin")
    remote.get_by_role("button", name="Sign in").click()
    expect(remote.locator("#connection")).to_have_text("Online")
    remote.locator('nav a[href="#history"]').click()
    remote.locator('.record-tabs a[href="#logins"]').click()
    rows = remote.locator("#login-log tbody tr")
    expect(rows.first).to_contain_text("Your IP")
    expect(rows.first.locator("code")).to_have_text(ip)
    expect(rows.first.locator("time")).to_have_text(re.compile(r"\d{4}-\d\d-\d\d.*\d\d:\d\d:\d\d · UTC[+-]\d\d:\d\d", re.S))
    remote.locator("#login-search").fill("2001:DB8")
    expect(rows).to_have_count(2)
    remote.locator("#login-result").select_option("false")
    expect(rows).to_have_count(1)
    expect(rows.first).to_contain_text("Failed")
    remote.locator("#login-result").select_option("true")
    expect(rows.first).to_contain_text("Successful")
    for width in [1280, 860, 850, 390, 320, 1280]:
        remote.set_viewport_size({"width":width, "height":900})
        assert remote.evaluate("document.documentElement.scrollWidth <= innerWidth"), width
    remote.once("dialog", lambda dialog: dialog.accept())
    rows.first.locator("[data-rule=whitelist]").click()
    expect(rows.first).to_contain_text("Whitelisted")
    remote.get_by_text("Manage access rules").click()
    expect(remote.locator("[name=trusted_proxies]")).to_be_disabled()
    whitelist = remote.locator("[name=login_whitelist]")
    expect(whitelist).to_have_value(ip)
    for text, saved in [("192.0.2.1\n10.0.0.1/24", "192.0.2.1, 10.0.0.0/24"), ("", "")]:
        whitelist.fill(text)
        with remote.expect_response(origin + "/api/settings") as response:
            remote.get_by_role("button", name="Save settings").click()
        assert response.value.ok, response.value.text()
        assert page.request.get(origin + "/api/settings").json()["config"]["login_whitelist"] == saved
    remote.close()
    assert not errors, errors

    page.goto(origin + "/#settings/network")
    page.locator('#network a[href="#logins"]').click()
    row = page.locator(f'#login-log tr[data-ip="{ip}"]').first
    for action, label in [("soft", "Soft locked"), ("hard", "Hard locked"), ("whitelist", "Whitelisted")]:
        page.once("dialog", lambda dialog: dialog.accept())
        button = row.locator(f"[data-rule={action}]")
        button.click()
        expect(button).to_have_text(label)
        expect(button).to_be_disabled()


def check_disc_folders(page, click, rows):
    click("Add jobs")
    path = page.locator("#iso-path")
    path.fill(r"\\NAS\Films")
    path.press("Enter")
    expect(page.locator("#iso-location")).to_have_text(r"\\NAS\Films")
    expect(page.locator("#iso-recurse")).to_be_checked()
    click("Add folder")
    expect(page.locator("#iso-note")).to_have_text("7 of 7 sources added.")
    expect(page.locator("#iso-files .selected")).to_have_count(7)
    click("Next")
    form = page.locator("#job-settings")
    expect(form.locator("summary")).to_have_text("4 disc folders · 3 ISO files")
    expect(form.locator("[name=mode] option")).to_have_text(["Saved by disc type", "2D MKV · MakeMKV",
        "2D MKV · FFmpeg (Lossless)", "2D MKV · FFmpeg (Compressed)"])
    click("Cancel")

    click("Quality tests")
    path.fill(r"D:\Movies\Sample DVD (2024)\VIDEO_TS")
    click("Next")
    expect(form.locator("[name=mode]")).to_have_value("ffmpeg_encode")
    expect(form.locator("#queue-stereo")).to_be_hidden()
    expect(form.locator("[name=video2d_test]")).to_be_disabled()
    form.locator("[name=video2d_encoder]").select_option("cpu")
    form.locator("[name=video2d_codec]").select_option("h265")
    form.locator("[name=video2d_test_minutes]").fill("1")
    form.locator("#series-levels").fill("20,17")
    click("Add 2 tests to queue")
    expect(rows).to_have_count(2)
    expect(rows.first).to_contain_text("2D · H.265 · CPU · CRF 20")
    expect(rows.last).to_contain_text("CRF 17")
    for count in [1,0]:
        rows.last.locator("[data-queue=remove]").click()
        expect(rows).to_have_count(count)

    click("Quality tests")
    path.fill(r"D:\Movies\Sample 3D (2024)\BDMV\index.bdmv")
    click("Next")
    expect(form).to_contain_text("3D Blu-ray")
    form.locator("#series-levels").fill("20, 19")
    click("Add 2 tests to queue")
    expect(rows).to_have_count(2)
    expect(rows.first).to_contain_text("3D Blu-ray folder")
    for count in [1,0]:
        rows.last.locator("[data-queue=remove]").click()
        expect(rows).to_have_count(count)

    click("Add jobs")
    path.fill(r"D:\Movies\Sample DVD (2024)")
    path.press("Enter")
    page.locator("#iso-files button",has_text="VIDEO_TS").click()
    index = page.locator("#iso-files button",has_text="VIDEO_TS.IFO")
    index.click()
    expect(index).to_be_disabled()
    click("Add folder")
    expect(page.locator("#iso-note")).to_have_text("Already selected.")
    click("Next")
    expect(form.locator("summary")).to_have_text("1 disc folder")
    form.locator("[name=mode]").select_option("mkv")
    click("Add to queue")
    expect(rows).to_have_count(1)
    click("Edit title")
    expect(page.locator("#output-name")).to_have_value("Sample DVD (2024)")
    page.locator("#output-name").fill("Example: A Film (2024) - IMDb")
    expect(page.locator("#name-preview")).to_have_text("Example - A Film (2024)")
    click("Save title")
    expect(rows.first.locator("h3")).to_have_text("Example: A Film (2024)")
    click("Start queue")
    expect(rows.first.locator(".tag")).to_have_text("Running")
    click("Change movie")
    expect(page.locator("#movie-picker input")).to_have_value("Example: A Film (2024)")
    click("Search IMDb")
    expect(rows.first.locator("h3")).to_have_text("Sample Film (1998)")
    click("Close")
    rows.first.locator('a[href="#dashboard"]').click()
    card = page.locator('[data-drive="Folder1"]')
    expect(card.locator("h3")).to_have_text("Sample Film (1998)")
    expect(card.locator('[data-action="rename"]')).to_be_visible()
    expect(card.locator('[data-action^="eject"]')).to_have_count(0)
    card.locator('[data-action="find-movie"]').click()
    expect(page.locator("#movie-picker input")).to_have_value("Sample Film (1998)")
    expect(page.locator("#movie-results .chosen h3")).to_have_text("Sample Film (1998)")
    click("Close")
    card.locator('[data-action="cancel"]').click()
    click("Confirm")
    expect(card).to_have_count(0)
    page.locator('nav a[href="#jobs"]').click()
    expect(rows.first.locator(".tag")).to_have_text("Cancelled")
    expect(rows.first.locator("[data-queue=find-movie],[data-queue=edit-title]")).to_have_count(0)
    rows.first.locator('[data-action="job-log"]').click()
    expect(page.locator("#job-text")).to_have_value(re.compile(".*Sample DVD.*",re.S))
    page.keyboard.press("Escape")
    click("Remove")
    expect(rows).to_have_count(0)


def check_quality_series(page, click, rows):
    checks = {"Intel QSV":dict(h264_half=True,h265_half=True,h264_full=False,h265_full=True),
              "NVIDIA NVENC":dict(h264_half=True,h265_half=False,h264_full=False,h265_full=False),
              "AMD AMF":{}}

    def hardware(route):
        response = route.fetch()
        route.fulfill(response=response,json={**response.json(),"encoder_checks":checks})

    page.route("**/api/status",hardware)
    page.route("**/api/jobs",hardware)
    page.reload()
    click("Quality tests")
    page.locator("#iso-path").fill(r"\\NAS\Films\Sample 3D.iso")
    click("Next")
    form = page.locator("#job-settings")
    encoder = form.locator("[name=bd3d_encoder]")
    codec = form.locator("[name=bd3d_codec]")
    form.locator("[name=sbs]").select_option("full")
    codec.select_option("h265")
    expect(encoder.locator("option:not([hidden])")).to_have_text(["CPU","Intel QSV"])
    encoder.select_option("qsv")
    expect(codec.locator("option:not([hidden])")).to_have_text(["H.265"])
    form.locator("[name=bd3d_qsv_compat]").check()
    expect(form.locator("[name=bd3d_test]")).to_be_disabled()
    expect(form.locator("[name=bd3d_test]")).to_be_checked()
    expect(form.locator("#series-levels")).to_have_value("25, 22, 19")
    form.locator("#series-levels").fill("19 19")
    expect(form.locator("#series-values")).to_contain_text("unique")
    form.locator("#series-levels").fill("19, 17, 15")
    form.locator("[name=bd3d_test_minutes]").fill("1")
    form.locator("[name=name]").fill("Sample 3D")
    form.locator("[name=bd3d_preset]").select_option("quality")
    for width in [320,390,1280]:
        page.set_viewport_size({"width":width,"height":920})
        assert page.locator("#modal").evaluate("el => el.scrollWidth <= el.clientWidth")
    click("Add 3 tests to queue")
    expect(rows).to_have_count(3)
    for i, level in enumerate([19,17,15]):
        expect(rows.nth(i)).to_contain_text(f"Intel QSV · ICQ {level} · Quality · IDR 2 s · Test up to 1 min")
    rows.first.locator("[data-queue=edit]").click()
    expect(form.locator("[name=bd3d_qsv_compat]")).to_be_checked()
    expect(form.locator("[name=bd3d_test]")).to_be_disabled()
    expect(form.locator("[name=bd3d_icq]")).to_have_value("19")
    click("Cancel")
    page.unroute("**/api/status",hardware)
    page.unroute("**/api/jobs",hardware)
    # Match the reported queue progress, including the actual painted bar.
    sample = page.request.get(f"http://127.0.0.1:{port}/api/jobs").json()
    sample["running"] = True
    sample["jobs"][0].update(state="running",phase="Encoding 3D test",percent=85.4,eta=46,eta_step=True)
    page.route("**/api/jobs",lambda route:route.fulfill(json=sample))
    bar = rows.first.locator('[role="progressbar"]')
    expect(bar).to_have_attribute("aria-valuenow","85.4")
    expect(rows.first).to_contain_text("00:46 left in step")
    expect(rows.first).to_contain_text("85.4% · 00:46 left")
    assert bar.evaluate("""el => {
        const fill = el.firstElementChild
        const color = getComputedStyle(fill).backgroundColor
        return color !== 'rgba(0, 0, 0, 0)' && color !== getComputedStyle(el).backgroundColor &&
          Math.abs(fill.getBoundingClientRect().width / el.getBoundingClientRect().width - 0.854) < 0.005
    }""")
    page.unroute("**/api/jobs")
    expect(bar).to_have_count(0)
    for count in [2,1,0]:
        rows.last.locator("[data-queue=remove]").click()
        expect(rows).to_have_count(count)
    click("Quality tests")
    page.locator("#source-drive").click()
    expect(page.locator("#iso-picker")).to_be_hidden()
    expect(page.locator("#test-drive")).to_have_value("V")
    expect(page.locator("#test-drive option:disabled")).to_have_count(3)
    page.locator("#refresh-drives").click()
    expect(page.locator("#test-drive")).to_have_value("V")
    for width in [320,390,1280]:
        page.set_viewport_size({"width":width,"height":920})
        assert page.locator("#modal").evaluate("el => el.scrollWidth <= el.clientWidth")
    click("Next")
    expect(form).to_contain_text("Drive V:")
    expect(form.locator("[name=bd3d_test]")).to_be_disabled()
    form.locator("#series-levels").fill("21, 18")
    form.locator("[name=bd3d_half_suffix]").fill(".custom.HSBS")
    form.locator("[name=bd3d_suffix]").fill(".custom.SBS")
    click("Add 2 tests to queue")
    expect(rows).to_have_count(2)
    expect(rows.first).to_contain_text("Drive V: · 3D Blu-ray")
    rows.first.locator("[data-queue=edit]").click()
    expect(form.locator("[name=bd3d_suffix]")).to_have_value(".custom.SBS")
    expect(form.locator("[name=bd3d_half_suffix]")).to_have_value(".custom.HSBS")
    expect(form).to_contain_text("Drive V:")
    click("Cancel")
    for count in [1,0]:
        rows.last.locator("[data-queue=remove]").click()
        expect(rows).to_have_count(count)


with tempfile.TemporaryDirectory() as work, sync_playwright() as pw:
    root = Path(__file__).resolve().parents[1]
    for folder in ("app", "wwwroot"):
        shutil.copytree(root / folder, Path(work) / folder)
    (Path(work) / "install").mkdir()
    shutil.copy(root / "install" / "packages.json", Path(work) / "install")
    shutil.copy(root / "VERSION", work)
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    proc = subprocess.Popen(["ruby","app/ripstation.rb","--demo"], cwd=work, env=dict(os.environ,PORT=str(port)))
    try:
        for i in range(100):
            with socket.socket() as sock:
                if not sock.connect_ex(("127.0.0.1", port)):
                    break
            time.sleep(0.05)
        browser = pw.chromium.launch(executable_path=shutil.which("chromium"))
        try:
            smoke(browser.new_page())
        finally:
            browser.close()
    finally:
        proc.terminate()
        proc.wait(timeout=10)
