"""Replay the local handlers' responses from TestStudioWorktreeReceipt over stdin."""
import json
import sys
import unittest

if __package__:
    from . import test_git_ui as ui
else:
    import test_git_ui as ui


class WorktreeReceipt(ui.StudioGitFixture):
    @classmethod
    def setUpClass(cls):
        if __name__ != '__main__':
            raise unittest.SkipTest('run via TestStudioWorktreeReceipt with MESHDESK_TEST_STUDIO_BROWSER=1')
        cls.data = json.load(sys.stdin.buffer)
        super().setUpClass()

    def replay(self, mode, *, click):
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
            const base = '/local/sessions/' + fixture.form.sessionId;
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
          await openDesktopSession(source.form.sessionId);
          const open = openDesktopSession;
          window.openDesktopSession = (...args) => window.reopened = open(...args);
        }""")
        self.toggle.click()
        self.cleanup.click()
        p.wait_for_function('writes.length === 1')
        request = p.evaluate('writes[0]')
        self.assertEqual(request['method'], 'DELETE')
        self.assertEqual(request['pathname'], '/local/git/worktrees')
        body = request['body']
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
