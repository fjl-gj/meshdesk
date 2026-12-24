"""Offline PWA layout checks. Run with Playwright WebKit and no real camera."""
import os
import unittest
from pathlib import Path
from urllib.parse import urlsplit

from playwright.sync_api import sync_playwright

ROOT = Path(__file__).resolve().parents[1] / "apps" / "web"
ORIGIN = "https://pwa.test"
PORTRAIT = {"width": 430, "height": 932}
LANDSCAPE = {"width": 932, "height": 430}


def serve(route):
    path = urlsplit(route.request.url).path.lstrip("/") or "index.html"
    file = (ROOT / path).resolve()
    if file.is_relative_to(ROOT) and file.is_file():
        mime = {".js": "text/javascript", ".html": "text/html",
                ".css": "text/css"}.get(file.suffix)
        route.fulfill(path=file, content_type=mime)
    else:
        route.fulfill(json={"authenticated": False, "hosts": []})


class PWALayout(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        driver = sync_playwright().start()
        cls.addClassCleanup(driver.stop)
        chrome = os.environ.get("MESHDESK_TEST_CHROME")
        cls.browser = (driver.chromium.launch(executable_path=chrome) if chrome
                       else driver.webkit.launch())
        cls.addClassCleanup(cls.browser.close)

    def setUp(self):
        self.page = page = self.browser.new_page(
            viewport=PORTRAIT, is_mobile=True, has_touch=True,
            user_agent="Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 Mobile Safari/604.1",
            service_workers="block",
        )
        self.addCleanup(page.close)
        self.errors = []
        page.on("pageerror", lambda err: self.errors.append(str(err)))
        page.set_default_timeout(20000)
        page.route("**/*", serve)
        page.add_init_script("""
          localStorage.setItem('meshdesk_a2hs_dismissed_at', Date.now());
          window.stopped = 0;
          const stream = { getTracks: () => [{stop: () => window.stopped++}] };
          Object.defineProperty(navigator, 'mediaDevices', {value:{
            getUserMedia: () => window.holdCamera
              ? new Promise(resolve => window.grant = () => resolve(stream))
              : Promise.resolve(stream)
          }});
          Object.defineProperty(HTMLVideoElement.prototype, 'srcObject', {writable:true});
          HTMLVideoElement.prototype.play = async function() {
            if (getComputedStyle(this.parentElement.parentElement).display === 'none')
              throw new Error('Hidden video');
            this.dataset.playing = 'yes';
          };
        """)
        page.goto(ORIGIN)
        page.wait_for_selector("#btnScanOrb")

    def tearDown(self):
        self.assertEqual(self.errors, [])

    def test_safe_areas_keep_navigation_out_of_the_scroll_pane(self):
        page = self.page
        page.click('.dock-btn[data-tab="sessions"]')
        for size, top, bottom, side in [(PORTRAIT, 59, 34, 0), (LANDSCAPE, 0, 21, 59),
                                        ({"width": 320, "height": 568}, 20, 0, 0)]:
            page.set_viewport_size(size)
            page.evaluate("""([top,bottom,side]) => {
              const style = document.documentElement.style;
              style.setProperty('--safe-top', top + 'px');
              style.setProperty('--safe-bottom', bottom + 'px');
              style.setProperty('--safe-side', side + 'px');
            }""", [top, bottom, side])
            page.wait_for_function("h => Math.abs(document.querySelector('#mainShell').clientHeight - h) < 2",
                                   arg=size["height"])
            header = page.locator("#tab-sessions .apk-bar").bounding_box()
            pane = page.locator("#sessionsRoot").bounding_box()
            dock = page.locator("#bottomDock").bounding_box()
            self.assertAlmostEqual(header["y"], top, delta=1)
            self.assertGreaterEqual(header["x"], side)
            self.assertLessEqual(pane["y"] + pane["height"], dock["y"])
            self.assertLessEqual(dock["y"] + dock["height"], size["height"] - bottom)
        page.evaluate("document.querySelector('#a2hsBanner').style.display = 'flex'")
        banner = page.locator("#a2hsBanner").bounding_box()
        self.assertAlmostEqual(banner["y"] + banner["height"],
                               page.locator("#tab-sessions .apk-bar").bounding_box()["y"], delta=1)

    def test_keyboard_keeps_composer_and_terminal_inside_visual_viewport(self):
        page = self.page
        page.evaluate("""() => {
          const vv = window.visualViewport;
          Object.defineProperty(vv, 'height', {value: 395, configurable:true});
          Object.defineProperty(vv, 'offsetTop', {value: 52, configurable:true});
          vv.dispatchEvent(new Event('resize'));
          vv.dispatchEvent(new Event('scroll'));
        }""")
        page.wait_for_function("document.getElementById('mainShell').clientHeight === 395")
        for view, control in [("#chatView", "#chatInput"), ("#termView", "#termForm")]:
            page.eval_on_selector(view, "el => el.classList.add('open')")
            rect = page.locator(control).bounding_box()
            self.assertGreaterEqual(rect["y"], 52)
            self.assertLessEqual(rect["y"] + rect["height"], 447)
            self.assertEqual(page.locator(view).bounding_box()["y"], 52)
            page.eval_on_selector(view, "el => el.classList.remove('open')")
        page.evaluate("""() => {
          delete visualViewport.height;
          delete visualViewport.offsetTop;
          visualViewport.dispatchEvent(new Event('resize'));
        }""")
        page.wait_for_function("document.getElementById('mainShell').clientHeight === 932")

    def test_camera_and_guide_have_the_same_center(self):
        page = self.page
        page.click("#btnScanOrb")
        page.wait_for_selector('#qrVideo[data-playing=yes]')
        for size in (PORTRAIT, LANDSCAPE, {"width": 320, "height": 568}):
            page.set_viewport_size(size)
            video, frame, guide = (page.locator(s).bounding_box()
                                   for s in ["#qrVideo", ".qr-cam-box", ".qr-reticle"])
            self.assertEqual(frame, video)
            self.assertAlmostEqual(video["height"], video["width"], delta=1)
            self.assertGreaterEqual(guide["width"], 110)
            for axis, extent in [("x", "width"), ("y", "height")]:
                self.assertAlmostEqual(video[axis] + video[extent] / 2,
                                       guide[axis] + guide[extent] / 2, delta=1)
            self.assertEqual(page.eval_on_selector("#qrVideo", "v => getComputedStyle(v).objectFit"), "cover")
        page.click("#btnStopQr")
        self.assertEqual(page.evaluate("stopped"), 1)
        self.assertTrue(page.is_hidden("#qrCamWrap"))

    def test_late_camera_permission_cannot_reopen_dismissed_sheet(self):
        page = self.page
        page.evaluate("window.holdCamera = true")
        page.click("#btnScanOrb")
        page.wait_for_function("!!window.grant")
        page.click('[data-close="pairModal"]')
        page.evaluate("grant()")
        page.wait_for_function("window.stopped === 1")
        self.assertTrue(page.is_hidden("#qrCamWrap"))
        self.assertIsNone(page.eval_on_selector("#qrVideo", "v => v.srcObject"))


if __name__ == "__main__":
    unittest.main()
