"""Confirm Git restore scope in the actual Studio UI without touching a repository."""
import json
import unittest
from pathlib import Path
from urllib.parse import urlsplit

from playwright.sync_api import sync_playwright

if __package__:
    from .ui_browser import launch_browser
else:
    from ui_browser import launch_browser

ASSETS = Path(__file__).resolve().parents[1] / 'services/bridge/internal/server/ui_assets'


class Workbench(unittest.TestCase):
    def setUp(self):
        pw = sync_playwright().start()
        self.addCleanup(pw.stop)
        browser = launch_browser(pw)
        self.addCleanup(browser.close)
        self.page = page = browser.new_page(viewport={'width': 740, 'height': 620})
        self.addCleanup(page.close)
        page.set_default_timeout(5000)

    def test_project_tree_sort_search_and_scoped_creation(self):
        page = self.page
        page.route('**/*', lambda r: r.fulfill(body='<meta charset="utf-8">', content_type='text/html'))
        page.goto('https://studio.test/')
        page.set_content("""
          <input id="sessSearch"><div id="desktopSessList"></div><div id="desktopSessTabs"></div>
          <div id="newSessModal"><select id="newSessProvider"></select>
          <div id="newSessOriginRow"><select id="newSessOrigin"></select></div>
          <select id="newSessWorkdir"></select><button id="btnCreateDeskSess"></button></div>
        """)
        page.evaluate("""() => {
          window.EventSource = class { close() {} };
          window.__lastProviders = [{id:'codex', available:true, hasCli:true, hasDesktop:true}];
          window.__lastAllowedDirs = ['/one/app','/two'];
          const session = (id, originForm, workdir, projectOrder, day, projectAccess='chat') => ({
            id, title:id, providerId:'codex', originForm, workdir, projectOrder, projectAccess,
            projectName:workdir ? 'app' : '', updatedAt:'2026-01-0'+day+'T12:00:00Z'
          });
          const sessions = [
            session('newer','desktop','/one/app',1,8),
            session('older','desktop','/two/app',0,1),
            session('cliItem','cli','/two/app',0,3),
            session('unknown','','/other/app',null,7,'view'),
            session('loose','cli','',null,6,'view')
          ];
          window.fetch = async (url,opts) => {
            if (opts?.method==='POST') {
              window.submitted = JSON.parse(opts.body);
              return {ok:false,json:async()=>({error:'mock'})};
            }
            return {ok:true,json:async()=>url==='/local/sessions'?{sessions}:{}};
          };
        }""")
        page.add_script_tag(path=str(ASSETS / 'sessions_ui.js'))
        page.evaluate('loadDesktopSessions(false)')
        self.assertEqual(page.locator('.sess-origin-hd').count(), 3)
        self.assertIn('CLI', page.locator('.sess-origin-hd').first.inner_text())
        desktop = page.locator('.sess-proj-line').filter(has=page.locator('[data-origin="desktop"]'))
        labels = desktop.locator('.sess-proj-name')
        self.assertEqual(labels.all_text_contents()[:2], ['/two/app', '/one/app'])
        self.assertEqual(page.locator('.sess-proj-add').count(), 3)
        page.evaluate("changeDesktopOrder('recent')")
        self.assertEqual(labels.first.text_content(), '/one/app')
        page.evaluate("changeDesktopOrder('native')")
        desktop.locator('.sess-proj-pin').nth(1).click()
        self.assertEqual(labels.first.text_content(), '/one/app')
        desktop.locator('.sess-proj-pin').first.click()
        self.assertEqual(labels.first.text_content(), '/two/app')
        page.locator('.sess-origin-hd').first.click()
        page.evaluate("sessSearch.value='cliItem'; renderDesktopSessions()")
        self.assertEqual(page.locator('[data-sess-id="cliItem"]').count(), 1)
        page.evaluate("sessSearch.value=''; renderDesktopSessions()")
        self.assertEqual(page.locator('.sess-origin-hd').first.get_attribute('aria-expanded'), 'false')
        page.locator('.sess-origin-hd').first.click()
        page.locator('.sess-proj-add[data-origin="cli"]').click()
        for selector in ['#newSessWorkdir', '#newSessOrigin', '#newSessProvider']:
            self.assertTrue(page.locator(selector).is_disabled())
        page.evaluate('submitNewDesktopSession()')
        body = page.evaluate('window.submitted')
        self.assertEqual((body['workdir'], body['providerId'], body['originForm']), ('/two/app', 'codex', 'cli'))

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

    def test_external_activity_and_bound_task_controls(self):
        page = self.page
        page.route('**/*', lambda r: r.fulfill(body='<meta charset="utf-8">', content_type='text/html'))
        page.goto('https://studio.test/')
        page.set_content('<main class="active" id="panel-sessions"></main><textarea id="deskChatInput"></textarea>' +
                         ''.join('<div id="desk'+name+'"></div>' for name in
                                 ('ChatTitle', 'ChatAvatar', 'ChatMeta', 'ChatMsgs', 'LiveBadge',
                                  'ChatStatus', 'QueueBox', 'BtnStop', 'BtnSteer', 'BtnSend')))
        page.evaluate("""() => {
          window.setInterval = cb => { window.tick = cb; return 1; };
          window.EventSource = class {
            constructor(url) { window[url.includes('/stream') ? 'stream' : 'hub'] = this; }
            close() { this.closed = true; }
          };
          window.posts = [];
          window.toast = msg => window.toastMessage = msg;
          window.state = {session:{id:'A', running:true, providerId:'codex', originForm:'desktop',
            workdir:'/one/app', projectAccess:'chat', messages:[]}, hasLiveRun:false};
          window.fetch = async (url, opts) => {
            if (opts?.method) posts.push([opts.method, url]);
            if (opts?.method === 'DELETE') state.queue = [];
            const data = url.includes('/cancel') ? {cancelled:false,error:'stale run'} :
              url.includes('/local/sessions/A') ? state : {};
            return {ok:true,json:async()=>structuredClone(data)};
          };
        }""")
        page.add_script_tag(path=ASSETS / 'sessions_ui.js')
        page.evaluate("onDesktopSessionsTabActive()")
        page.evaluate("openDesktopSession('A')")
        self.assertEqual(page.locator('#deskBtnSend').inner_text(), '发送')
        self.assertFalse(page.locator('#deskBtnStop').is_visible())
        self.assertIn('原生会话', page.locator('#deskChatStatus').inner_text())
        page.evaluate("""async () => {
          state.session.running=false;
          state.session.messages=[{role:'assistant', content:'native finished'}];
          await tick();
        }""")
        # WebKit can append a layout newline to the container's innerText.
        # Check the actual message count, role, visibility and exact contents.
        messages = page.locator('#deskChatMsgs > .dmsg')
        self.assertEqual(messages.all_text_contents(), ['native finished'])
        self.assertTrue(page.locator('#deskChatMsgs > .dmsg.assistant').is_visible())
        self.assertEqual(page.locator('#deskChatStatus').inner_text(), '')
        self.assertFalse(page.evaluate("!!window.stream"))
        page.evaluate("""async () => {
          Object.assign(state,{hasLiveRun:true,runId:'run/old',canCancel:true,canonicalSessionId:'bridgeA'});
          await tick();
          stream.onmessage({data:JSON.stringify({type:'delta',seq:1,text:'streamed',runId:'run/old'})});
          state.queue=[{id:'1',prompt:'other',canRemove:false},
            {id:'q/2',prompt:'<img src=x>',canRemove:true,interrupted:true}];
          hub.onmessage({data:JSON.stringify({type:'queue_changed',sessionId:'bridgeA'})});
        }""")
        queue = page.locator('#deskQueueBox')
        queue.locator('[data-qid]').wait_for()
        self.assertEqual(queue.locator('[data-qid]').count(),1)
        self.assertEqual(queue.locator('img').count(),0)
        self.assertIn('已中断', queue.inner_text())
        self.assertIn('streamed',page.locator('#deskChatMsgs').inner_text())
        queue.locator('[data-recover]').click()
        self.assertEqual(page.locator('#deskChatInput').input_value(), '<img src=x>')
        page.locator('#deskChatInput').fill('existing draft')
        queue.locator('[data-recover]').click()
        self.assertEqual(page.locator('#deskChatInput').input_value(), 'existing draft')
        self.assertEqual(page.evaluate("posts"), [])
        queue.locator('[data-qid]').click()
        queue.wait_for(state='hidden')
        self.assertEqual(page.locator('#deskBtnSteer').evaluate('e=>e.style.display'), 'none')
        self.assertEqual(page.locator('#deskBtnStop').evaluate('e=>e.style.display'), 'inline-flex')
        page.evaluate("Promise.all([cancelDesktopChat(),cancelDesktopChat()])")
        self.assertEqual(page.evaluate("toastMessage"), 'stale run')
        self.assertEqual(page.evaluate("posts"), [
            ['DELETE','/local/sessions/A/queue?qid=q%2F2'],
            ['POST','/local/sessions/A/cancel?runId=run%2Fold'],
        ])
        page.evaluate("state.canCancel=false; openDesktopSession('A')")
        page.evaluate("cancelDesktopChat()")
        self.assertEqual(page.evaluate("posts.length"),2)

        # The local sender can stop precisely its POST stream before the next poll.
        page.evaluate("""async () => {
          state.hasLiveRun=false;
          await openDesktopSession('A');
          const mock=window.fetch;
          window.fetch=async (url, opts) => {
            if (url.endsWith('/messages')) {
              window.requestBody = JSON.parse(opts.body);
              const body=new ReadableStream({start(c){window.writer=c;}});
              return new Response(body, {headers:{'X-MeshDesk-Run-ID':'new','X-MeshDesk-Can-Cancel':'true'}});
            }
            if (url.endsWith('/cancel?runId=new')) {
              posts.push([opts.method,url]);
              return {ok:true,json:async()=>({cancelled:true})};
            }
            return mock(url,opts);
          };
          deskChatInput.value='new turn';
          window.sent=sendDesktopChat();
        }""")
        page.wait_for_function("deskBtnStop.style.display === 'inline-flex'")
        self.assertEqual(page.evaluate('requestBody.expectedTarget'), {
            'providerId':'codex', 'originForm':'desktop', 'workdir':'/one/app',
            'canonicalSessionId':'bridgeA', 'projectAccess':'chat',
        })
        page.evaluate('cancelDesktopChat()')
        self.assertEqual(page.evaluate("posts[2]"), ['POST','/local/sessions/A/cancel?runId=new'])
        page.evaluate("""() => {
          writer.enqueue(new TextEncoder().encode('data:{"type":"done","seq":1,"runId":"new"}\\n'));
          writer.close();
          return sent;
        }""")
        self.assertEqual(page.locator('#deskBtnSend').inner_text(),'发送')

    def open_draft_fixture(self):
        p = self.page
        p.route('**/*', lambda r: r.fulfill(body='<meta charset="utf-8">', content_type='text/html'))
        p.goto('https://studio.test/')
        p.set_content('<textarea id="deskChatInput"></textarea>' +
                      ''.join('<div id="desk'+name+'"></div>' for name in
                              ('ChatTitle', 'ChatAvatar', 'ChatMeta', 'ChatMsgs', 'QueueBox', 'BtnSend')))
        p.evaluate("""() => {
          window.EventSource = class {
            constructor(url) { if (url.startsWith('/local/events')) window.hub = this; }
            close() {}
          };
          window.dir = '/A'; window.access = 'chat'; window.posts = []; window.receipts = [];
          window.fetch = async (url,opts) => {
            if (url.endsWith('/messages')) {
              posts.push(JSON.parse(opts.body));
              return new Promise((resolve,reject) => receipts.push(status => {
                if (!status) return reject(Error('offline'));
                resolve({ok:status===202, status, json:async()=>({error:'project changed'})});
              }));
            }
            const id = new URL(url,location.href).pathname.split('/').at(-1);
            const status = window.hold ? await new Promise(done => checks.push(done)) : window.denied ? 403 : 200;
            if (status !== 200) return {ok:false,status,json:async()=>({error:'unavailable'})};
            const session = {id,providerId:'antigravity',originForm:'desktop',
                             workdir:id==='C'?'/C':dir,projectAccess:access,messages:[]};
            return {ok:true,json:async()=>({session,canonicalSessionId:id==='alias'?'shared':id,hasLiveRun:false})};
          };
        }""")
        p.add_script_tag(path=ASSETS / 'sessions_ui.js')
        p.evaluate("openDesktopSession('alias')")
        return p.locator('#deskChatInput'), p.locator('#deskRecoverPrompt')

    def open_policy_fixture(self):
        p = self.page
        field, recover = self.open_draft_fixture()
        p.evaluate("""() => {
          reconnectHubEvents();
          window.loadDesktopApprovals = window.loadDesktopSessions = () => {};
          window.checks = [];
          window.policyEvent = () => hub.onmessage({data:JSON.stringify({type:'project_access_changed'})});
        }""")
        p.evaluate("openDesktopSession('C')")
        field.fill('saved in C')
        p.evaluate("openDesktopSession('alias')")
        field.fill('pending in A')
        p.evaluate('() => { window.sending = sendDesktopChat() }')
        field.fill('newer in A')
        return field, recover

    def test_policy_broadcast_rechecks_before_restoring_unsent_and_pending_drafts(self):
        p = self.page
        field, recover = self.open_policy_fixture()
        # The notification has no project ID. A may still be writable.
        p.evaluate("window.access='control'; policyEvent()")
        p.wait_for_function('!deskChatInput.disabled')
        p.evaluate("receipts[0](409); sending")
        self.assertEqual(field.input_value(), 'newer in A')
        self.assertTrue(recover.is_visible())
        recover.click()
        self.assertEqual(field.input_value(), 'pending in A')
        self.assertEqual(p.evaluate('posts.length'), 1)
        # A real denial must invalidate both copies, even after reauthorization.
        p.evaluate("window.denied=true; policyEvent()")
        p.wait_for_function("deskChatTitle.textContent === '会话不可用'")
        self.assertTrue(field.is_disabled())
        p.evaluate("window.denied=false; openDesktopSession('alias')")
        self.assertEqual(field.input_value(), '')
        self.assertFalse(recover.is_visible())

    def test_overlapping_policy_checks_lock_and_only_latest_can_purge(self):
        p = self.page
        field, recover = self.open_policy_fixture()
        p.evaluate('window.hold=true; policyEvent(); policyEvent()')
        self.assertEqual(p.evaluate('checks.length'), 2)
        self.assertTrue(field.is_disabled())
        self.assertEqual(field.input_value(), '')
        self.assertFalse(recover.is_visible())
        p.evaluate("window.access='control'; checks[1](200)")
        p.wait_for_function('!deskChatInput.disabled')
        p.evaluate('checks[0](403)')
        self.assertEqual(field.input_value(), 'newer in A')
        self.assertTrue(recover.is_visible())
        p.evaluate('policyEvent(); policyEvent(); checks[2](403); checks[3](403)')
        p.wait_for_function("deskChatTitle.textContent === '会话不可用'")
        self.assertTrue(field.is_disabled())
        p.evaluate("receipts[0](409); sending")
        p.evaluate("window.hold=false; openDesktopSession('shared')")
        self.assertEqual(field.input_value(), '')
        self.assertFalse(recover.is_visible())
        self.assertEqual(p.evaluate('posts.map(s=>[s.prompt,s.expectedTarget.workdir,s.expectedTarget.projectAccess])'),
                         [['pending in A','/A','chat']])
        p.evaluate("openDesktopSession('C')")
        self.assertEqual(field.input_value(), 'saved in C')

    def test_policy_refresh_cannot_follow_alias_to_another_project(self):
        p = self.page
        field, recover = self.open_policy_fixture()
        p.evaluate("window.dir='/B'; openDesktopSession('alias')")
        self.assertEqual(field.input_value(), '')
        field.fill('unsent B')
        p.evaluate("window.dir='/A'; policyEvent()")
        p.wait_for_function("deskChatTitle.textContent === '会话不可用'")
        p.evaluate("receipts[0](409); sending")
        self.assertTrue(field.is_disabled())
        self.assertEqual(field.input_value(), '')
        self.assertFalse(recover.is_visible())
        p.evaluate("window.dir='/B'; openDesktopSession('alias')")
        self.assertEqual(field.input_value(), 'unsent B')
        self.assertFalse(recover.is_visible())
        p.evaluate("window.dir='/A'; openDesktopSession('alias')")
        self.assertEqual(field.input_value(), 'newer in A')
        recover.click()
        self.assertEqual(field.input_value(), 'pending in A')
        self.assertEqual(p.evaluate('posts.length'), 1)

    def test_inactive_denial_and_late_receipt_purge_only_original_chat(self):
        p = self.page
        field, recover = self.open_policy_fixture()
        p.evaluate("openDesktopSession('C')")
        p.evaluate("window.denied=true; openDesktopSession('shared')")
        self.assertTrue(field.is_disabled())
        p.evaluate('receipts[0](409); sending')
        p.evaluate("window.denied=false; window.access='control'; openDesktopSession('alias')")
        self.assertEqual(field.input_value(), '')
        self.assertFalse(recover.is_visible())
        p.evaluate("openDesktopSession('C')")
        self.assertEqual(field.input_value(), 'saved in C')
        self.assertEqual(p.evaluate('posts.length'), 1)

    def test_rejected_draft_survives_both_refresh_orders_without_access_upgrade(self):
        p = self.page
        field, recover = self.open_draft_fixture()
        for early in (True, False):
            with self.subTest(refresh_first=early):
                p.evaluate("window.access='chat'; openDesktopSession('alias')")
                field.fill('  from A  ')
                count = p.evaluate('posts.length')
                p.evaluate("() => { window.sending=sendDesktopChat(); window.dir='/B' }")
                if early:
                    p.evaluate("openDesktopSession('alias', true)")
                p.evaluate("receipts.at(-1)(409); sending")
                p.evaluate("openDesktopSession('alias')")
                self.assertEqual(field.input_value(), '')
                self.assertFalse(recover.is_visible())
                p.evaluate("window.dir='/A'; window.access='control'; openDesktopSession('alias')")
                self.assertEqual(p.evaluate('posts.length'), count + 1)
                self.assertEqual(field.input_value(), '  from A  ')
                p.evaluate("window.sending=sendDesktopChat(); receipts.at(-1)(202); sending")
                self.assertEqual(p.evaluate('posts.at(-1).expectedTarget.projectAccess'), 'chat')
                self.assertFalse(recover.is_visible())
        self.assertEqual(p.evaluate('posts.map(s=>s.expectedTarget.workdir)'), ['/A'] * 4)

    def test_concurrent_send_receipts_preserve_new_drafts_and_respect_revocation(self):
        p = self.page
        field, recover = self.open_draft_fixture()
        for text in ('offline', 'rejected', 'accepted'):
            field.fill(text)
            p.evaluate('() => { sendDesktopChat() }')
        p.evaluate("window.dir='/B'; openDesktopSession('alias')")
        p.evaluate("receipts[2](202); receipts[0](0)")
        self.assertFalse(recover.is_visible())
        self.assertEqual(field.input_value(), '')
        p.evaluate("window.dir='/A'; window.access='control'; openDesktopSession('alias')")
        field.fill('new draft')
        p.evaluate('receipts[1](409)')
        self.assertEqual(field.input_value(), 'new draft')
        for text in ('offline', 'rejected', 'new draft'):
            recover.click()
            self.assertEqual(field.input_value(), text)
        self.assertEqual(p.evaluate('posts.length'), 3)
        p.evaluate('() => { window.sending=sendDesktopChat() }')
        self.assertEqual(p.evaluate('posts[3].expectedTarget.projectAccess'), 'control')
        p.evaluate("window.access='view'; openDesktopSession('alias', true)")
        self.assertTrue(field.is_disabled())
        p.evaluate("receipts[3](409); sending")
        p.evaluate("window.access='control'; openDesktopSession('alias')")
        self.assertEqual(field.input_value(), '')
        self.assertFalse(recover.is_visible())
        self.assertEqual(p.evaluate('posts.length'), 4)

        field.fill('before revocation')
        p.evaluate('() => { window.sending=sendDesktopChat() }')
        field.fill('unsent')
        p.evaluate("window.denied=true; openDesktopSession('alias', true)")
        self.assertTrue(field.is_disabled())
        p.evaluate("receipts[4](409); sending")
        p.evaluate("window.denied=false; openDesktopSession('alias')")
        self.assertEqual(field.input_value(), '')
        self.assertFalse(recover.is_visible())

    def test_bulk_withdraw_uses_displayed_ids_and_keeps_new_tasks(self):
        page = self.page
        page.route('**/*', lambda r: r.fulfill(body='<meta charset="utf-8">', content_type='text/html'))
        page.goto('https://studio.test/')
        page.set_content('<textarea id="deskChatInput"></textarea>' +
                         ''.join('<div id="desk'+name+'"></div>' for name in
                                 ('ChatTitle', 'ChatAvatar', 'ChatMeta', 'ChatMsgs', 'QueueBox')))
        page.evaluate("""() => {
          window.EventSource = class { close() {} };
          window.originForm = 'cli';
          window.pending = ['a','b','other'];
          window.removed = [];
          window.fetch = async (url,opts) => {
            if (opts?.method === 'DELETE') {
              if (!removed.length) pending.push('later');
              const id = new URL(url,location.href).searchParams.get('qid');
              removed.push(id);
              pending = pending.filter(item => item !== id);
            }
            return {ok:true,json:async()=>({
              session:{id:'A', originForm:window.originForm, projectAccess:'chat', messages:[]},
              queue:pending.map(id=>({id,prompt:id,canRemove:id!=='other'}))
            })};
          };
        }""")
        page.add_script_tag(path=ASSETS / 'sessions_ui.js')
        page.evaluate("openDesktopSession('A')")
        page.locator('#deskChatInput').fill('draft in CLI')
        page.evaluate("removeDesktopQueue('')")
        self.assertEqual(page.evaluate('removed'), ['a', 'b'])
        self.assertEqual(page.evaluate('pending'), ['other', 'later'])
        page.evaluate("window.originForm='desktop';openDesktopSession('A',true)")
        self.assertEqual(page.locator('#deskChatInput').input_value(), '')
        page.evaluate("window.originForm='cli';openDesktopSession('A',true)")
        self.assertEqual(page.locator('#deskChatInput').input_value(), 'draft in CLI')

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
        target = dict(providerId='codex', workdir='/one/app', originForm='desktop',
                      canonicalSessionId='bridgeA', projectAccess='control')
        page.evaluate("expectedTarget=>onWorkbenchSessionChange({id:'A',projectAccess:'control',expectedTarget})", target)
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
        self.assertEqual(writes, [dict(ref='ref', mode='selected', version='t:w:i',
                                      paths=['second.txt'], expectedTarget=target)])
        page.evaluate(start)
        dialog.locator('[value=overlay]').evaluate('button => {window.staleRestore = button}')
        page.evaluate("onWorkbenchSessionChange({id:'B',projectAccess:'control'})")
        self.assertEqual(page.locator('dialog.wb-restore').count(), 0)
        page.evaluate('staleRestore.click()')
        self.assertEqual(len(writes), 1)
        self.assertEqual(errors, [])


if __name__ == '__main__':
    unittest.main()
