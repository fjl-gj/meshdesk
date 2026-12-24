"""Exercise the embedded Studio integration offline, including confirmation, settings and double-clicks."""
import json
import os
import re
import time
import unittest
from pathlib import Path
from urllib.parse import urlsplit

from playwright.sync_api import sync_playwright

ASSETS = Path(__file__).resolve().parents[1] / 'services/bridge/internal/server/ui_assets'


class TelegramCard(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        pw = sync_playwright().start()
        cls.addClassCleanup(pw.stop)
        chrome = os.environ.get('MESHDESK_TEST_CHROME')
        cls.browser = pw.chromium.launch(executable_path=chrome) if chrome else pw.webkit.launch()
        cls.addClassCleanup(cls.browser.close)

    def exercise(self, english, width):
        page = self.browser.new_page(viewport={'width': width, 'height': 840})
        self.addCleanup(page.close)
        page.set_default_timeout(6000)
        errors = []
        page.on('pageerror', lambda exc: errors.append(str(exc)))
        project = '/tmp/very-long-project-' + 'a' * 95 + '<img src=x>'
        status = dict(state='idle', revision='one', projects=[dict(dir=project, access='control')])
        writes = []

        def route(req):
            path = urlsplit(req.request.url).path
            if path == '/':
                html = (ASSETS / 'index.html').read_text(encoding='utf-8')
                card = re.search(r'<section [^>]*id="tgCard".*?</section>', html, re.S)[0]
                req.fulfill(content_type='text/html', body=(
                    '<meta charset="utf-8"><link href="/style.css" rel="stylesheet">'
                    '<main id="panel-conn" class="active">' + card + '</main>'
                    '<script>window.toast=()=>{};window.t=(zh,en)=>' + ('en' if english else 'zh') +
                    ';</script><script src="/telegram_ui.js"></script>'))
            elif path in ['/style.css', '/telegram_ui.js']:
                req.fulfill(path=ASSETS / path[1:])
            elif path.startswith('/local/telegram/'):
                if req.request.method == 'POST':
                    data = json.loads(req.request.post_data)
                    writes.append((path.split('/')[-1], data))
                    if path.endswith('/bind'):
                        status.update(state='waiting', bot='FixtureBot', settings=data['settings'],
                                      topicSupport=True, link='https://t.me/FixtureBot?start=one',
                                      qr='data:image/png;base64,AA==', expires=int(time.time()*1000)+120000)
                    elif path.endswith('/confirm'):
                        status.update(state='connected', revision='two')
                    elif path.endswith('/settings'):
                        status.update(settings=data['settings'], revision='three')
                    elif path.endswith('/disconnect'):
                        status.update(state='idle', bot='', revision='four')
                req.fulfill(json=status)
            else:
                req.abort()

        page.route('**/*', route)
        page.goto('https://studio.test/')
        actions = page.locator('#tgActions button')
        panel = page.locator('#tgPanel')
        actions.last.click()
        submit = panel.locator('button').last
        submit.click()
        self.assertTrue(page.locator('#tgError').is_visible())
        self.assertFalse(writes)
        panel.locator('.tg-dirs input').check()
        self.assertEqual(panel.locator('img').count(), 0)
        panel.locator('input[type=password]').fill('fixture-token')
        submit.evaluate('b => { b.click(); b.click(); }')
        panel.locator('a').wait_for()
        self.assertEqual(len(writes), 1)
        self.assertEqual(writes[0][1]['settings']['dirs'], [project])
        self.assertEqual(writes[0][1]['settings']['level'], 'chat')
        self.assertNotIn('fixture-token', page.content())
        status.update(state='confirm', account='@account · 42', candidate='proof')
        page.evaluate('window.loadTelegramStatus()')
        panel.locator('button').click()
        actions.nth(2).wait_for()
        self.assertEqual(writes[-1], ('confirm', {'candidate': 'proof'}))
        actions.last.click()
        panel.locator('select').select_option('view')
        self.assertLessEqual(page.locator('#tgCard').evaluate('el => el.scrollWidth - el.clientWidth'), 1)
        panel.locator('button').last.click()
        actions.nth(2).wait_for()
        self.assertEqual(writes[-1][1]['settings']['level'], 'view')
        self.assertEqual(writes[-1][1]['revision'], 'two')
        page.once('dialog', lambda dialog: dialog.dismiss())
        actions.first.click()
        self.assertEqual(len(writes), 3)
        page.once('dialog', lambda dialog: dialog.accept())
        actions.first.click()
        page.wait_for_function("document.querySelectorAll('#tgActions button').length===1")
        self.assertEqual(writes[-1], ('disconnect', {'revision': 'three'}))
        self.assertFalse(errors)

    def test_english(self):
        self.exercise(True, 960)

    def test_chinese_narrow(self):
        self.exercise(False, 390)


if __name__ == '__main__':
    unittest.main()
