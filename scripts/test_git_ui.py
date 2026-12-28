"""Offline Studio Git interactions. Use the real drawer and defer simulated replies."""
import json
import unittest
from pathlib import Path

from playwright.sync_api import sync_playwright

if __package__:
    from .ui_browser import launch_browser
else:
    from ui_browser import launch_browser

ASSETS = Path(__file__).resolve().parents[1] / 'services/bridge/internal/server/ui_assets'
TARGET = dict(providerId='codex', workdir='/one/app', originForm='desktop',
              canonicalSessionId='canonical', projectAccess='control')
WORKTREE = dict(TARGET, workdir='/one/.meshdesk-worktrees/topic')


class StudioGit(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        pw = sync_playwright().start()
        cls.addClassCleanup(pw.stop)
        cls.browser = launch_browser(pw)
        cls.addClassCleanup(cls.browser.close)

    def setUp(self):
        self.page = p = self.browser.new_page(service_workers='block')
        self.addCleanup(p.close)
        p.set_default_timeout(8000)
        self.errors, self.prompts = [], []
        p.on('pageerror', lambda error: self.errors.append(str(error)))

        def confirm(dialog):
            self.prompts.append(dialog.message)
            dialog.accept()

        p.on('dialog', confirm)
        html = (ASSETS / 'index.html').read_text(encoding='utf8')
        toggle = next(line for line in html.splitlines() if 'id="deskDiffToggleBtn"' in line)
        start = html.index('<aside class="wb-diff-drawer')
        fixture = '<meta charset="utf-8">' + toggle + html[start:html.index('</aside>', start) + 8]
        p.route('**/*', lambda r: r.fulfill(content_type='text/html', body=fixture)
                if r.request.url == 'https://studio.test/' else r.abort())
        p.goto('https://studio.test/')
        p.add_style_tag(path=ASSETS / 'style.css')
        p.evaluate("""() => {
          window.writes = []; window.diffs = []; window.toasts = []; window.pending = {};
          window.reads = [];
          window.showToast = msg => toasts.push(msg);
          window.fetch = async (url, options = {}) => {
            const {pathname,searchParams} = new URL(url,location.href);
            if (pathname === '/local/keep-awake') return {json:async()=>({})};
            const action = pathname.split('/').pop();
            const reply = (status,body) => ({ok:status===200,status,json:async()=>body});
            if (action === 'status') {
              const copy = structuredClone(snapshot);
              if (!window.holdStatus) return reply(200, copy);
              window.holdStatus = false;
              return new Promise(resolve => reads.push((status=200,patch={}) =>
                resolve(reply(status,{...copy,...patch}))));
            }
            if (action === 'checkpoints' && !options.method) return reply(200,{checkpoints:[]});
            if (action === 'diff') {
              diffs.push({pathname, query:Object.fromEntries(searchParams)});
              if (!window.holdDiff) return reply(200,{diff:'+'+searchParams.get('path')});
            } else {
              writes.push({pathname,method:options.method,body:JSON.parse(options.body)});
            }
            return new Promise(resolve => pending[action]=(status,body)=>resolve(reply(status,body)));
          };
        }""")
        p.add_script_tag(path=ASSETS / 'workbench_ui.js')
        self.toggle = p.locator('#deskDiffToggleBtn')
        self.rows = p.locator('#wbGitFileList .wb-file-row')
        self.discard = self.rows.locator('button')
        self.diff = p.locator('#wbGitDiffCode')
        self.message = p.locator('#wbCommitMsg')
        self.commit = p.locator('#wbCommitBtn')
        self.note = p.locator('#wbGitRecovery')
        self.ack = self.note.locator('button')
        self.cleanup = p.locator('#wbGitBranchBar button')
        self.refresh = p.locator('[title="刷新当前面板"]')

    def tearDown(self):
        self.assertEqual(self.errors, [])

    def open_project(self, files, target=TARGET):
        # Reuse the alias and canonical id so a project change alone must
        # invalidate the old file list and all outstanding callbacks.
        self.page.evaluate("""([files,target]) => {
          window.snapshot = {isGitRepo:true, workdir:target.workdir, files, branch:'develop',
                             isWorktree:target.workdir.includes('/.meshdesk-worktrees/')};
          onWorkbenchSessionChange({...target,id:'alias',expectedTarget:target});
        }""", [files, target])
        self.toggle.click()
        self.rows.first.wait_for()

    def partial_worktree_write(self, action='commit'):
        self.open_project([dict(path='a', version='before')], WORKTREE)
        self.message.fill('first')
        (self.commit if action == 'commit' else self.discard.first).click()
        self.page.evaluate("""action => {
          snapshot.files[0].version='after';
          pending[action](409,{status:'partial',error:'inspect original'});
        }""", action)
        self.rows.first.wait_for()
        self.assertIn('inspect original', self.note.text_content())
        self.assertTrue(self.commit.is_disabled())
        self.assertTrue(self.discard.first.is_disabled())

    def assert_checkpoint_blocked(self, count):
        p = self.page
        p.locator('#wbTabCp').click()
        p.locator('[onclick="wbCreateCheckpoint()"]').click()
        p.evaluate("() => { wbRevertCheckpoint('ref'); }")
        self.assertEqual(p.evaluate('writes.length'), count)
        self.assertIn('核对', p.evaluate('toasts.at(-1)'))
        p.locator('#wbTabDiff').click()
        self.rows.first.wait_for()
        self.assertTrue(self.note.is_visible())
        self.assertTrue(self.commit.is_disabled())
        self.assertTrue(self.discard.first.is_disabled())

    def test_failed_acknowledgement_keeps_workspace_blocked_until_explicit_retry(self):
        p = self.page
        for i, (action, code, patch) in enumerate([
            ('commit', 503, dict(error='offline')),
            ('discard', 503, dict(error='offline')),
            ('commit', 200, dict(workdir='/other')),
            ('commit', 200, dict(isGitRepo=False, files=[])),
            ('commit', 200, dict(files=None)),
            ('commit', 200, dict(files=[dict(version='missing-path')])),
        ], 1):
            with self.subTest(action=action, status=code, response=patch):
                if i > 1:
                    self.toggle.click()
                self.partial_worktree_write(action)
                p.evaluate("window.holdStatus=true")
                self.ack.click()
                p.evaluate("args => reads.shift()(...args)", [code, patch])
                self.assertTrue(self.note.is_visible())
                self.assertTrue(self.ack.is_disabled())
                self.assertTrue(self.commit.is_disabled())
                self.assertEqual(self.rows.count(), 0)
                self.assertEqual(self.cleanup.count(), 0)
                # A successful ordinary refresh cannot finish a failed acknowledgement.
                self.assert_checkpoint_blocked(i)
                self.ack.click()
                self.rows.first.wait_for()
                self.assertTrue(self.note.is_hidden())
                self.assertTrue(self.commit.is_enabled())
                self.assertEqual(p.evaluate('writes.length'), i)

    def test_cleanup_and_checkpoints_wait_for_reviewed_status(self):
        p = self.page
        self.partial_worktree_write()
        self.assert_checkpoint_blocked(1)
        for button in (self.refresh, self.ack):
            p.evaluate('window.holdStatus=true')
            button.click()
            self.assertTrue(self.ack.is_disabled())
            self.assertEqual(self.cleanup.count(), 0)
            p.evaluate("() => { wbCommitAll(); wbCreateCheckpoint(); wbRevertCheckpoint('ref'); }")
            self.assertEqual(p.evaluate('writes.length'), 1)
            if button is self.refresh:
                p.evaluate("reads.shift()(503,{error:'offline'})")
                self.assertTrue(self.ack.is_disabled())
                self.assert_checkpoint_blocked(1)
        p.evaluate("reads.shift()(200,{files:[]})")
        self.cleanup.wait_for()
        self.assertTrue(self.note.is_hidden())
        self.assertTrue(self.cleanup.is_enabled())
        self.assertEqual(p.evaluate('writes.length'), 1)
        self.assertEqual(self.prompts, [])

    def test_late_review_response_cannot_unlock_another_view(self):
        p = self.page
        files = [dict(path='a', version='latest')]
        self.partial_worktree_write('discard')
        for change in ['refresh', 'project', 'sibling', 'origin', 'chat']:
            with self.subTest(change=change):
                p.evaluate("window.holdStatus=true")
                self.ack.click()
                if change == 'refresh':
                    self.refresh.click()
                    self.rows.first.wait_for()
                elif change == 'chat':
                    p.evaluate("""t => onWorkbenchSessionChange({...t,id:'alias',expectedTarget:t})""",
                               dict(WORKTREE, projectAccess='chat'))
                    self.assertTrue(self.toggle.is_hidden())
                    self.assertTrue(self.note.is_hidden())
                else:
                    target = {'project': TARGET, 'sibling': dict(WORKTREE, canonicalSessionId='other'),
                              'origin': dict(WORKTREE, originForm='cli')}[change]
                    self.open_project(files, target)
                    self.assertNotIn('inspect original', self.note.text_content())
                    if change == 'project':
                        self.assertTrue(self.commit.is_enabled())
                    else:
                        self.assert_checkpoint_blocked(1)
                if change != 'refresh':
                    self.open_project(files, WORKTREE)
                # Even going back to the original project cannot revive its stale callback.
                p.evaluate('reads.shift()(200,{files:[]})')
                self.assertIn('inspect original', self.note.text_content())
                self.assertTrue(self.commit.is_disabled())
                self.assertTrue(self.discard.first.is_disabled())
                self.assertEqual(p.evaluate('writes.length'), 1)
        self.ack.click()
        self.assertTrue(self.commit.is_enabled())
        self.discard.first.click()
        self.assertEqual(p.evaluate('writes[1].body.version'), 'latest')

    def test_cleanup_only_for_fresh_clean_worktree_without_force(self):
        p = self.page
        self.open_project([dict(path='a', version='dirty')], WORKTREE)
        self.assertTrue(self.cleanup.is_disabled())
        self.assertIn('未提交', self.cleanup.get_attribute('title'))
        self.cleanup.evaluate("el => el.dispatchEvent(new MouseEvent('click'))")
        p.evaluate("snapshot.files=[]; wbRefreshGitPanel(false)")
        self.cleanup.evaluate("el => {window.staleCleanup=el}")
        self.refresh.click()
        p.evaluate('staleCleanup.click()')
        self.assertEqual(p.evaluate('writes'), [])
        self.assertEqual(self.prompts, [])
        self.cleanup.evaluate("el => {window.repeatCleanup=el}")
        self.cleanup.click()
        p.evaluate("() => { repeatCleanup.click(); wbCreateCheckpoint(); }")
        self.assertEqual(len(self.prompts), 1)
        self.assertIn(WORKTREE['workdir'], self.prompts[0])
        self.assertEqual(p.evaluate('writes'), [
            dict(method='DELETE', pathname='/local/git/worktrees', body=dict(
                sessionId='alias', worktreePath=WORKTREE['workdir'], workdir='/one', expectedTarget=WORKTREE))])
        # An edit after status was read must not trigger a forced retry.
        p.evaluate("""snapshot.files=[{path:'new',version:'dirty'}];
                      pending.worktrees(409,{error:'worktree has changed'})""")
        self.rows.first.wait_for()
        self.assertTrue(self.cleanup.is_disabled())
        self.assertIn('worktree has changed', p.evaluate('toasts'))
        self.assertEqual(p.evaluate('writes.length'), 1)

    def test_exact_paths_in_list_diff_and_discard(self):
        p = self.page
        paths = ['doc', ' doc', 'doc ', 'a b', 'a  b', 'dir/ a', 'dir/it\'s "#&?+<img>.md']
        files = [dict(path=path, version=f'v{i}', status='M') for i, path in enumerate(paths)]
        files[-1].update(status='A', untracked=True)
        self.open_project(files)
        labels = self.rows.locator('.wb-fpath')
        expected = [json.dumps(path) if i in (1, 2, 5, 6) else path for i, path in enumerate(paths)]
        self.assertEqual(labels.all_text_contents(), expected)
        self.assertEqual(labels.nth(4).evaluate('el=>getComputedStyle(el).whiteSpace'), 'pre')
        for i, path in enumerate(paths):
            labels.nth(i).click()
            self.assertEqual(self.diff.text_content(), '+' + path)
            self.assertEqual(p.evaluate('diffs.at(-1)'), dict(pathname='/local/sessions/alias/git/diff',
                             query=dict(path=path, untracked='1' if i == 6 else '0', version=f'v{i}')))
        self.assertEqual(p.locator('#deskDiffDrawer img').count(), 0)
        self.discard.last.evaluate('el=>{window.previous=el}')
        self.discard.last.click()
        p.evaluate('previous.click(); wbCommitAll()')
        self.assertTrue(self.commit.is_disabled())
        self.assertEqual(len(self.prompts), 1)
        self.assertIn('永久删除未跟踪文件 ' + expected[-1], self.prompts[0])
        self.assertEqual(p.evaluate('writes'), [dict(pathname='/local/sessions/alias/git/discard',
                         method='POST', body=dict(path=paths[-1], untracked=True, version='v6',
                                                  expectedTarget=TARGET))])
        p.evaluate("pending.discard(200,{})")
        self.rows.first.wait_for()
        self.assertIn(expected[-1], p.evaluate('toasts[0]'))

    def test_commit_reviewed_versions_and_ignore_late_results_in_another_project(self):
        p = self.page
        files = [dict(path='same', status='M', version='m'),
                 dict(path=' same', status='A', version='a'),
                 dict(path='new', originalPath='old ', status='R', version='r')]
        self.open_project(files)
        self.assertEqual(self.rows.last.locator('.wb-fpath').text_content(), '"old " → new')
        self.assertEqual(self.discard.evaluate_all('items=>items.map(b=>b.disabled)'), [False, True, True])
        p.evaluate("snapshot.files[0].version='unreviewed'; window.holdDiff=true; wbRefreshGitPanel(true)")
        self.rows.first.locator('.wb-fpath').click()
        self.message.fill('  reviewed files  ')
        self.commit.click()
        p.evaluate('wbCommitAll()')
        self.assertTrue(self.commit.is_disabled())
        self.assertEqual(p.evaluate('writes'), [dict(pathname='/local/sessions/alias/git/commit',
                         method='POST', body=dict(message='reviewed files', stageAll=True,
                                                  versions={f['path']: f['version'] for f in files},
                                                  expectedTarget=TARGET))])
        self.open_project([dict(path='B', version='b')], dict(TARGET, workdir='/other/app'))
        self.assertEqual(self.message.input_value(), '')
        self.message.fill('B message')
        p.evaluate('window.holdDiff=false')
        self.rows.first.locator('.wb-fpath').click()
        p.evaluate("""pending.diff(200,{diff:'+late A'}); pending.commit(200,{commitHash:'late A'})""")
        self.assertEqual(self.diff.text_content(), '+B')
        self.assertEqual(self.message.input_value(), 'B message')
        self.assertEqual(p.evaluate('toasts'), [])
        self.assertTrue(self.commit.is_enabled())

    def test_directory_replacement_blocks_discard_and_identifies_commit_scope(self):
        files = [dict(path='docs/a.md', status='D', version='a'),
                 dict(path='docs/sub/b.md', status='D', version='b'),
                 dict(path='docs', status='?', untracked=True, version='parent'),
                 dict(path='docs-old/a.md', status='M', version='other')]
        self.open_project(files)
        self.assertEqual(self.discard.evaluate_all('items=>items.map(b=>b.disabled)'),
                         [True, True, True, False])
        self.assertIn('不能单独撤销', self.discard.first.get_attribute('title'))
        self.discard.first.evaluate('el=>el.dispatchEvent(new MouseEvent("click"))')
        self.assertEqual(self.prompts, [])
        self.assertEqual(self.page.evaluate('writes'), [])
        self.message.fill('replace')
        self.commit.click()
        self.assertEqual(len(self.prompts), 1)
        for f in files[:3]:
            self.assertIn(f['path'], self.prompts[0].splitlines())
        self.assertEqual(self.page.evaluate('writes[0].body.versions'),
                         {f['path']: f['version'] for f in files})

    def test_parent_created_after_listing_does_not_trigger_another_discard(self):
        self.open_project([dict(path='docs/a.md', status='D', version='a')])
        self.discard.first.click()
        self.page.evaluate("""snapshot.files.push({path:'docs',status:'?',untracked:true,version:'new'});
                              pending.discard(409,{error:'path conflict'})""")
        self.rows.last.wait_for()
        self.assertEqual(self.rows.count(), 2)
        self.assertTrue(self.discard.first.is_disabled())
        self.assertEqual(self.page.evaluate('writes.length'), 1)
        self.assertEqual(self.page.evaluate('toasts'), ['path conflict'])

    def test_conflict_requires_another_review_and_explicit_retry(self):
        p = self.page
        self.open_project([dict(path=' tracked ', status='M', version='old')])
        self.discard.first.evaluate('el=>{window.previous=el}')
        self.discard.first.click()
        self.assertEqual(p.evaluate('writes[0].body'), dict(path=' tracked ', untracked=False,
                         version='old', expectedTarget=TARGET))
        p.evaluate("snapshot.files[0].version='new'; pending.discard(409,{error:'stale snapshot'})")
        self.rows.first.wait_for()
        p.evaluate('previous.click()')
        self.assertEqual(p.evaluate('toasts'), ['stale snapshot'])
        self.assertEqual(p.evaluate('writes.length'), 1)
        self.assertEqual(len(self.prompts), 1)
        self.message.fill('keep me')
        self.commit.click()
        self.assertEqual(p.evaluate('writes[1].body.versions'), {' tracked ': 'new'})
        p.evaluate("pending.commit(409,{error:'review again'})")
        self.rows.first.wait_for()
        self.assertEqual(p.evaluate('toasts'), ['stale snapshot', 'review again'])
        self.assertEqual(self.message.input_value(), 'keep me')
        self.assertEqual(p.evaluate('writes.length'), 2)

    def test_partial_result_requires_review_and_never_retries(self):
        p = self.page
        self.open_project([dict(path='draft', status='M', version='1')])
        note = p.locator('#wbGitRecovery')
        self.message.fill('first')
        self.commit.click()
        self.message.fill('next edit')
        p.evaluate("""snapshot.files[0].version = '2';
            pending.commit(409, {status:'partial', commitHash:'abc123', error:'check abc123'})""")
        self.rows.first.wait_for()
        self.assertTrue(note.is_visible())
        self.assertIn('abc123', note.text_content())
        self.assertTrue(self.discard.first.is_disabled())
        self.assertTrue(self.commit.is_disabled())
        self.assertEqual(self.message.input_value(), 'next edit')
        p.evaluate('wbCommitAll(); wbRefreshGitPanel(false)')
        self.assertEqual(p.evaluate('writes.length'), 1)
        note.locator('button').click()
        self.discard.first.click()
        self.assertEqual(p.evaluate('writes[1].body.version'), '2')
        p.evaluate("pending.discard(409,{status:'partial', error:'review restored file'})")
        note.wait_for()
        self.assertTrue(self.commit.is_disabled())
        self.open_project([dict(path='B', version='3')], dict(TARGET, workdir='/other'))
        self.assertTrue(note.is_hidden())
        self.assertNotIn('review restored file', note.text_content())
        self.assertTrue(self.commit.is_enabled())
        self.assertEqual(p.evaluate('writes.length'), 2)

    def test_partial_result_survives_drawer_and_project_switches(self):
        p = self.page
        note = p.locator('#wbGitRecovery')
        files = [dict(path='draft', status='M', version='old')]
        for action in ('commit', 'discard'):
            for timing in ('drawer', 'before', 'away', 'back'):
                with self.subTest(action=action, timing=timing):
                    target = dict(TARGET, workdir=f'/original/{action}/{timing}')
                    self.open_project(files, target)
                    start = p.evaluate('writes.length')
                    self.message.fill('review this')
                    (self.commit if action == 'commit' else self.discard.first).click()
                    partial = """action => pending[action](409, {status:'partial', error:'inspect original'})"""
                    if timing in ('drawer', 'before'):
                        p.evaluate(partial, action)
                        self.rows.first.wait_for()
                        self.assertTrue(note.is_visible())
                    if timing == 'drawer':
                        self.toggle.click()
                        self.toggle.click()
                    else:
                        self.open_project(files, dict(TARGET, workdir='/other'))
                        if timing == 'away':
                            p.evaluate(partial, action)
                        self.assertTrue(note.is_hidden())
                        self.assertNotIn('inspect original', note.text_content())
                        self.assertTrue(self.commit.is_enabled())
                        self.open_project(files, target)
                        if timing == 'back':
                            # Returning before the response must not unlock another write.
                            self.assertTrue(self.commit.is_disabled())
                            self.assertTrue(self.discard.first.is_disabled())
                            self.message.fill('new draft')
                            p.evaluate('wbCommitAll()')
                            p.evaluate(partial, action)
                            self.assertEqual(self.message.input_value(), 'new draft')
                    self.rows.first.wait_for()
                    self.assertTrue(note.is_visible())
                    self.assertIn('inspect original', note.text_content())
                    self.assertTrue(self.commit.is_disabled())
                    self.assertTrue(self.discard.first.is_disabled())
                    self.message.fill('no retries')
                    p.evaluate("wbCommitAll(); snapshot.files[0].version='reviewed'")
                    self.assertEqual(p.evaluate('writes.length'), start + 1)
                    note.locator('button').click()
                    self.rows.first.wait_for()
                    self.assertTrue(note.is_hidden())
                    self.assertTrue(self.commit.is_enabled())
                    self.assertEqual(p.evaluate('writes.length'), start + 1)
        self.assertEqual(p.evaluate('toasts'), [])

    def test_workspace_review_requires_control_and_fresh_status(self):
        p = self.page
        files = [dict(path='a', version='v')]
        note = p.locator('#wbGitRecovery')
        ack = note.locator('button')
        original = dict(TARGET, workdir='D:/Work/App')
        self.open_project(files, original)
        self.discard.first.click()
        p.evaluate("""target => {
            onWorkbenchSessionChange({...target,id:'alias',expectedTarget:target});
            pending.discard(409,{status:'partial',error:'original recovery details'});
        }""", dict(original, projectAccess='chat'))
        self.assertTrue(self.toggle.is_hidden())
        self.assertTrue(note.is_hidden())
        self.assertNotIn('original recovery details', note.text_content())
        self.assertEqual(p.evaluate('toasts'), [])
        # Another session on this same working directory shares the write
        # barrier but must not receive the first session's result text.
        self.open_project(files, dict(original, workdir=r'd:\work\app', canonicalSessionId='sibling'))
        self.assertTrue(note.is_visible())
        self.assertNotIn('original recovery details', note.text_content())
        self.assertTrue(self.commit.is_disabled())
        ack.evaluate('el => { window.oldAck = el.onclick }')
        self.open_project(files, original)
        p.evaluate('oldAck(); wbCreateCheckpoint(); wbRevertCheckpoint("ref"); wbCleanupWorktree()')
        self.assertIn('original recovery details', note.text_content())
        self.assertTrue(self.discard.first.is_disabled())
        self.assertEqual(p.evaluate('writes.length'), 1)
        ack.evaluate('el => { window.oldAck = el.onclick }')
        p.evaluate("snapshot.workdir='/wrong'; wbRefreshGitPanel(false)")
        self.assertTrue(ack.is_disabled())
        p.evaluate("oldAck(); snapshot.workdir='D:/Work/App'; wbRefreshGitPanel(false)")
        self.rows.first.wait_for()
        self.assertTrue(note.is_visible())
        self.assertTrue(self.commit.is_disabled())
        p.evaluate("snapshot.files[0].version='checked'")
        ack.click()
        self.discard.first.click()
        self.assertEqual(p.evaluate('writes[1].body.version'), 'checked')

    def test_pending_writes_in_two_projects_settle_independently(self):
        p = self.page
        files = [dict(path='a', version='1')]
        note = p.locator('#wbGitRecovery')
        other = dict(TARGET, workdir='/other')
        self.open_project(files)
        self.message.fill('first project')
        self.commit.click()
        self.open_project(files, other)
        self.discard.first.click()
        self.open_project(files)
        self.message.fill('do not clear')
        p.evaluate("""pending.discard(409,{status:'partial',error:'inspect other'});
                      pending.commit(200,{commitHash:'late success'})""")
        self.rows.first.wait_for()
        self.assertTrue(self.commit.is_enabled())
        self.assertTrue(note.is_hidden())
        self.assertEqual(self.message.input_value(), 'do not clear')
        self.assertEqual(p.evaluate('toasts'), [])
        self.open_project(files, other)
        self.assertIn('inspect other', note.text_content())
        self.assertTrue(self.commit.is_disabled())
        self.assertTrue(self.discard.first.is_disabled())
        self.assertEqual(p.evaluate('writes.length'), 2)

    def test_unversioned_listing_permissions_and_project_mismatch(self):
        p = self.page
        self.open_project([dict(path='known', version='v'), dict(path='legacy')])
        self.assertTrue(self.commit.is_disabled())
        self.assertEqual(self.discard.evaluate_all('items=>items.map(b=>b.disabled)'), [True, True])
        self.message.fill('blocked')
        p.evaluate('wbCommitAll()')
        self.rows.last.locator('.wb-fpath').click()
        self.assertEqual(self.diff.text_content(), '+legacy')
        self.assertNotIn('version', p.evaluate('diffs[0].query'))
        p.evaluate("snapshot.files.pop(); wbRefreshGitPanel(false)")
        self.assertTrue(self.commit.is_enabled())
        self.discard.first.evaluate('el=>{window.previous=el}')
        p.evaluate("snapshot.workdir='/elsewhere'; wbRefreshGitPanel(false)")
        self.assertEqual(self.rows.count(), 0)
        self.assertTrue(self.commit.is_disabled())
        self.assertIn('项目已变化', p.locator('#wbGitBranchBar').text_content())
        p.evaluate("previous.click(); snapshot.workdir='/one/app'; wbRefreshGitPanel(false)")
        self.discard.first.evaluate('el=>{window.previous=el}')
        p.evaluate("""target => {
          onWorkbenchSessionChange({...target,id:'alias',expectedTarget:target});
          previous.click(); wbCommitAll();
        }""", dict(TARGET, projectAccess='chat'))
        self.assertTrue(self.toggle.is_hidden())
        self.assertTrue(self.commit.is_disabled())
        self.assertEqual(self.rows.count(), 0)
        self.assertEqual(self.prompts, [])
        self.assertEqual(p.evaluate('writes'), [])


if __name__ == '__main__':
    unittest.main()
