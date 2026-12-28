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


class StudioGitFixture(unittest.TestCase):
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
        self.mount_workbench()

    def mount_workbench(self):
        p = self.page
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
            if (action === 'checkpoints' && !options.method) return reply(200,{checkpoints:[
              {hash:'abc',summary:'demo',ref:'refs/meshdesk/checkpoints/alias/x'}
            ]});
            if (action === 'diff') {
              diffs.push({pathname, query:Object.fromEntries(searchParams)});
              if (!window.holdDiff) return reply(200,{diff:'+'+searchParams.get('path')});
            } else {
              writes.push({pathname,method:options.method,body:JSON.parse(options.body)});
            }
            return new Promise((resolve,reject) => pending[action]=(status,body)=>
              status ? resolve(reply(status,body)) : reject(new TypeError('Network error')));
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
        self.save = p.locator('[onclick="wbCreateCheckpoint()"]')
        self.preview = p.locator('#wbCheckpointList button').first
        self.modal = p.locator('dialog.wb-restore')

    def tearDown(self):
        self.assertEqual(self.errors, [])


class StudioGit(StudioGitFixture):
    def mount_session(self):
        p = self.page
        html = (ASSETS / 'index.html').read_text(encoding='utf8')
        start = html.index('<div class="sess-shell">')
        p.evaluate("html => document.body.innerHTML=html", html[start:html.index('</section>', start)])
        p.evaluate("""target => {
          window.access='control';
          window.EventSource=class { constructor(url){ if (url.startsWith('/local/events')) window.hub=this; }
            close(){} };
          window.snapshot={isGitRepo:true,workdir:target.workdir,files:[{path:'a',version:'v1'}],
                           branch:'develop',isWorktree:true,worktreeReview:'review-1'};
          const prev=fetch;
          window.fetch=async (url,opts={})=>{
            if (url==='/local/sync') return {ok:true,json:async()=>({})};
            if (url==='/local/sessions') return {ok:true,json:async()=>({
              sessions:[{...target,id:'alias',title:'Current',projectName:'sample',projectAccess:access}]
            })};
            if (!url.startsWith('/local/sessions/alias?')) return prev(url,opts);
            const reply=(patch={},status=200)=>{
              const session={...target,id:'alias',projectAccess:access,messages:[],...patch};
              return {ok:status===200,status,json:async()=>({session,canonicalSessionId:session.canonicalSessionId,hasLiveRun:false})};
            };
            if (!window.holdSession) return reply();
            window.holdSession=false;
            return new Promise(resolve => window.resumeSession=(...args)=>resolve(reply(...args)));
          };
        }""", WORKTREE)
        p.add_script_tag(path=ASSETS / 'sessions_ui.js')
        p.evaluate("""async ()=>{
          reconnectHubEvents();
          window.loadDesktopApprovals = () => {};
          window.policyEvent=()=>hub.onmessage({data:JSON.stringify({type:'project_access_changed'})});
          await loadDesktopSessions();
          return openDesktopSession('alias');
        }""")
        self.current = p.locator('#desktopSessList .sess-item.active[data-sess-id="alias"]')
        self.toggle.click()
        self.rows.first.wait_for()

    def recheck(self, clean=False):
        self.page.evaluate("policyEvent()")
        self.page.wait_for_function("!deskChatInput.disabled && deskDiffToggleBtn.style.display !== 'none'")
        self.toggle.click()
        if clean:
            self.page.wait_for_function("wbGitBranchBar.innerText.includes('develop')")
        else:
            self.rows.first.wait_for()

    def open_project(self, files, target=TARGET):
        # Reuse the alias and canonical id so a project change alone must
        # invalidate the old file list and all outstanding callbacks.
        self.page.evaluate("""([files,target]) => {
          window.snapshot = {isGitRepo:true, workdir:target.workdir, files, branch:'develop', worktreeReview:'review-1',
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

    def test_same_control_recheck_preserves_only_the_active_editor(self):
        self.mount_session()
        p = self.page
        p.locator('#deskChatInput').fill('chat draft')
        self.message.fill('git draft')
        p.evaluate("openDesktopSession('alias',true)")
        self.assertEqual(self.message.input_value(), 'git draft')
        p.evaluate('policyEvent(); policyEvent()')
        p.wait_for_function("!deskChatInput.disabled && deskDiffToggleBtn.style.display !== 'none'")
        self.toggle.click()
        self.assertEqual(p.locator('#deskChatInput').input_value(), 'chat draft')
        self.assertEqual(self.message.input_value(), 'git draft')
        self.commit.click()
        self.recheck()
        self.message.fill('later edit')
        p.evaluate("pending.commit(200,{ok:true,commitHash:'first'})")
        self.assertEqual(self.message.input_value(), 'later edit')
        self.commit.click()
        p.evaluate("policyEvent(); pending.commit(200,{ok:true,commitHash:'second'})")
        p.wait_for_function("!deskChatInput.disabled && deskDiffToggleBtn.style.display !== 'none'")
        self.assertEqual(self.message.input_value(), '')
        self.assertEqual(p.evaluate('writes.length'), 2)
        self.assertEqual(p.evaluate('toasts'), ['提交成功 (first)', '提交成功 (second)'])

    def test_reselect_keeps_drafts_through_overlapping_session_lookups(self):
        self.mount_session()
        p = self.page
        chat = p.locator('#deskChatInput')
        chat.fill('chat draft')
        self.message.fill('planned change')
        p.evaluate('window.holdSession=true')
        self.current.click()
        p.evaluate('window.older=resumeSession; window.holdSession=true')
        self.current.click()
        self.assertTrue(self.toggle.is_hidden())
        self.assertTrue(chat.is_disabled())
        self.assertEqual(self.message.input_value(), '')
        p.evaluate('resumeSession()')
        self.toggle.click()
        self.rows.first.wait_for()
        p.evaluate('older({},403)')
        self.assertEqual(chat.input_value(), 'chat draft')
        self.assertEqual(self.message.input_value(), 'planned change')
        self.assertEqual(p.evaluate('writes'), [])

    def test_commit_receipt_after_control_recheck_or_reselect(self):
        self.mount_session()
        p = self.page
        p.locator('#deskChatInput').fill('chat draft')
        cases = [
            ('conflict', None, False), ('success', None, False),
            *((outcome, trigger, later) for trigger in ('policy', 'reselect')
              for outcome, later in [('conflict', False), ('success', False), ('success', True),
                                     ('partial', False), ('unknown', False)]),
        ]
        for index, (outcome, refresh, later) in enumerate(cases, 1):
            with self.subTest(outcome=outcome, refresh=refresh, later=later):
                p.evaluate("toasts.length=0; snapshot.files=[{path:'a',version:'v1'}]")
                self.refresh.click()
                self.message.fill('first change')
                self.commit.click()
                if refresh == 'policy':
                    self.recheck()
                if later:
                    self.message.fill('later edit')
                if refresh == 'reselect':
                    self.current.click()
                    self.toggle.click()
                    self.rows.first.wait_for()
                    self.assertTrue(self.commit.is_disabled())
                p.evaluate("""outcome => {
                  window.holdStatus=true;
                  snapshot.files=[{path:'a',version:'v2'},{path:'newfile',version:'v1'}];
                  if (outcome==='success') pending.commit(200,{ok:true,commitHash:'0123456',status:snapshot});
                  else if (outcome==='conflict') pending.commit(409,{error:'文件版本或选择范围已变化'});
                  else if (outcome==='partial') pending.commit(409,{status:'partial',error:'inspect original'});
                  else pending.commit(0,{});
                }""", outcome)
                p.wait_for_function('reads.length===1')
                p.evaluate('reads.shift()()')
                self.rows.nth(1).wait_for()
                self.assertEqual(p.evaluate('writes.length'), index)
                self.assertEqual(p.evaluate('writes.at(-1).body.versions'), {'a': 'v1'})
                self.assertEqual(p.evaluate('writes.at(-1).body.expectedTarget'), WORKTREE)
                self.assertEqual(p.locator('#deskChatInput').input_value(), 'chat draft')
                self.assertEqual(self.message.input_value(), 'later edit' if later else
                                 ('' if outcome == 'success' else 'first change'))
                if outcome in ('partial', 'unknown'):
                    self.assertTrue(self.commit.is_disabled())
                    self.assertIn('未确认' if outcome == 'unknown' else 'inspect original', self.note.inner_text())
                    self.ack.click()
                    self.rows.first.wait_for()
                else:
                    self.assertTrue(self.commit.is_enabled())
                    message = '提交成功 (0123456)' if outcome == 'success' else '文件版本或选择范围已变化'
                    self.assertEqual(p.evaluate('toasts'), [message])

    def test_inflight_receipt_waits_for_verified_session_and_is_consumed_once(self):
        self.mount_session()
        p = self.page
        self.message.fill('first')
        self.commit.click()
        p.evaluate("window.holdSession=true; policyEvent(); pending.commit(200,{commitHash:'abc123'})")
        self.assertTrue(self.toggle.is_hidden())
        self.assertEqual(p.evaluate('toasts'), [])
        self.assertNotIn('abc123', p.evaluate('JSON.stringify(sessionStorage)'))
        p.evaluate('resumeSession()')
        p.wait_for_function('toasts.length === 1')
        self.assertEqual(self.message.input_value(), '')
        self.recheck()
        self.assertEqual(p.evaluate('toasts'), ['提交成功 (abc123)'])
        self.assertEqual(p.evaluate('writes.length'), 1)

    def test_project_switch_hides_the_active_git_notification(self):
        self.mount_session()
        p = self.page
        p.evaluate("""() => {
          const toast=document.createElement('div');
          toast.id='toast';document.body.append(toast);
          window.showToast=msg=>{toast.textContent=msg;toast.classList.add('show')};
        }""")
        self.message.fill('private change')
        self.commit.click()
        p.evaluate("pending.commit(409,{error:'private receipt'})")
        self.assertEqual(p.locator('#toast').text_content(), 'private receipt')
        self.open_project([dict(path='different', version='v1')], TARGET)
        self.assertNotIn('private receipt', p.locator('body').text_content())
        self.message.fill('unrelated')
        self.commit.click()
        p.evaluate("pending.commit(200,{commitHash:'abc123'})")
        p.evaluate("showToast('other notification')")
        self.open_project([dict(path='a', version='v1')], WORKTREE)
        self.assertEqual(p.locator('#toast').text_content(), 'other notification')

    def test_suspended_receipt_is_dropped_on_failed_or_changed_target(self):
        self.mount_session()
        p = self.page
        cases = [({}, 403), (dict(projectAccess='chat'), 200), (dict(originForm='cli'), 200),
                 (dict(canonicalSessionId='different'), 200), (dict(workdir='/other'), 200)]
        for patch, status in cases:
            with self.subTest(patch=patch, status=status):
                self.message.fill('private change')
                self.commit.click()
                p.evaluate("window.holdSession=true; policyEvent(); pending.commit(409,{error:'secret conflict'})")
                p.evaluate('args=>resumeSession(...args)', [patch, status])
                p.wait_for_function("deskChatTitle.textContent !== '正在打开会话…'")
                self.assertTrue(self.toggle.is_hidden())
                p.evaluate("openDesktopSession('alias')")
                self.toggle.click()
                self.rows.first.wait_for()
                self.assertEqual(self.message.input_value(), '')
                self.assertEqual(p.evaluate('toasts'), [])
        self.assertEqual(p.evaluate('writes.length'), len(cases))

    def test_downgrade_removes_restore_preview_and_forgets_git_editor(self):
        self.mount_session()
        p = self.page
        self.message.fill('private')
        p.locator('#wbTabCp').click()
        self.preview.click()
        p.evaluate("pending.preview(200,{version:'v1',changed:['oldfile.txt'],added:['later'],staged:[]})")
        self.modal.locator('[value=full]').evaluate('button=>{window.stale=button}')
        p.evaluate("window.access='chat'; policyEvent()")
        p.wait_for_function("!deskChatInput.disabled && deskDiffToggleBtn.style.display === 'none'")
        self.assertEqual(self.modal.count(), 0)
        self.assertNotIn('oldfile.txt', p.locator('body').text_content())
        p.evaluate("stale.click(); window.access='control'; policyEvent()")
        p.wait_for_function("deskDiffToggleBtn.style.display !== 'none'")
        self.assertEqual(self.message.input_value(), '')
        self.assertEqual(p.evaluate('writes.length'), 1)
        self.assertEqual(self.prompts, [])

    def test_snapshot_and_cleanup_are_mutually_exclusive_in_both_orders(self):
        self.mount_session()
        p = self.page
        p.evaluate("snapshot.files=[]")
        self.refresh.click()
        self.cleanup.wait_for()
        p.locator('#wbTabCp').click()
        self.save.click()
        p.evaluate('policyEvent();policyEvent()')
        p.wait_for_function("!deskChatInput.disabled && deskDiffToggleBtn.style.display !== 'none'")
        self.toggle.click()
        p.locator('#wbTabCp').click()
        self.save.click()
        self.preview.click()
        p.locator('#wbTabDiff').click()
        self.assertFalse(self.cleanup.is_visible())
        self.assertEqual(p.evaluate('writes.map(w=>w.method)'), ['POST'])
        self.assertEqual(p.evaluate('writes[0].body.expectedTarget'), WORKTREE)
        p.evaluate("pending.checkpoints(200,{ok:true,checkpoint:{hash:'abc'}})")
        self.cleanup.click()
        p.locator('#wbTabCp').click()
        self.save.click()
        self.assertEqual(p.evaluate('writes.map(w=>w.method)'), ['POST', 'DELETE'])
        self.assertEqual(len(self.prompts), 1)

    def test_old_preview_cannot_return_after_downgrade_and_regrant(self):
        self.mount_session()
        p = self.page
        p.locator('#wbTabCp').click()
        self.preview.click()
        p.evaluate("window.access='chat';policyEvent()")
        p.wait_for_function("!deskChatInput.disabled && deskDiffToggleBtn.style.display === 'none'")
        p.evaluate("window.access='control';policyEvent()")
        p.wait_for_function("!deskChatInput.disabled && deskDiffToggleBtn.style.display !== 'none'")
        self.toggle.click()
        p.evaluate("pending.preview(200,{version:'v1',changed:['stale-file']})")
        self.assertEqual(self.modal.count(), 0)
        self.assertNotIn('stale-file', p.locator('body').text_content())
        self.assertEqual(p.evaluate('writes.length'), 1)

    def test_restore_in_progress_blocks_snapshot_and_uncertain_restore_requires_review(self):
        self.mount_session()
        p = self.page
        p.locator('#wbTabCp').click()
        self.preview.click()
        p.evaluate("pending.preview(200,{version:'v1',changed:['a']})")
        self.modal.locator('[value=overlay]').click()
        self.save.click()
        self.assertEqual(p.evaluate('writes.length'), 2)
        self.assertEqual(p.evaluate('writes[1].body.expectedTarget'), WORKTREE)
        p.evaluate("pending.revert(200,{ok:true})")  # no backup confirmation
        p.locator('#wbTabDiff').click()
        self.note.wait_for()
        self.assertTrue(self.commit.is_disabled())
        self.assert_checkpoint_blocked(2)

    def test_preview_arriving_after_partial_write_is_ignored(self):
        self.mount_session()
        p = self.page
        p.locator('#wbTabCp').click()
        self.preview.click()
        p.locator('#wbTabDiff').click()
        self.message.fill('next')
        self.commit.click()
        p.evaluate("pending.commit(409,{status:'partial',error:'inspect'})")
        self.note.wait_for()
        p.evaluate("pending.preview(200,{version:'v1',changed:['oldfile.txt']})")
        self.assertEqual(self.modal.count(), 0)
        self.assertTrue(self.commit.is_disabled())

    def check_cleanup_result(self, partial, timing):
        p = self.page
        self.mount_session()
        p.evaluate('snapshot.files=[]')
        self.refresh.click()
        self.cleanup.click()
        retained = p.locator('#wbGitRetained')
        if timing == 'after':
            self.recheck(clean=True)
            self.assertEqual(self.cleanup.count(), 0)
        elif timing == 'during':
            p.evaluate('window.holdSession=true; policyEvent()')
        elif timing == 'reselect':
            self.current.click()
            self.toggle.click()
            p.wait_for_function("wbGitBranchBar.innerText.includes('develop')")
            self.assertEqual(self.cleanup.count(), 0)
        p.evaluate("""partial=>{
          window.holdStatus=true;
          const recoveryPath='/backup/retained';
          if (partial) pending.worktrees(409,{status:'partial',error:'incomplete '+recoveryPath,recoveryPath});
          else pending.worktrees(200,{ok:true,recoveryPath});
        }""", partial)
        if timing == 'during':
            self.assertTrue(retained.is_hidden())
            self.assertNotIn('/backup/retained', retained.text_content())
            self.assertEqual(p.evaluate('toasts'), [])
            # Opening the verified session starts a badge refresh even if the
            # cleanup has already moved the original directory.
            p.evaluate('resumeSession()')
            p.wait_for_function('reads.length === 1')
            p.evaluate('reads.shift()(404,{error:"missing"}); window.holdStatus=true')
            self.toggle.click()
        p.wait_for_function("reads.length === 1")
        p.evaluate('reads.shift()(404,{error:"missing"})')
        p.wait_for_function("wbGitBranchBar.innerText.includes('missing')")
        self.assertIn('/backup/retained', retained.inner_text())
        if partial:
            self.assertTrue(self.note.is_visible())
            self.assertTrue(self.ack.is_disabled())
        else:
            self.assertEqual(p.evaluate('toasts'), ['已清理隔离 Worktree'])
            self.assertTrue(self.note.is_hidden())
        self.assertEqual(self.cleanup.count(), 0)
        self.assertNotIn('retained', p.evaluate('JSON.stringify(sessionStorage)'))
        self.assertEqual(p.evaluate('writes.length'), 1)
        self.assertEqual(len(self.prompts), 1)
        self.recheck(clean=True)
        self.assertIn('/backup/retained', retained.inner_text())
        p.evaluate("window.access='chat';policyEvent()")
        p.wait_for_function("!deskChatInput.disabled && deskDiffToggleBtn.style.display === 'none'")
        self.assertTrue(retained.is_hidden())
        self.assertNotIn('retained', retained.text_content())
        p.evaluate("window.access='control'")
        self.recheck(clean=True)
        self.assertTrue(retained.is_hidden())
        self.assertNotIn('/backup/retained', p.locator('body').text_content())

    def test_partial_cleanup_location_survives_missing_tree_but_not_target_change(self):
        self.check_cleanup_result(True, 'no_refresh')

    def test_cleanup_location_survives_missing_tree(self):
        self.check_cleanup_result(False, 'no_refresh')

    def test_cleanup_location_after_control_recheck(self):
        self.check_cleanup_result(False, 'after')

    def test_partial_cleanup_location_after_control_recheck(self):
        self.check_cleanup_result(True, 'after')

    def test_cleanup_location_during_control_recheck(self):
        self.check_cleanup_result(False, 'during')

    def test_cleanup_location_after_reselect(self):
        self.check_cleanup_result(False, 'reselect')

    def test_partial_cleanup_location_after_reselect(self):
        self.check_cleanup_result(True, 'reselect')

    def test_reselect_requires_same_verified_target_for_cleanup_receipt(self):
        self.mount_session()
        p = self.page
        cases = [({}, 403), ({}, 503), (dict(projectAccess='chat'), 200), (dict(workdir='/other'), 200),
                 (dict(providerId='other'), 200), (dict(originForm='cli'), 200),
                 (dict(canonicalSessionId='sibling'), 200)]
        for patch, status in cases:
            with self.subTest(patch=patch, status=status):
                self.message.fill('private draft')
                p.evaluate('snapshot.files=[]')
                self.refresh.click()
                self.cleanup.click()
                p.evaluate('window.holdSession=true')
                self.current.click()
                p.evaluate("pending.worktrees(200,{ok:true,recoveryPath:'/private/backup'})")
                self.assertTrue(self.toggle.is_hidden())
                p.evaluate('args=>resumeSession(...args)', [patch, status])
                p.wait_for_function("deskChatTitle.textContent !== '正在打开会话…'")
                self.assertEqual(self.message.input_value(), '')
                self.assertNotIn('/private/backup', p.locator('body').text_content())
                self.current.click()
                self.toggle.click()
                self.cleanup.wait_for()
                self.assertEqual(self.message.input_value(), '')
                self.assertEqual(p.evaluate('toasts'), [])
                self.assertNotIn('/private/backup', p.locator('body').text_content())
        self.assertEqual(p.evaluate('writes.length'), len(cases))
        self.assertEqual(len(self.prompts), len(cases))

    def test_inflight_cleanup_response_is_private_to_original_view(self):
        p = self.page
        self.mount_session()
        p.evaluate('snapshot.files=[]')
        self.refresh.click()
        self.cleanup.click()
        self.open_project([dict(path='different', version='v1')], dict(WORKTREE, originForm='cli'))
        self.assertTrue(self.commit.is_disabled())
        p.evaluate("pending.worktrees(200,{ok:true,recoveryPath:'/private/backup'})")
        self.open_project([dict(path='new', version='v2')], WORKTREE)
        self.assertNotIn('/private/backup', p.locator('body').text_content())
        self.assertEqual(p.evaluate('toasts'), [])
        self.assertEqual(p.evaluate('writes.length'), 1)

    def test_partial_write_does_not_disclose_receipt_to_another_origin(self):
        p = self.page
        self.mount_session()
        self.message.fill('desktop')
        self.commit.click()
        self.open_project([dict(path='b',version='v2')], dict(WORKTREE, originForm='cli'))
        self.message.fill('for cli')
        self.assertTrue(self.commit.is_disabled())
        p.evaluate("pending.commit(409,{status:'partial',error:'hidden desktop receipt'})")
        self.note.wait_for()
        self.assertEqual(self.message.input_value(), 'for cli')
        self.assertNotIn('hidden desktop receipt', self.note.inner_text())
        self.assertEqual(p.evaluate('writes.length'), 1)
        self.assertTrue(self.commit.is_disabled())

    def test_windows_alias_shares_only_the_review_barrier(self):
        p = self.page
        target = dict(WORKTREE, workdir='E:/App/.meshdesk-worktrees/Test')
        self.open_project([dict(path='alpha', version='before')], target)
        self.message.fill('first')
        self.commit.click()
        p.evaluate("pending.commit(409,{status:'partial',error:'inspect first'})")
        self.note.wait_for()
        other = dict(target, workdir=r'e:\APP\.MeshDesk-worktrees\test', originForm='cli')
        self.open_project([dict(path='beta', version='after')], other)
        self.assertTrue(self.note.is_visible())
        self.assertNotIn('inspect first', self.note.inner_text())
        self.assertEqual(self.message.input_value(), '')
        self.assert_checkpoint_blocked(1)

    def test_reload_during_write_or_after_partial_preserves_only_review_marker(self):
        p = self.page
        for partial in (True, False):
            with self.subTest(partial=partial):
                self.open_project([dict(path='draft', version='v1')], WORKTREE)
                self.message.fill('private editor')
                self.commit.click()
                if partial:
                    p.evaluate("pending.commit(409,{status:'partial',error:'private reply'})")
                    self.note.wait_for()
                self.assertNotIn('private', p.evaluate('JSON.stringify([sessionStorage,localStorage])'))
                p.reload()
                self.mount_workbench()
                self.open_project([dict(path='other', version='v')])
                self.assertTrue(self.commit.is_enabled())
                p.evaluate("""t=>{
                  window.snapshot={isGitRepo:true,workdir:t.workdir,isWorktree:true,worktreeReview:'fresh',files:[]};
                  onWorkbenchSessionChange({...t,id:'alias',expectedTarget:t});
                }""", WORKTREE)
                self.toggle.click()
                self.note.wait_for()
                self.assertEqual(self.message.input_value(), '')
                self.assertNotIn('private', self.note.text_content())
                self.assertEqual(self.cleanup.count(), 0)
                self.refresh.click()
                self.assertTrue(self.note.is_visible())
                self.ack.click()
                self.cleanup.wait_for()
                self.assertTrue(self.note.is_hidden())
                self.assertEqual(p.evaluate('sessionStorage.length'), 0)
                self.assertEqual(p.evaluate('writes.length'), 0)
                p.reload()
                self.mount_workbench()

    def test_review_after_reload_unlocks_only_checked_workspace(self):
        p = self.page
        for target in (WORKTREE, TARGET):
            self.open_project([dict(path='v', version='old')], target)
            self.message.fill('same')
            self.commit.click()
            p.evaluate('pending.commit(0,{})')
            self.note.wait_for()
        self.assertEqual(p.evaluate("sessionStorage.length"), 2)
        p.reload()
        self.mount_workbench()
        self.open_project([dict(path='v', version='new')], WORKTREE)
        self.ack.click()
        self.rows.first.wait_for()
        self.assertTrue(self.commit.is_enabled())
        self.open_project([dict(path='v', version='new')], TARGET)
        self.assertEqual(p.evaluate("sessionStorage.length"), 1)
        self.assertTrue(self.commit.is_disabled())
        self.assertIn('未确认', self.note.inner_text())
        self.assertEqual(p.evaluate('writes'), [])

    def test_unconfirmed_commit_in_clean_worktree_requires_explicit_review(self):
        p = self.page
        self.mount_session()
        for code in (0, 503, 200):
            with self.subTest(status=code):
                self.message.fill('pending')
                self.commit.click()
                p.evaluate("code=>{snapshot.files=[];pending.commit(code,{})}", code)
                self.note.wait_for()
                self.assertIn('未确认', self.note.inner_text())
                self.assertEqual(self.cleanup.count(), 0)
                self.assertEqual(self.message.input_value(), 'pending')
                p.evaluate("snapshot.files=[{path:'new',version:'v2'}]")
                self.ack.click()
                self.rows.first.wait_for()
        self.assertEqual(p.evaluate('writes.map(w=>w.method)'), ['POST'] * 3)
        self.assertEqual(self.prompts, [])

    def test_review_response_after_recheck_or_closing_drawer_is_stale(self):
        p = self.page
        self.mount_session()
        self.message.fill('first')
        self.commit.click()
        p.evaluate("pending.commit(409,{status:'partial',error:'review first'})")
        self.note.wait_for()
        for policy in (True, False):
            p.evaluate('window.holdStatus=true')
            self.ack.click()
            if policy:
                self.recheck()
            else:
                self.toggle.click()
            p.evaluate('reads.shift()(200,{files:[]})')
            if not policy:
                self.toggle.click()
            self.rows.first.wait_for()
            self.assertTrue(self.note.is_visible())
            self.assertFalse(self.cleanup.is_visible())
            self.assert_checkpoint_blocked(1)
        p.evaluate('snapshot.files=[]')
        self.ack.click()
        self.cleanup.click()
        self.assertIn(WORKTREE['workdir'], self.prompts[-1])
        self.assertIn('本机 Git 备份目录', self.prompts[-1])
        self.assertEqual(p.evaluate('writes[1].body.worktreePath'), WORKTREE['workdir'])
        p.evaluate("pending.worktrees(200,{ok:true,recoveryPath:'/one/.git/backup-123'})")
        retained = p.locator('#wbGitRetained')
        self.assertIn('/one/.git/backup-123', retained.inner_text())
        self.open_project([dict(path='other', version='v')])
        self.assertTrue(retained.is_hidden())
        self.assertNotIn('backup-123', p.locator('body').text_content())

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

    def test_nested_cleanup_uses_direct_parent(self):
        p = self.page
        parent = '/one/.meshdesk-worktrees/outer'
        target = dict(WORKTREE, workdir=parent + '/.meshdesk-worktrees/inner')
        self.open_project([dict(path='a', version='before')], target)
        p.evaluate("snapshot.files=[]; wbRefreshGitPanel(false)")
        self.cleanup.click()
        self.assertEqual(len(self.prompts), 1)
        self.assertIn(target['workdir'], self.prompts[0])
        self.assertEqual(p.evaluate('writes[0].body'), dict(
            sessionId='alias', workdir=parent, worktreePath=target['workdir'],
            worktreeReview='review-1', expectedTarget=target))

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
                sessionId='alias', worktreePath=WORKTREE['workdir'], workdir='/one',
                worktreeReview='review-1', expectedTarget=WORKTREE))])
        # An edit after status was read must not trigger a forced retry.
        p.evaluate("""snapshot.files=[{path:'new',version:'dirty'}];
                      pending.worktrees(409,{error:'worktree has changed'})""")
        self.rows.first.wait_for()
        self.assertTrue(self.cleanup.is_disabled())
        self.assertIn('worktree has changed', p.evaluate('toasts'))
        self.assertEqual(p.evaluate('writes.length'), 1)

    def test_pending_git_operation_blocks_worktree_cleanup_until_refreshed(self):
        self.mount_session()
        p = self.page
        reason = '请先在 Git 中完成或中止当前合并'
        for files in ([], [dict(path='a', version='v1')]):
            p.evaluate("""([reason,files])=>{
              snapshot.files=files; snapshot.worktreeReview=''; snapshot.worktreeBlockReason=reason;
              return wbRefreshGitPanel(false);
            }""", [reason, files])
            self.assertTrue(self.cleanup.is_disabled())
            self.assertIn(reason, p.locator('#wbGitBranchBar').inner_text())
            self.assertNotIn('工作区干净', p.locator('#wbGitFileList').inner_text())
            self.cleanup.evaluate("el=>el.dispatchEvent(new MouseEvent('click'))")
        self.assertEqual(self.prompts, [])
        self.assertEqual(p.evaluate('writes'), [])
        p.evaluate("snapshot.files=[]; snapshot.worktreeReview='after'; delete snapshot.worktreeBlockReason")
        self.refresh.click()
        self.cleanup.click()
        self.assertEqual(p.evaluate('writes[0].body.worktreeReview'), 'after')
        self.assertEqual(len(self.prompts), 1)

    def test_cleanup_must_use_the_displayed_review_and_reconfirm_after_replacement(self):
        p = self.page
        self.mount_session()
        p.evaluate("snapshot.files=[]")
        self.refresh.click()
        self.cleanup.evaluate('el=>{window.oldCleanup=el}')
        for invalid in (None, '', '   ', 42):
            with self.subTest(review=invalid):
                p.evaluate("review=>{snapshot.worktreeReview=review; return wbRefreshGitPanel(false)}", invalid)
                self.assertTrue(self.cleanup.is_disabled())
                self.assertIn('刷新', p.locator('#wbGitBranchBar').inner_text())
                self.cleanup.evaluate("el=>{oldCleanup.click(); el.dispatchEvent(new MouseEvent('click'))}")
        self.assertEqual(p.evaluate('writes'), [])
        self.assertEqual(self.prompts, [])
        p.evaluate("snapshot.branch='review/topic'; snapshot.worktreeReview='displayed'")
        self.refresh.click()
        # The backend now points at a different worktree with the very same
        # directory. Use the exact reviewed instance, never fetch a new one
        # to authorize the old confirmation.
        p.evaluate("snapshot.branch='review-topic'; snapshot.worktreeReview='replacement'")
        self.cleanup.click()
        self.assertIn('review/topic', self.prompts[0])
        self.assertEqual(p.evaluate('writes[0].body.worktreeReview'), 'displayed')
        p.evaluate("pending.worktrees(409,{error:'工作树已变化，请刷新确认'})")
        self.cleanup.wait_for()
        self.assertEqual(p.evaluate('toasts'), ['工作树已变化，请刷新确认'])
        self.assertEqual(p.evaluate('writes.length'), 1)
        self.cleanup.click()
        self.assertIn('review-topic', self.prompts[1])
        self.assertEqual(p.evaluate('writes[1].body.worktreeReview'), 'replacement')
        self.assertEqual(len(self.prompts), 2)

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
        p.evaluate("pending.discard(200,snapshot)")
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
