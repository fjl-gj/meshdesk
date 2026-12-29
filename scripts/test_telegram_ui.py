"""Exercise the embedded Studio integration offline, including confirmation, settings and double-clicks."""
import json
import re
import time
import unittest
from pathlib import Path
from urllib.parse import urlsplit

from playwright.sync_api import sync_playwright

if __package__:
    from .ui_browser import launch_browser
else:
    from ui_browser import launch_browser

ASSETS = Path(__file__).resolve().parents[1] / 'services/bridge/internal/server/ui_assets'


class TelegramCard(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        pw = sync_playwright().start()
        cls.addClassCleanup(pw.stop)
        cls.browser = launch_browser(pw)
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
        languages = []
        locale = 'en' if english else 'zh'

        def route(req):
            path = urlsplit(req.request.url).path
            if path == '/':
                html = (ASSETS / 'index.html').read_text(encoding='utf-8')
                card = re.search(r'<section [^>]*id="tgCard".*?</section>', html, re.S)[0]
                # Keep Studio's standards mode, theme and viewport. The actual
                # scroll container has padding and less room than a bare card.
                req.fulfill(content_type='text/html', body=(
                    html[:html.index('<title>')] + '<link href="/style.css" rel="stylesheet"></head><body>'
                    '<main class="main"><section class="panel panel-narrow active" id="panel-conn">'
                    + card + '</section></main>'
                    '<script>window.toast=()=>{};localStorage.setItem("meshdesk_lang","' + locale + '");</script>'
                    '<script src="/telegram_ui.js"></script><script src="/i18n.js"></script></body></html>'))
            elif path in ['/style.css', '/telegram_ui.js', '/i18n.js']:
                req.fulfill(path=ASSETS / path[1:])
            elif path.startswith('/local/ui/fonts/'):
                req.fulfill(path=ASSETS / 'fonts' / Path(path).name)
            elif path.startswith('/local/telegram/'):
                if req.request.method == 'POST':
                    data = json.loads(req.request.post_data)
                    if path.endswith('/language'):
                        languages.append(data['language'])
                        req.fulfill(status=204)
                        return
                    writes.append((path.split('/')[-1], data))
                    if path.endswith('/bind'):
                        status.update(state='waiting', bot='FixtureBot', settings=data['settings'],
                                      topicSupport=True, link='https://t.me/FixtureBot?start=one',
                                      qr='data:image/png;base64,AA==', expires=int(time.time()*1000)+120000)
                    elif path.endswith('/confirm'):
                        status.update(state='connected', revision='two', account='小明 · ID …2345',
                                      topicSupport=False, topicFallback=True, topicError='unsupported', topicSidebar=False)
                        status['settings'] = dict(status['settings'], topics=False)
                    elif path.endswith('/settings'):
                        status.update(settings=data['settings'], revision='three' if status['revision'] == 'two' else 'four',
                                      topicSupport=data['settings']['topics'], topicFallback=False, topicError='', topicSidebar=True)
                    elif path.endswith('/disconnect'):
                        status.update(state='idle', bot='', revision='four')
                req.fulfill(json=status)
            else:
                req.abort()

        page.route('**/*', route)
        page.goto('https://studio.test/')
        actions = page.locator('#tgActions button')
        panel = page.locator('#tgPanel')

        def assert_fits(stage):
            overflow = page.evaluate("""() => [...document.querySelectorAll(
                '.main, #tgCard, #tgActions, #tgPanel, .tg-dirs, .tg-check, .wx-qr-wrap'
            )].filter(el => el.scrollWidth > el.clientWidth + 1).map(el => el.id || el.className)""")
            self.assertEqual(overflow, [], stage)

        actions.last.wait_for()
        page.wait_for_function("document.fonts.status === 'loaded'")
        actions.last.click()
        self.assertEqual(panel.locator('input[type=password]').evaluate('el => el === document.activeElement'),
                         width > 480)
        self.assertTrue(panel.locator('#tgFollowStudio').is_checked())
        self.assertIn('Read-only chat 1' if english else '只读对话 1', panel.locator('#tgEffective').inner_text())
        self.assertFalse(panel.locator('.tg-dirs').is_visible())
        panel.locator('#tgFollowStudio').uncheck()
        self.assertTrue(panel.locator('.tg-dirs').is_visible())
        assert_fits('project selection')
        if width <= 480:
            rows = panel.locator('.tg-row .tg-check').evaluate_all(
                'items => items.map(item => item.offsetTop)')
            self.assertEqual(len(rows), 4)
            self.assertEqual(rows[0], rows[1])
            self.assertLess(rows[1], rows[2])
            self.assertEqual(rows[2], rows[3])
        submit = panel.locator('button').last
        submit.click()
        self.assertTrue(page.locator('#tgError').is_visible())
        self.assertFalse(writes)
        panel.locator('.tg-dirs input').check()
        self.assertEqual(panel.locator('img').count(), 0)
        self.assertEqual(panel.locator('#tgLanguage').input_value(), 'auto')
        self.assertTrue(panel.locator('#tgTopics').is_checked())
        panel.locator('input[type=password]').fill('fixture-token')
        other = 'zh' if english else 'en'
        page.evaluate('(lang) => setLanguage(lang)', other)
        page.evaluate('() => applyI18n()')
        # WebKit does not expose native select labels through select.innerText.
        self.assertEqual(panel.locator('#tgLanguage').input_value(), 'auto')
        self.assertEqual(panel.locator('#tgLanguage option:checked').text_content(),
                         '跟随 Studio' if english else 'Follow Studio')
        self.assertEqual(panel.locator('input[type=password]').input_value(), 'fixture-token')
        self.assertTrue(panel.locator('.tg-dirs input').is_checked())
        submit.evaluate('b => { b.click(); b.click(); }')
        # The setup form already has a BotFather link. Only the new binding
        # link confirms that the asynchronous request actually completed.
        panel.locator('a[href="https://t.me/FixtureBot?start=one"]').wait_for()
        assert_fits('pairing')
        self.assertEqual(languages, [locale, other])
        self.assertEqual(len(writes), 1)
        self.assertEqual(writes[0][1]['token'], 'fixture-token')
        self.assertEqual(writes[0][1]['settings']['language'], 'auto')
        self.assertTrue(writes[0][1]['settings']['topics'])
        page.evaluate('(lang) => setLanguage(lang)', locale)
        self.assertFalse(writes[0][1]['settings']['followStudio'])
        self.assertEqual(writes[0][1]['settings']['dirs'], [project])
        self.assertEqual(writes[0][1]['settings']['level'], 'chat')
        self.assertNotIn('fixture-token', page.content())
        status.update(state='confirm', account='小明 <img src=x> · ID 12345', candidate='proof')
        page.evaluate('window.loadTelegramStatus()')
        self.assertIn('ID 12345', panel.locator('bdi').inner_text())
        assert_fits('account confirmation')
        self.assertEqual(panel.locator('img').count(), 0)
        panel.locator('button').click()
        actions.nth(2).wait_for()
        assert_fits('connected')
        self.assertEqual(writes[-1], ('confirm', {'candidate': 'proof'}))
        self.assertEqual(languages, [locale, other, locale])
        self.assertIn('小明 · ID …2345', page.locator('#tgMeta').inner_text())
        self.assertIn('BotFather', panel.locator('.tg-warning').inner_text())
        self.assertIn('automatic setup' if english else '暂不支持自动开启', panel.locator('.tg-warning').inner_text())
        self.assertIn('Enable topics' if english else '开启独立话题', panel.inner_text())
        page.once('dialog', lambda dialog: dialog.dismiss())
        panel.locator('button').click()
        self.assertEqual(len(writes), 2)
        page.once('dialog', lambda dialog: dialog.accept())
        panel.locator('button').click()
        panel.locator('.tg-warning').wait_for(state='detached')
        self.assertEqual(writes[-1][1]['revision'], 'two')
        self.assertTrue(writes[-1][1]['settings']['topics'])
        self.assertEqual(writes[-1][1]['settings']['dirs'], [project])
        self.assertIn('Topics' if english else '独立话题', page.locator('#tgMeta').inner_text())
        self.assertIn('sidebar enabled' if english else '侧栏已开启', page.locator('#tgMeta').inner_text())
        self.assertEqual(panel.locator('.tg-row:not(.tg-options)').evaluate('el => getComputedStyle(el).display'), 'flex')
        status.update(topicError='sidebar',topicSidebar=False)
        status['projects'].append(dict(dir='/tmp/view',access='view'))
        page.evaluate('window.loadTelegramStatus()')
        self.assertIn('Retry sidebar' if english else '重试开启侧栏', panel.inner_text())
        self.assertIn('Topics still work' if english else '独立话题仍可使用', panel.locator('.tg-warning').inner_text())
        self.assertNotIn('Private chat' if english else '普通私聊', page.locator('#tgMeta').inner_text())
        actions.last.click()
        panel.locator('#tgFollowStudio').check()
        self.assertFalse(panel.locator('.tg-dirs').is_visible())
        panel.locator('#tgLevel').select_option('control')
        self.assertIn('View only 1' if english else '仅查看 1', panel.locator('#tgEffective').inner_text())
        self.assertIn('Control 1' if english else '可控制 1', panel.locator('#tgEffective').inner_text())
        panel.locator('#tgLevel').select_option('view')
        self.assertIn('View only 2' if english else '仅查看 2', panel.locator('#tgEffective').inner_text())
        panel.locator('#tgLanguage').select_option(other)
        assert_fits('settings')
        panel.locator('button').last.click()
        actions.nth(2).wait_for()
        self.assertTrue(writes[-1][1]['settings']['followStudio'])
        self.assertEqual(writes[-1][1]['settings']['dirs'], [])
        self.assertEqual(writes[-1][1]['settings']['level'], 'view')
        self.assertEqual(writes[-1][1]['settings']['language'], other)
        self.assertEqual(writes[-1][1]['revision'], 'three')
        page.once('dialog', lambda dialog: dialog.dismiss())
        actions.first.click()
        self.assertEqual(len(writes), 4)
        page.once('dialog', lambda dialog: dialog.accept())
        actions.first.click()
        page.wait_for_function("document.querySelectorAll('#tgActions button').length===1")
        self.assertEqual(writes[-1], ('disconnect', {'revision': 'four'}))
        self.assertFalse(errors)

    def test_studio_project_mode(self):
        page = self.browser.new_page()
        self.addCleanup(page.close)
        markup = (ASSETS / 'index.html').read_text(encoding='utf-8')
        field = re.search(r'<select id="sessionAccess".*?</select>', markup, re.S)[0]
        js = (ASSETS / 'app.js').read_text(encoding='utf-8')
        handler = js[js.index('function renderSessionAccess('):js.index('function renderProjectAccess(')]
        page.set_content(field)
        page.add_script_tag(content="""
            window.posts = [];
            window.toast = window.loadState = () => {};
            window.fetch = async (url, req) => {
                const body = JSON.parse(req.body);
                posts.push([url, body.mode]);
                return {ok:true, json:async () => body};
            };
        """ + handler)
        page.evaluate("renderSessionAccess('manual')")
        mode = page.locator('#sessionAccess')
        mode.select_option('chat')
        page.once('dialog', lambda dialog: dialog.dismiss())
        mode.select_option('control')
        self.assertEqual(mode.input_value(), 'chat')
        page.once('dialog', lambda dialog: dialog.accept())
        mode.select_option('control')
        mode.select_option('manual')
        self.assertEqual(page.evaluate("posts"), [['/local/session-access', m] for m in ('chat', 'control', 'manual')])

    def test_language_sync_without_opening_devices(self):
        page = self.browser.new_page(locale='zh-CN')
        self.addCleanup(page.close)
        page.set_default_timeout(5000)
        sent = []

        def route(req):
            path = urlsplit(req.request.url).path
            if path == '/':
                req.fulfill(content_type='text/html', body=(
                    '<body><main id="panel-conn"></main><script src="/telegram_ui.js"></script>'
                    '<script src="/i18n.js"></script></body>'))
            elif path in ['/telegram_ui.js', '/i18n.js']:
                req.fulfill(path=ASSETS / path[1:])
            elif path.startswith('/local/telegram/'):
                sent.append((path, req.request.post_data_json))
                req.fulfill(status=204)
            else:
                req.abort()

        page.route('**/*', route)
        with page.expect_response('**/local/telegram/language'):
            page.goto('https://studio.test/')
        with page.expect_response('**/local/telegram/language'):
            page.evaluate('() => { setLanguage("en"); setLanguage("zh"); setLanguage("en"); applyI18n(); }')
        self.assertEqual(sent, [('/local/telegram/language', {'language': tag}) for tag in ['zh', 'en']])

    def test_english(self):
        self.exercise(True, 960)

    def test_chinese_narrow(self):
        self.exercise(False, 390)

    def test_english_narrow(self):
        self.exercise(True, 390)

    def test_chinese_wide(self):
        self.exercise(False, 960)


if __name__ == '__main__':
    unittest.main()
