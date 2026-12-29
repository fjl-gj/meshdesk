"""Replay local handlers' responses from the Go Studio worktree tests over stdin."""
import json
import sys
import unittest

if __package__:
    from . import test_git_ui as ui
else:
    import test_git_ui as ui


class StudioWorktreeFixture(ui.StudioGitFixture):
    @classmethod
    def setUpClass(cls):
        if __name__ != '__main__':
            raise unittest.SkipTest('run via Go with MESHDESK_TEST_STUDIO_BROWSER=1')
        cls.data = json.load(sys.stdin.buffer)
        super().setUpClass()

    def setUp(self):
        super().setUp()
        p = self.page
        html = (ui.ASSETS / 'index.html').read_text(encoding='utf8')
        start = html.index('<div class="sess-shell">')
        p.evaluate('html => document.body.innerHTML = html', html[start:html.index('</section>', start)])
        p.evaluate("""fixture => {
          window.source = fixture;
          window.phase = 'before';
          window.EventSource = class {
            constructor(url) { if (url.startsWith('/local/events')) window.hub = this; }
            close() {}
          };
          const prev = fetch;
          const reply = (body, status = 200) => ({ok:status === 200, status, json:async () => structuredClone(body)});
          window.fetch = async (url, opts = {}) => {
            if (url === '/local/sync') return reply({});
            if (url === '/local/sessions') return reply({sessions:[fixture.before.session]});
            const base = '/local/sessions/' + fixture.before.session.id;
            if (url.startsWith(base + '?')) return reply(fixture[phase], phase === 'revoked' ? 403 : 200);
            if (url === base + '/git/status')
              return phase === 'before' ? reply(fixture.status) : reply(fixture.missing, 404);
            return prev(url, opts);
          };
        }""", self.data)
        p.add_script_tag(path=ui.ASSETS / 'sessions_ui.js')
        p.evaluate("""async () => {
          reconnectHubEvents();
          window.loadDesktopApprovals = () => {};
          await loadDesktopSessions();
          await openDesktopSession(source.before.session.id);
          const open = openDesktopSession;
          window.openDesktopSession = (...args) => window.reopened = open(...args);
        }""")
        self.toggle.click()
        self.cleanup.wait_for()

    def confirm_cleanup(self):
        p = self.page
        self.cleanup.click()
        p.wait_for_function('writes.length === 1')
        self.assertEqual(len(self.prompts), 1)
        self.assertIn(self.data['status']['workdir'], self.prompts[0])
        request = p.evaluate('writes[0]')
        self.assertEqual(request['method'], 'DELETE')
        self.assertEqual(request['pathname'], '/local/git/worktrees')
        return request['body']


class PendingWorktree(StudioWorktreeFixture):
    def test_pending_then_confirm(self):
        p = self.page
        self.assertTrue(self.cleanup.is_enabled())
        for state, text in [('merge', '合并'), ('notes', '备注合并'),
                            ('detached', '二分查找'), ('no-checkout', '二分查找')]:
            with self.subTest(state=state):
                status = self.data['blocked'][state]
                self.assertEqual(status['files'], [])
                self.assertFalse(status.get('worktreeReview'))
                reason = status['worktreeBlockReason']
                self.assertIn(text, reason)
                p.evaluate('status => {source.status = status; return wbRefreshGitPanel()}', status)
                self.assertTrue(self.cleanup.is_disabled())
                self.assertEqual(self.cleanup.get_attribute('title'), reason)
                self.assertIn(reason, p.locator('#wbGitBranchBar').inner_text())
                self.cleanup.evaluate('button => button.click()')
                self.assertEqual(self.prompts, [])
                self.assertEqual(p.evaluate('writes.length'), 0)

        p.evaluate('status => {source.status = status; return wbRefreshGitPanel()}', self.data['status'])
        self.assertTrue(self.cleanup.is_enabled())
        body = self.confirm_cleanup()
        self.assertEqual(body['worktreeReview'], self.data['status']['worktreeReview'])
        self.assertEqual(body['sessionId'], self.data['before']['session']['id'])
        print(json.dumps(body))


class WorktreeReceipt(StudioWorktreeFixture):
    def replay(self, mode, *, click):
        p = self.page
        body = self.confirm_cleanup()
        body['expectedTarget'].setdefault('originForm', '')
        self.assertEqual(body, self.data['form'])

        p.evaluate('mode => window.phase = mode', mode)
        if click:
            p.locator('#desktopSessList .sess-item.active').click()
        else:
            p.evaluate("hub.onmessage({data:JSON.stringify({type:'project_access_changed'})})")
        p.wait_for_function('!!window.reopened')
        p.evaluate('() => window.reopened')
        allowed = mode == 'after'
        self.assertEqual(self.toggle.is_visible(), allowed)
        if allowed:
            self.toggle.click()
            p.wait_for_function("wbGitBranchBar.textContent.includes(source.missing.error)")

        p.evaluate('pending.worktrees(200, source.receipt)')
        p.wait_for_function("!Object.keys(sessionStorage).some(k => k.startsWith('meshdesk.git.review.'))")
        retained = p.locator('#wbGitRetained')
        path = self.data['receipt']['recoveryPath']
        self.assertEqual(retained.is_visible(), allowed)
        self.assertEqual(path in retained.text_content(), allowed)
        self.assertEqual(p.evaluate("toasts.includes('已清理隔离 Worktree')"), allowed)
        self.assertNotIn(path, p.evaluate('JSON.stringify(sessionStorage)'))
        self.assertEqual(p.evaluate('writes.length'), 1)

    def test_access_refresh(self):
        self.replay('after', click=False)

    def test_reselect(self):
        self.replay('after', click=True)

    def test_reselect_after_downgrade(self):
        self.replay('limited', click=True)

    def test_reselect_after_revocation(self):
        self.replay('revoked', click=True)


if __name__ == '__main__':
    unittest.main()
