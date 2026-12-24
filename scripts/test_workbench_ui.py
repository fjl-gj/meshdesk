"""Confirm Git restore scope in the actual Studio UI without touching a repository."""
import json
import os
import unittest
from pathlib import Path
from urllib.parse import urlsplit

from playwright.sync_api import sync_playwright

ASSETS = Path(__file__).resolve().parents[1] / 'services/bridge/internal/server/ui_assets'


class Workbench(unittest.TestCase):
    def setUp(self):
        pw = sync_playwright().start()
        self.addCleanup(pw.stop)
        chrome = os.environ.get('MESHDESK_TEST_CHROME')
        browser = pw.chromium.launch(executable_path=chrome) if chrome else pw.webkit.launch()
        self.addCleanup(browser.close)
        self.page = page = browser.new_page(viewport={'width': 740, 'height': 620})
        self.addCleanup(page.close)
        page.set_default_timeout(5000)

    def test_desktop_stream_recovery(self):
        page = self.page
        page.route('**/*', lambda r: r.fulfill(body='<meta charset="utf-8">', content_type='text/html'))
        page.goto('https://studio.test/')
        page.set_content('<div id="deskChatTitle"></div><div id="deskChatAvatar"></div>'
                         '<div id="deskChatMeta"></div><div id="deskChatMsgs"></div>')
        page.evaluate("""() => {
          window.views = [];
          window.EventSource = class {
            constructor(url) { if (url.includes('/stream')) window.stream = this; }
            close() { this.closed = true; }
          };
          window.fetch = async url => {
            const id = url.split('?')[0].split('/').pop();
            views.push(id);
            return {ok:true, json:async()=>({session: {id, title:id, messages:views.length===1 ? [] :
              [{role:'assistant',content:'complete ' + id}]}, hasLiveRun:views.length===1})};
          };
        }""")
        page.add_script_tag(path=ASSETS / 'sessions_ui.js')
        page.evaluate("openDesktopSession('A')")
        page.evaluate("""() => {
          const send = evt => stream.onmessage({data: JSON.stringify(evt)});
          send({type:'delta',seq:1,through:3,text:'partial'});
          send({type:'done',seq:5});
        }""")
        page.wait_for_function("document.querySelector('#deskChatMsgs').innerText.includes('complete A')")
        self.assertEqual(page.evaluate('views'), ['A','A'])
        page.evaluate("openDesktopSession('B')")
        page.evaluate("stream.onmessage({data:JSON.stringify({type:'delta',seq:4,text:'stale'})})")
        self.assertEqual(page.locator('#deskChatMsgs').inner_text(), 'complete B')

    def test_restore_confirmation(self):
        page = self.page
        errors, writes, previews = [], [], []
        page.on('pageerror', lambda exc: errors.append(str(exc)))
        plan = dict(version='t:w:i', changed=['<img src=x>', 'second.txt'],
                    added=['new.txt'], staged=['staged.txt'])

        def route(req):
            path = urlsplit(req.request.url).path
            if path == '/':
                req.fulfill(content_type='text/html', body=(
                    '<meta charset="utf-8"><link href="/style.css" rel="stylesheet">'
                    '<script src="/workbench_ui.js"></script>'
                    '<script>window.wbRefreshGitPanel=window.wbLoadCheckpoints=()=>{};'
                    'window.showToast=msg=>window.toastText=msg;</script>'))
            elif path in ['/style.css', '/workbench_ui.js']:
                req.fulfill(path=ASSETS / path[1:])
            elif path.startswith('/local/ui/fonts/'):
                req.fulfill(path=ASSETS / 'fonts' / Path(path).name)
            elif path == '/local/keep-awake':
                req.fulfill(json={})
            elif path == '/local/sessions/A/checkpoints/preview':
                previews.append(json.loads(req.request.post_data))
                req.fulfill(json=plan)
            elif path == '/local/sessions/A/checkpoints/revert':
                writes.append(json.loads(req.request.post_data))
                req.fulfill(json={'ok': True, 'backup': 'backup-ref'})
            else:
                errors.append(path)
                req.abort()

        page.route('**/*', route)
        page.goto('https://studio.test/')
        start = "() => wbRevertCheckpoint('ref')"
        page.evaluate("onWorkbenchSessionChange({id:'A',projectAccess:'read'})")
        page.evaluate(start)
        self.assertEqual(previews, [])
        page.evaluate("onWorkbenchSessionChange({id:'A',projectAccess:'control'})")
        page.evaluate(start)
        dialog = page.locator('dialog[open]')
        self.assertEqual(dialog.locator('img').count(), 0)
        for name in ['<img src=x>', 'new.txt', 'staged.txt']:
            self.assertIn(name, dialog.text_content())
        dialog.locator('[value=selected]').click()
        self.assertIn('勾选', page.evaluate('toastText'))
        prompts = []

        def reject(d):
            prompts.append(d.message)
            d.dismiss()

        page.once('dialog', reject)
        dialog.locator('[value=full]').click()
        self.assertIn('移除 1', prompts[0])
        self.assertEqual(writes, [])
        dialog.locator('input').nth(1).check()
        page.once('dialog', lambda d: d.accept())
        dialog.locator('[value=selected]').click()
        page.wait_for_function("window.toastText.includes('已恢复')")
        self.assertEqual(writes, [dict(ref='ref', mode='selected', version='t:w:i', paths=['second.txt'])])
        page.evaluate(start)
        page.evaluate("onWorkbenchSessionChange({id:'B',projectAccess:'control'})")
        dialog.locator('[value=overlay]').click()
        self.assertEqual(dialog.count(), 0)
        self.assertEqual(len(writes), 1)
        self.assertEqual(errors, [])


if __name__ == '__main__':
    unittest.main()
