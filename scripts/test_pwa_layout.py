"""Offline PWA layout checks. Run with Playwright WebKit and no real camera."""
import unittest
from pathlib import Path
from urllib.parse import urlsplit

from playwright.sync_api import sync_playwright

if __package__:
    from .ui_browser import launch_browser
else:
    from ui_browser import launch_browser

ROOT = Path(__file__).resolve().parents[1] / "apps" / "web"
ORIGIN = "https://pwa.test"
PORTRAIT = {"width": 430, "height": 932}
LANDSCAPE = {"width": 932, "height": 430}


def serve(route):
    path = urlsplit(route.request.url).path.lstrip("/") or "index.html"
    file = (ROOT / path).resolve()
    if path == 'js/app.js':
        route.fulfill(content_type='text/javascript', body=file.read_text(encoding='utf8') + """
          window.testChat = {state, openChat, switchActiveHost, BridgeApi, renderSessionsList};
        """)
    elif file.is_relative_to(ROOT) and file.is_file():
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
        cls.browser = launch_browser(driver)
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

    def test_chat_recipient_draft_stream_and_project_isolation(self):
        p = self.page
        p.wait_for_function('!!window.testChat')
        p.evaluate("""() => {
            const {state, BridgeApi, openChat, switchActiveHost} = testChat;
            state.hosts = [{id:'one'}, {id:'two'}];
            switchActiveHost('one');
            window.sent = [];
            window.pending = [];
            window.openTest = id => { openChat(id); };
            window.reply = (i, running=false) => pending[i](running);
            BridgeApi.sessionDetail = (h, id) => new Promise(resolve => pending.push(running =>
                resolve({session:{id, title:id, providerId:'codex', workdir:'/fixture/'+id+'/demo', running}})));
            BridgeApi.sendMessageStream = (h, id, body, cb) => new Promise(done => {
                sent.push([h.id, id, body.prompt]); window.complete = done;
            });
            BridgeApi.attachStream = (h,id,cb) => new Promise(done => {
                window.old = () => { cb({type:'delta',text:'late-output'}); done(); };
            });
            openTest('A');openTest('C');openTest('B');reply(2);
        }""")
        field = p.locator('#chatInput')
        field.fill('only-B')
        p.evaluate('reply(1);reply(0)')
        self.assertEqual(p.locator('#chatTitle').text_content(), 'B')
        p.evaluate("document.querySelector('#btnChatBack').click();openTest('A');reply(3,true)")
        self.assertEqual(field.input_value(), '')
        p.evaluate("openTest('B');reply(4)")
        self.assertEqual(field.input_value(), 'only-B')
        p.evaluate("document.querySelector('#chatForm').requestSubmit();old()")
        self.assertEqual(p.evaluate('sent'), [['one', 'B', 'only-B']])
        self.assertTrue(p.evaluate('!!testChat.state.streaming'))
        self.assertNotIn('late-output', p.locator('#chatMessages').text_content())
        p.evaluate("openTest('A');document.querySelector('#btnChatBack').click();reply(5);complete()")
        self.assertFalse(p.locator('#chatView.open').count())
        p.evaluate("openTest('A');reply(6)")
        field.fill('host-one')
        p.evaluate("testChat.switchActiveHost('two');openTest('A');reply(7)")
        self.assertEqual(field.input_value(), '')
        p.evaluate("testChat.switchActiveHost('one');openTest('A');reply(8)")
        self.assertEqual(field.input_value(), 'host-one')
        for order in (['A','B'], ['B','A']):
            p.evaluate("""ids => {
                const {state, renderSessionsList} = testChat;
                state.viewMode='projects';
                state.sessions=ids.map(id=>({id,providerId:'codex',title:id,workdir:'/fixture/'+id+'/demo'}));
                renderSessionsList();
            }""", order)
            pairs = p.locator('.proj-row-hd').evaluate_all("""rows => rows.map(row =>
                [row.querySelector('.proj-name').textContent, row.querySelector('.proj-add-btn').dataset.dir])""")
            self.assertEqual(dict(pairs), {i+'/demo':'/fixture/'+i+'/demo' for i in order})

    def test_project_selection_and_read_only_chat(self):
        p = self.page
        p.wait_for_function('!!window.testChat')
        p.evaluate("""() => {
            const {state, BridgeApi, switchActiveHost, renderSessionsList} = testChat;
            state.hosts = [{id:'one'}];
            switchActiveHost('one');
            state.projects = [{dir:'/empty/demo', name:'demo', access:'chat'}];
            state.sessions = ['view', 'chat', 'locked'].map(access => ({
              id:access, title:access, projectAccess:access, providerId:'codex',
              workdir: access === 'locked' ? '' : '/'+access+'/demo'
            }));
            renderSessionsList();
            BridgeApi.sessionDetail = async (h, id) => ({session: state.sessions.find(s => s.id === id)});
            window.created = [];
            BridgeApi.createSession = async (h, body) => { created.push(body); throw Error('offline'); };
            document.querySelector('#nsProv').add(new Option('Codex','codex'));
        }""")
        self.assertEqual(p.locator('.proj-add-btn').count(), 1)
        p.locator('.proj-add-btn').evaluate('b => b.click()')
        self.assertEqual(p.locator('#nsDir').input_value(), '/chat/demo')
        self.assertTrue(p.locator('#nsDir').evaluate('el => el.readOnly'))
        p.locator('[data-close=newSessModal]').evaluate('b => b.click()')
        p.locator('#btnNewSess').evaluate('b => b.click()')
        self.assertEqual(p.locator('#nsDir').input_value(), '')
        p.locator('#btnDoNewSess').evaluate('b => b.click()')
        self.assertEqual(p.evaluate('created'), [])
        self.assertEqual(p.locator('#nsProject option').count(), 3)
        p.locator('#nsProject').select_option('/empty/demo')
        p.locator('#btnDoNewSess').evaluate('b => b.click()')
        self.assertEqual(p.evaluate('created.map(x=>x.workdir)'), ['/empty/demo'])
        p.locator('[data-close=newSessModal]').evaluate('b => b.click()')
        p.evaluate('testChat.openChat("view")')
        self.assertTrue(p.locator('#chatInput').is_disabled())
        for button in ['#btnChatGit', '#btnChatStop', '#btnChatSend']:
            self.assertFalse(p.locator(button).is_visible())

    def check_next_run(self, started):
        p = self.page
        p.wait_for_function('!!window.testChat')
        p.evaluate("""async started => {
            const {state, BridgeApi, switchActiveHost, openChat} = testChat;
            state.hosts = [{id:'one'}];
            switchActiveHost('one');
            window.calls = 0;
            window.run = started ? 'first' : '';
            BridgeApi.sessionDetail = async (h,id) => ({
              session:{id,title:id,projectAccess:'control',providerId:'codex',running:!!run},
              taskControlVersion:2,hasLiveRun:!!run,canCancel:!!run,runId:run
            });
            BridgeApi.attachStream = (h,id,cb,signal) => new Promise(done => {
              calls++;
              const runId = run;
              window.finish = () => {cb({type:'done',runId}); done()};
              signal.addEventListener('abort',done);
            });
            BridgeApi.sessions=async()=>({sessions:[]});
            BridgeApi.providers=async()=>({providers:[]});
            await openChat('session');
        }""", started)
        if started:
            self.assertTrue(p.locator('#btnChatStop').is_visible())
            p.evaluate("window.run='next';finish()")
        else:
            p.evaluate("window.run='next';document.querySelector('#btnChatRefresh').click()")
        p.wait_for_function("testChat.state.activeSession.runId==='next'")
        self.assertEqual(p.evaluate("testChat.state.streaming?.runId"), 'next')
        self.assertTrue(p.locator('#btnChatStop').is_visible())
        self.assertFalse(p.locator('#btnChatSend').is_visible())
        self.assertEqual(p.evaluate('calls'), 2 if started else 1)
        p.evaluate("document.querySelector('#btnChatRefresh').click()")
        self.assertEqual(p.evaluate('calls'), 2 if started else 1)
        # A changed run replaces an attached one even if its end event was lost.
        p.evaluate("window.run='last';document.querySelector('#btnChatRefresh').click()")
        p.wait_for_function("testChat.state.streaming?.runId === 'last'")
        self.assertEqual(p.evaluate('calls'), 3 if started else 2)
        # A stale detail response after a normal end must not start a loop.
        p.evaluate("finish()")
        p.wait_for_function("testChat.state.streaming === null")
        self.assertEqual(p.evaluate('calls'), 3 if started else 2)

    def test_normal_completion_reattaches_next_run(self):
        self.check_next_run(True)

    def test_refresh_reattaches_externally_started_run(self):
        self.check_next_run(False)

    def test_refresh_reconciles_stalled_subscription(self):
        p = self.page
        p.wait_for_function('!!window.testChat')
        p.evaluate("""async () => {
            const {state, BridgeApi, switchActiveHost, openChat} = testChat;
            state.hosts = [{id:'one'}];
            switchActiveHost('one');
            Object.assign(window, {run:'first', calls:0, aborts:0, sends:0});
            BridgeApi.sessionDetail = async (h,id) => ({
              session:{id,title:id,projectAccess:'control',providerId:'codex',
                       messages:run ? [] : [{role:'assistant',content:'final answer'}]},
              taskControlVersion:2, hasLiveRun:!!run, canCancel:!!run, runId:run
            });
            BridgeApi.attachStream = (h,id,cb,signal) => new Promise(done => {
              calls++;
              const runId = run;
              window.late = () => cb({type:'delta',runId,text:'obsolete-partial'});
              signal.addEventListener('abort', () => {aborts++; done()});
            });
            BridgeApi.sendMessageStream = async () => {sends++};
            BridgeApi.sessions = async () => ({sessions:[]});
            BridgeApi.providers = async () => ({providers:[]});
            await openChat('thread');
        }""")
        field = p.locator('#chatInput')
        field.fill('draft for later')
        for run, expected in [('first', [1, 0]), ('next', [2, 1]), ('', [2, 2])]:
            with self.subTest(run=run):
                p.evaluate("""id => {
                    window.previous = late;
                    window.run = id;
                    window.previousDetail = testChat.state.activeSession;
                    document.querySelector('#btnChatRefresh').click();
                }""", run)
                p.wait_for_function('testChat.state.activeSession !== previousDetail')
                if run != 'first':
                    p.evaluate('previous()')
                self.assertEqual(p.evaluate('[calls,aborts]'), expected)
                self.assertEqual(p.evaluate('testChat.state.streaming?.runId || ""'), run)
                self.assertEqual(p.locator('#btnChatStop').is_visible(), bool(run))
                self.assertEqual(p.locator('#btnChatSend').is_visible(), not run)
                self.assertNotIn('obsolete-partial', p.locator('#chatMessages').inner_text())
                self.assertEqual(field.input_value(), 'draft for later')
                self.assertEqual(p.evaluate('sends'), 0)

    def test_idle_refresh_cannot_abort_an_unacknowledged_send(self):
        p = self.page
        p.wait_for_function('!!window.testChat')
        p.evaluate("""async () => {
            const {state, BridgeApi, switchActiveHost, openChat} = testChat;
            state.hosts = [{id:'one'}];
            switchActiveHost('one');
            window.aborted = false;
            window.posts = 0;
            const snapshot = {session:{id:'thread',title:'thread',projectAccess:'control',
                providerId:'codex'}, taskControlVersion:2, hasLiveRun:false};
            BridgeApi.sessionDetail = async () => snapshot;
            BridgeApi.sendMessageStream = (h,id,body,cb,signal) => new Promise(done => {
                posts++;
                window.ack = () => cb({type:'delta', text:'received',runId:'submitted'});
                window.failStop = () => {
                    cb({type:'error', runId:'submitted', outcome:'failed', text:'停止结果未确认'});
                    done();
                };
                signal.addEventListener('abort', () => {aborted=true;done()});
            });
            BridgeApi.sessions = async () => ({sessions:[]});
            BridgeApi.providers = async () => ({providers:[]});
            await openChat('thread');
            BridgeApi.sessionDetail = () => new Promise(done => {
                window.idle = () => done(snapshot);
            });
        }""")
        p.locator('#chatInput').fill('submit once')
        p.locator('#btnChatSend').click()
        p.evaluate("""() => {
            window.before = testChat.state.activeSession;
            document.querySelector('#btnChatRefresh').click();
            ack();
            idle();
        }""")
        p.wait_for_function('testChat.state.activeSession !== before')
        self.assertEqual(p.evaluate('[posts,aborted,testChat.state.streaming?.runId]'),
                         [1, False, 'submitted'])
        self.assertTrue(p.locator('#btnChatStop').is_visible())
        # Acknowledging the request must not discard a delayed stop failure.
        p.evaluate("""() => {
            window.stops = [];
            testChat.BridgeApi.cancelSession = async (h,id,run) => {
                stops.push([id, run]);
                return {cancelled:true};
            };
            document.querySelector('#btnChatStop').click();
        }""")
        p.wait_for_function('testChat.state.streaming?.stopRequested === true')
        p.evaluate("document.querySelector('#btnChatStop').click()")
        self.assertEqual(p.evaluate('stops'), [['thread', 'submitted']])
        self.assertFalse(p.evaluate('aborted'))
        self.assertFalse(p.locator('#btnChatStop').is_visible())
        p.evaluate('failStop()')
        p.wait_for_function('!testChat.state.streaming')
        self.assertEqual(p.locator('#toast').text_content(), '停止结果未确认')
        self.assertEqual(p.evaluate('[posts,aborted]'), [1, False])

    def _open_stop_fixture(self, run='a'):
        p = self.page
        p.wait_for_function('!!window.testChat')
        p.evaluate("""async runId => {
            const {state, BridgeApi, switchActiveHost, openChat} = testChat;
            state.hosts = [{id:'host'}];
            switchActiveHost('host');
            Object.assign(window, {run:runId, stops:[], calls:0, posts:0, level:'control'});
            BridgeApi.sessionDetail = async (h,id) => ({
                session:{id,providerId:'codex',projectAccess:level,messages:[],title:id,workdir:'/mock'},
                taskControlVersion:2, hasLiveRun:!!run, runId:run, canCancel:!!run
            });
            BridgeApi.attachStream = (h,id,cb,signal) => new Promise((resolve,reject) => {
                calls++;
                window.reply = cb;
                window.closeStream = resolve;
                window.drop = () => reject(Error('offline'));
                signal.addEventListener('abort', () => resolve());
            });
            BridgeApi.sendMessageStream = (h,id,body,cb,signal) => {
                posts++;
                window.submitted = body;
                return BridgeApi.attachStream(h,id,cb,signal);
            };
            BridgeApi.cancelSession = async (h,id,r) => {stops.push(r);return {cancelled:true}};
            BridgeApi.sessions = async () => ({sessions:[]});
            BridgeApi.providers = async () => ({providers:[]});
            await openChat('A');
        }""", run)
        return p

    def _refresh_run(self, run):
        self.page.evaluate("""r => {
            window.run = r;
            window.before = testChat.state.activeSession;
            document.getElementById('btnChatRefresh').click();
        }""", run)
        self.page.wait_for_function('testChat.state.activeSession !== before')

    def test_queue_receipt_before_eof(self):
        p = self._open_stop_fixture('')
        p.locator('#chatInput').fill('submit once')
        p.locator('#btnChatSend').click()
        self.assertEqual(p.evaluate('submitted.expectedTarget'), {
            'providerId': 'codex', 'originForm': '', 'canonicalSessionId': 'A',
            'workdir': '/mock', 'projectAccess': 'control',
        })
        p.evaluate("reply({type:'queued',text:'已加入电脑端发送队列'})")
        self._refresh_run('')
        self._refresh_run('')
        self.assertTrue(p.locator('#btnChatSend').is_visible())
        p.evaluate('closeStream()')
        self.assertEqual(p.evaluate('[posts,!!testChat.state.streaming]'), [1, False])

    def _delay_stop(self, p):
        p.evaluate("""() => {
            testChat.BridgeApi.cancelSession = async (h,id,r) => {
                stops.push(r);
                return new Promise((resolve, reject) => {
                    window.finishStop = cancelled => resolve({cancelled});
                    window.failStop = () => reject(new TypeError('network failed'));
                });
            };
        }""")
        p.locator('#btnChatStop').click()
        p.wait_for_function("testChat.state.streaming?.stopping")

    def test_refused_stop_preserves_latest_permission(self):
        p = self._open_stop_fixture()
        button = p.locator('#btnChatStop')
        for refresh in (False, True):
            for action in ('finishStop(false)', 'failStop()'):
                with self.subTest(refresh=refresh, action=action):
                    self._delay_stop(p)
                    if refresh:
                        self._refresh_run('a')
                    self.assertFalse(button.is_visible())
                    p.evaluate(action)
                    p.wait_for_function("!testChat.state.streaming.stopping")
                    self.assertTrue(button.is_visible() and button.is_enabled())
        self._delay_stop(p)
        p.evaluate("window.level = 'view'")
        self._refresh_run('a')
        p.evaluate("failStop()")
        self.assertFalse(button.is_visible())
        self.assertTrue(p.locator('#chatInput').is_disabled())
        self.assertEqual(p.evaluate('stops'), ['a'] * 5)

    def test_stop_response_across_reconnect_idle_and_switch(self):
        p = self._open_stop_fixture()
        self._delay_stop(p)
        p.evaluate('drop()')
        p.wait_for_function('calls === 2')
        p.evaluate('finishStop(true)')
        self.assertFalse(p.locator('#btnChatStop').is_visible())
        self._refresh_run('')
        self.assertTrue(p.locator('#ackStopWarning').is_visible())
        self._refresh_run('b')
        self._delay_stop(p)
        self._refresh_run('c')
        p.evaluate('finishStop(true)')
        self.assertTrue(p.locator('#btnChatStop').is_visible())
        self.assertTrue(p.locator('#ackStopWarning').is_visible())
        self._delay_stop(p)
        self._refresh_run('')
        p.evaluate('finishStop(false)')
        self.assertTrue(p.locator('#btnChatSend').is_visible())
        self.assertTrue(p.locator('#ackStopWarning').is_visible())
        self._refresh_run('d')
        self._delay_stop(p)
        p.evaluate("window.run='different';testChat.openChat('B')")
        p.evaluate('finishStop(true)')
        self.assertTrue(p.locator('#btnChatStop').is_visible())
        self.assertFalse(p.locator('#ackStopWarning').is_visible())
        self.assertEqual(p.evaluate('[stops,posts]'), [['a','b','c','d'],0])

    def test_stop_survives_reconnect_but_not_a_new_run(self):
        p = self._open_stop_fixture()
        p.locator('#btnChatStop').click()
        p.wait_for_function("testChat.state.streaming?.stopRequested")
        self._refresh_run('a')
        self.assertFalse(p.locator('#btnChatStop').is_visible())
        p.evaluate('drop()')
        p.wait_for_function("calls===2")
        self.assertFalse(p.locator('#btnChatStop').is_visible())
        p.evaluate("document.querySelector('#btnChatStop').click()")
        self.assertEqual(p.evaluate('stops'), ['a'])
        self._refresh_run('b')
        self.assertTrue(p.locator('#btnChatStop').is_visible())
        p.evaluate("window.level='view'")
        self._refresh_run('b')
        self.assertFalse(p.locator('#btnChatStop').is_visible())
        self.assertTrue(p.locator('#chatInput').is_disabled())

    def test_unconfirmed_stop_after_idle_stays_with_original_chat(self):
        p = self._open_stop_fixture()
        p.locator('#btnChatStop').click()
        p.wait_for_function("testChat.state.streaming?.stopRequested")
        self._refresh_run('')
        p.evaluate("reply({type:'error',outcome:'failed',text:'old-result',runId:'a'})")
        self.assertIn('未确认', p.locator('#toast').text_content())
        self.assertTrue(p.locator('#ackStopWarning').is_visible())
        p.evaluate("testChat.openChat('B')")
        self.assertFalse(p.locator('#ackStopWarning').is_visible())
        p.evaluate("testChat.openChat('A')")
        p.locator('#ackStopWarning').click()
        self._refresh_run('')
        self.assertFalse(p.locator('#ackStopWarning').is_visible())
        self.assertEqual(p.evaluate('posts'), 0)

    def test_legacy_task_controls_and_run_rollover(self):
        p = self.page
        p.wait_for_function('!!window.testChat')
        p.evaluate("""async () => {
            const {state, BridgeApi, switchActiveHost, openChat} = testChat;
            state.hosts = [{id:'one'}];
            switchActiveHost('one');
            window.stops = [];
            window.control = {queue:[{id:'old',prompt:'legacy'}]};
            BridgeApi.sessionDetail = async (h,id) => ({
              session:{id, title:id, projectAccess:'control', providerId:'codex', running:true},
              ...window.control
            });
            BridgeApi.attachStream = (h,id,cb,signal) => new Promise(done => {
              window.streamEvent = cb;
              signal.addEventListener('abort', () => done());
            });
            BridgeApi.cancelSession = async (h,id,run) => {stops.push(run);return {cancelled:false}};
            BridgeApi.sessions = async () => ({sessions:[]});
            BridgeApi.providers = async () => ({providers:[]});
            await openChat('session');
        }""")
        self.assertTrue(p.locator('#taskCompatibility').is_visible())
        self.assertFalse(p.locator('#btnChatStop').is_visible())
        self.assertEqual(p.locator('#chatQueue button').count(), 0)
        p.evaluate("""() => {
          const stop = document.querySelector('#btnChatStop');
          stop.click();
          streamEvent({type:'delta', runId:'old', text:'legacy'});
          stop.click();
        }""")
        self.assertEqual(p.evaluate('stops'), [])
        p.evaluate("""() => {
          window.control = {taskControlVersion:1,hasLiveRun:true,canCancel:true,runId:'legacy'};
          return testChat.openChat('session');
        }""")
        self.assertTrue(p.locator('#taskCompatibility').is_visible())
        self.assertFalse(p.locator('#btnChatStop').is_visible())
        p.evaluate("""() => {
          window.control = {taskControlVersion:2,hasLiveRun:true,canCancel:true,runId:'active'};
          return testChat.openChat('session');
        }""")
        self.assertFalse(p.locator('#taskCompatibility').is_visible())
        p.locator('#btnChatStop').click()
        self.assertEqual(p.evaluate('stops'), ['active'])
        p.evaluate("""() => {
          window.control = {taskControlVersion:2,hasLiveRun:true,canCancel:false,runId:'next'};
          streamEvent({type:'delta',runId:'next',text:'wrong turn'});
          document.querySelector('#btnChatStop').click();
        }""")
        p.wait_for_function('testChat.state.streaming?.runId === "next"')
        self.assertFalse(p.locator('#btnChatStop').is_visible())
        self.assertEqual(p.evaluate('stops'), ['active'])
        self.assertNotIn('wrong turn', p.locator('#chatMessages').inner_text())

    def test_chat_owned_controls_and_failed_draft(self):
        p = self.page
        p.wait_for_function('!!window.testChat')
        p.evaluate("""async () => {
            const {state, BridgeApi, switchActiveHost, openChat} = testChat;
            state.hosts = [{id:'one'}];
            switchActiveHost('one');
            window.owned = false;
            window.stops = [];
            window.removed = [];
            window.aborted = false;
            window.running = true;
            BridgeApi.sessionDetail = async (h,id) => ({
              session:{id, title:id, projectAccess:'chat', providerId:'codex', workdir:'/demo'},
              canonicalSessionId:'canonical', hasLiveRun:running, canCancel:owned, runId:'run +1',
              queue: [{id:'mine', prompt:'pending', canRemove:true, interrupted:true},
                      {id:'other', prompt:'shared', canRemove:false}]
            });
            BridgeApi.attachStream = (h,id,cb,signal) => new Promise(done => {
              signal.addEventListener('abort', () => {window.aborted=true; done()});
            });
            BridgeApi.removeQueued = async (h,id,qid) => {removed.push(qid); return {queue:[]}};
            BridgeApi.cancelSession = async (h,id,run) => {stops.push([id,run]);return {cancelled:false}};
            BridgeApi.sendMessageStream = () => new Promise((resolve,reject) => {
              window.failSend = () => reject(Error('offline'));
            });
            BridgeApi.sessions = async () => ({sessions:[]});
            BridgeApi.providers = async () => ({providers:[]});
            await openChat('alias');
        }""")
        self.assertFalse(p.locator('#btnChatStop').is_visible())
        self.assertEqual(p.locator('#chatQueue [data-qid]').count(), 1)
        p.locator('#chatQueue [data-qid]').click()
        self.assertEqual(p.evaluate('removed'), ['mine'])
        p.evaluate('window.owned=true; document.querySelector("#btnChatRefresh").click()')
        p.locator('#btnChatStop').click()
        self.assertEqual(p.evaluate('stops'), [['alias', 'run +1']])
        self.assertFalse(p.evaluate('aborted'))
        self.assertTrue(p.evaluate('!!testChat.state.streaming'))
        p.evaluate('window.running=false; testChat.openChat("alias")')
        field = p.locator('#chatInput')
        field.fill('unfinished')
        p.locator('#btnChatSend').click()
        p.evaluate('failSend()')
        self.assertEqual(field.input_value(), 'unfinished')
        p.locator('#btnChatSend').click()
        field.fill('new draft')
        p.evaluate('failSend()')
        self.assertEqual(field.input_value(), 'new draft')
        p.locator('#recoverPrompt').click()
        self.assertEqual(field.input_value(), 'unfinished')
        p.locator('#recoverPrompt').click()
        self.assertEqual(field.input_value(), 'new draft')
        p.evaluate('testChat.openChat("canonical")')
        self.assertEqual(field.input_value(), 'new draft')

    def test_changed_project_keeps_rejected_draft_at_original_access(self):
        p = self.page
        p.wait_for_function('!!window.testChat')
        p.evaluate("""async () => {
          const {state, BridgeApi, switchActiveHost, openChat} = testChat;
          state.hosts = [{id:'one'}];
          switchActiveHost('one');
          window.dir = '/A';
          window.access = 'chat';
          window.sent = [];
          BridgeApi.sessionDetail = async (h,id) => ({
            session:{id, providerId:'codex', workdir:dir, originForm:'desktop', projectAccess:access},
            canonicalSessionId:'shared', hasLiveRun:false
          });
          BridgeApi.sessions = async () => ({sessions:[]});
          BridgeApi.providers = async () => ({providers:[]});
          BridgeApi.sendMessageStream = async (h,id,body) => {
            sent.push(body.expectedTarget);
            throw Error('project changed');
          };
          await openChat('alias');
        }""")
        field = p.locator('#chatInput')
        field.fill('private to A')
        p.evaluate("window.dir='/B';window.access='control'")
        p.locator('#btnChatSend').click()
        p.wait_for_function('!testChat.state.activeSession')
        p.evaluate("testChat.openChat('alias')")
        self.assertEqual(field.input_value(), '')
        self.assertEqual(p.evaluate('sent.length'), 1)
        p.evaluate("window.dir='/A';testChat.openChat('alias')")
        self.assertEqual(field.input_value(), 'private to A')
        p.locator('#btnChatSend').click()
        p.wait_for_function('sent.length===2 && !testChat.state.streaming')
        self.assertEqual(p.evaluate('sent'), [dict(providerId='codex', workdir='/A',
                         originForm='desktop', canonicalSessionId='shared', projectAccess='chat')] * 2)
        field.fill('')
        field.fill('explicitly new')
        p.locator('#btnChatSend').click()
        self.assertEqual(p.evaluate('sent[2].projectAccess'), 'control')

    def test_refresh_before_rejection_keeps_each_draft_with_its_project(self):
        p = self.page
        p.wait_for_function('!!window.testChat')
        p.evaluate("""async () => {
          const {state, BridgeApi, switchActiveHost, openChat} = testChat;
          state.hosts = [{id:'one'}]; switchActiveHost('one');
          window.dir = '/A'; window.access = 'chat'; window.sent = []; window.receipts = [];
          BridgeApi.sessionDetail = async (h,id) => ({
            session:{id,providerId:'antigravity',workdir:dir,originForm:'desktop',projectAccess:access},
            canonicalSessionId:'shared',hasLiveRun:false
          });
          BridgeApi.sessions = async () => ({sessions:[]});
          BridgeApi.providers = async () => ({providers:[]});
          BridgeApi.sendMessageStream = (h,id,body,onEvent) => {
            sent.push(body);
            return new Promise((resolve,reject) => receipts.push(ok => {
              if (!ok) return reject(Error('offline'));
              onEvent({type:'queued'}); resolve();
            }));
          };
          await openChat('alias');
        }""")
        field = p.locator('#chatInput')
        send = p.locator('#btnChatSend')
        recover = p.locator('#recoverPrompt')
        field.fill('  from A  ')
        send.click()
        p.evaluate("window.dir='/B'")
        p.locator('#btnChatRefresh').click()
        p.wait_for_function('!testChat.state.activeSession')
        p.evaluate("receipts[0](false); testChat.openChat('alias')")
        self.assertEqual(field.input_value(), '')
        self.assertFalse(recover.is_visible())
        p.evaluate("window.dir='/A'; window.access='control'; testChat.openChat('alias')")
        self.assertEqual(p.evaluate('sent.length'), 1)
        recover.click()
        self.assertEqual(field.input_value(), '  from A  ')
        send.click()
        self.assertEqual(p.evaluate('sent[1].expectedTarget.projectAccess'), 'chat')

        # Newer input survives two detached requests and their reverse-order
        # replies. A late acceptance only removes its own copy.
        p.evaluate("testChat.openChat('alias')")
        field.fill('accepted')
        send.click()
        p.evaluate("testChat.openChat('alias')")
        field.fill('new draft')
        p.evaluate("receipts[2](true); receipts[1](false)")
        self.assertEqual(field.input_value(), 'new draft')
        recover.click()
        self.assertEqual(field.input_value(), '  from A  ')
        recover.click()
        self.assertEqual(field.input_value(), 'new draft')
        self.assertEqual(p.evaluate("sent.map(s=>s.expectedTarget.workdir)"), ['/A'] * 3)

        # Revocation also invalidates a still-pending receipt and any backups.
        send.click()
        p.evaluate("window.access='view'; testChat.openChat('alias')")
        self.assertTrue(field.is_disabled())
        p.evaluate("receipts[3](false); window.access='control'; testChat.openChat('alias')")
        self.assertEqual(field.input_value(), '')
        self.assertFalse(recover.is_visible())
        self.assertEqual(p.evaluate('sent.length'), 4)

    def _policy_fixture(self):
        p = self.page
        p.wait_for_function('!!window.testChat')
        p.evaluate("""async () => {
          const {state, BridgeApi, switchActiveHost, openChat} = testChat;
          state.hosts = [{id:'one'}, {id:'two'}];
          switchActiveHost('one');
          window.posts = []; window.receipts = []; window.checks = [];
          window.access = 'chat'; window.dir = '/A';
          BridgeApi.health = async () => ({latencyMs:1});
          BridgeApi.sessions = async () => ({sessions:[]});
          BridgeApi.providers = async () => ({providers:[]});
          BridgeApi.approvals = async () => ({items:[]});
          BridgeApi.eventsStream = (h,cb,signal) => new Promise(resolve => {
            window.broadcast = () => cb({type:'project_access_changed'});
            signal.addEventListener('abort',resolve);
          });
          BridgeApi.sessionDetail = async (h,id) => {
            const result = window.hold ? await new Promise(done => checks.push(done)) : access;
            if (typeof result === 'number') throw Object.assign(Error('detail failed'),{status:result});
            return {session:{id,providerId:'antigravity',workdir:id==='C'?'/C':dir,
                     originForm:'desktop',projectAccess:result,messages:[]},
                    canonicalSessionId:id==='alias'?'shared':id,hasLiveRun:false};
          };
          BridgeApi.sendMessageStream = (h,id,body,cb) => {
            posts.push([h.id,id,body.prompt,body.expectedTarget.workdir,body.expectedTarget.projectAccess]);
            return new Promise((resolve,reject) => receipts.push(status => {
              if (status !== 202) return reject(Object.assign(Error('send failed'),{status}));
              cb({type:'queued'}); resolve();
            }));
          };
          state.lastVisibleAt = 0;
          document.dispatchEvent(new Event('visibilitychange'));
          await openChat('C');
        }""")
        p.wait_for_function('!!window.broadcast')
        field = p.locator('#chatInput')
        field.fill('saved in C')
        p.evaluate("testChat.openChat('alias')")
        return field, p.locator('#recoverPrompt')

    def test_policy_broadcast_keeps_writable_drafts_and_settles_only_own_post(self):
        p = self.page
        field, recover = self._policy_fixture()
        for i, (status, early) in enumerate(((409, False), (409, True), (0, False), (202, False))):
            with self.subTest(status=status, receipt_before_event=early):
                sid = 'case' + str(i)
                p.evaluate("id => { window.access='chat'; return testChat.openChat(id) }", sid)
                field.fill('pending in A')
                p.locator('#btnChatSend').click()
                field.fill('newer in A')
                if early:
                    p.evaluate('receipts.at(-1)(409)')
                p.evaluate("window.access='control'; broadcast()")
                p.wait_for_function("testChat.state.activeSession?.projectAccess === 'control'")
                if not early:
                    p.evaluate('status => receipts.at(-1)(status)', status)
                p.evaluate("testChat.openChat('C')")
                self.assertEqual(field.input_value(), 'saved in C')
                self.assertFalse(recover.is_visible())
                p.evaluate("id => testChat.openChat(id)", sid)
                self.assertEqual(field.input_value(), 'newer in A')
                self.assertEqual(recover.is_visible(), status != 202)
                if status != 202:
                    recover.click()
                    self.assertEqual(field.input_value(), 'pending in A')
                self.assertEqual(p.evaluate('posts.length'), i * 2 + 1)
                self.assertEqual(p.evaluate('posts.at(-1)'), ['one', sid, 'pending in A', '/A', 'chat'])
                # Only the explicit resend may post again, still capped at chat.
                p.locator('#btnChatSend').click()
                self.assertEqual(p.evaluate('posts.at(-1)[4]'), 'chat')
                p.evaluate('receipts.at(-1)(202)')

    def test_overlapping_policy_checks_lock_and_only_latest_can_purge(self):
        p = self.page
        field, recover = self._policy_fixture()
        field.fill('pending')
        p.locator('#btnChatSend').click()
        field.fill('newer')
        p.evaluate('window.hold=true; broadcast(); broadcast()')
        self.assertTrue(field.is_disabled())
        self.assertEqual(field.input_value(), '')
        self.assertFalse(recover.is_visible())
        self.assertEqual(p.evaluate('checks.length'), 2)
        p.evaluate("checks[1]('control')")
        p.wait_for_function('!chatInput.disabled')
        p.evaluate('checks[0](403)')
        self.assertEqual(field.input_value(), 'newer')
        self.assertTrue(recover.is_visible())
        p.evaluate('broadcast(); broadcast(); checks[2](403); checks[3](403)')
        p.wait_for_function("!document.querySelector('#chatView.open')")
        self.assertTrue(field.is_disabled())
        p.evaluate("receipts[0](409); window.hold=false; testChat.openChat('shared')")
        self.assertEqual(field.input_value(), '')
        self.assertFalse(recover.is_visible())
        self.assertEqual(p.evaluate('posts'), [['one','alias','pending','/A','chat']])
        p.evaluate("testChat.openChat('C')")
        self.assertEqual(field.input_value(), 'saved in C')

    def test_policy_refresh_cannot_follow_alias_to_another_project(self):
        p = self.page
        field, recover = self._policy_fixture()
        field.fill('pending A')
        p.locator('#btnChatSend').click()
        field.fill('unsent A')
        p.evaluate("window.dir='/B'; testChat.openChat('alias')")
        self.assertEqual(field.input_value(), '')
        field.fill('unsent B')
        p.evaluate("window.dir='/A'; broadcast()")
        p.wait_for_function("!document.querySelector('#chatView.open')")
        p.evaluate('receipts[0](409)')
        self.assertTrue(field.is_disabled())
        self.assertEqual(field.input_value(), '')
        self.assertFalse(recover.is_visible())
        p.evaluate("window.dir='/B'; testChat.openChat('alias')")
        self.assertEqual(field.input_value(), 'unsent B')
        self.assertFalse(recover.is_visible())
        p.evaluate("window.dir='/A'; testChat.openChat('alias')")
        self.assertEqual(field.input_value(), 'unsent A')
        recover.click()
        self.assertEqual(field.input_value(), 'pending A')
        self.assertEqual(p.evaluate('posts.length'), 1)

    def test_inactive_denial_is_scoped_to_host_and_canonical_chat(self):
        p = self.page
        field, recover = self._policy_fixture()
        field.fill('pending')
        p.locator('#btnChatSend').click()
        field.fill('host one')
        p.evaluate("testChat.switchActiveHost('two'); testChat.openChat('alias')")
        field.fill('host two')
        p.evaluate("testChat.switchActiveHost('one'); window.access=503; testChat.openChat('alias')")
        self.assertTrue(field.is_disabled())
        p.evaluate("window.access='chat'; testChat.openChat('shared')")
        self.assertEqual(field.input_value(), 'host one')
        self.assertTrue(recover.is_visible())
        p.evaluate("testChat.openChat('C')")
        p.evaluate("window.access=403; testChat.openChat('alias')")
        self.assertTrue(field.is_disabled())
        p.evaluate("receipts[0](409); window.access='control'; testChat.openChat('shared')")
        self.assertEqual(field.input_value(), '')
        self.assertFalse(recover.is_visible())
        p.evaluate("testChat.openChat('C')")
        self.assertEqual(field.input_value(), 'saved in C')
        p.evaluate("testChat.switchActiveHost('two'); testChat.openChat('alias')")
        self.assertEqual(field.input_value(), 'host two')
        self.assertEqual(p.evaluate('posts.length'), 1)

    def test_git_preview_matches_exact_row_and_ignores_late_reply(self):
        p = self.page
        p.evaluate("""async () => {
            const {state, BridgeApi, openChat, switchActiveHost} = testChat;
            state.hosts = [{id:'one'}];
            switchActiveHost('one');
            const session = {id:'same', providerId:'codex', workdir:'/a', projectAccess:'control'};
            BridgeApi.sessionDetail = async () => ({session});
            BridgeApi.gitStatus = async () => ({isGitRepo:true, workdir:'/a', files:[
                {path:' draft.txt', untracked:true, version:'before'},
                {path:'draft.txt', originalPath:'old', status:'R', version:'after'},
            ]});
            window.reads = [];
            BridgeApi.gitDiff = (h,id,path,untracked,version) => {
                reads.push([id,path,untracked,version]);
                if (untracked) return new Promise(resolve => window.finishOld = resolve);
                return Promise.resolve({diff:'+latest'});
            };
            await openChat('same');
            document.querySelector('#btnChatGit').click();
        }""")
        files = p.locator('#diffBody .diff-file')
        files.first.wait_for()
        self.assertIn('" draft.txt"', files.first.text_content())
        self.assertIn('old → draft.txt', files.last.text_content())
        files.first.click()
        files.last.click()
        p.wait_for_function("document.querySelector('#diffCodeArea').textContent.includes('latest')")
        p.evaluate("() => finishOld({diff:'+stale'})")
        self.assertEqual(p.evaluate("reads"), [
            ['same', ' draft.txt', True, 'before'], ['same', 'draft.txt', False, 'after'],
        ])
        self.assertIn('latest', p.locator('#diffCodeArea').text_content())

    def test_queue_snapshot_and_drafts_across_origins(self):
        p = self.page
        p.wait_for_function('!!window.testChat')
        p.evaluate("""async () => {
            const {state, BridgeApi, switchActiveHost, openChat} = testChat;
            state.hosts = [{id:'one'}];
            switchActiveHost('one');
            window.removed = [];
            const queue = [
              {id:'first', canRemove:true}, {id:'other', canRemove:false},
              {id:'legacy'}, {id:'second', canRemove:true}
            ];
            BridgeApi.sessionDetail = async (h,id) => ({
              session:{id, providerId:'codex', workdir:'/demo', originForm:id, projectAccess:'control'},
              canonicalSessionId:'shared', queue:[...queue]
            });
            BridgeApi.removeQueued = async (h,id,qid) => {
              removed.push([id,qid]);
              if (qid === 'first') {
                const incoming = {id:'new', canRemove:true};
                queue.push(incoming);
                state.activeSession.queue.push(incoming);
              }
              const index = queue.findIndex(q => q.id === qid);
              if (index >= 0) queue.splice(index, 1);
              return {queue:[...queue]};
            };
            await openChat('cli');
        }""")
        self.assertEqual(p.locator('#chatQueue [data-qid]').count(), 2)
        p.locator('#chatQueue [data-clear]').click()
        p.locator('#chatQueue [data-qid="new"]').wait_for()
        self.assertEqual(p.evaluate('removed'), [['cli', 'first'], ['cli', 'second']])
        self.assertEqual(p.evaluate('testChat.state.activeSession.queue.map(q => q.id)'),
                         ['other', 'legacy', 'new'])

        field = p.locator('#chatInput')
        field.fill('CLI draft')
        p.evaluate('testChat.openChat("desktop")')
        self.assertEqual(field.input_value(), '')
        field.fill('Desktop draft')
        p.evaluate('testChat.openChat("cli")')
        self.assertEqual(field.input_value(), 'CLI draft')
        p.evaluate('testChat.openChat("desktop")')
        self.assertEqual(field.input_value(), 'Desktop draft')

    def test_stream_gaps_and_truncation(self):
        page = self.page
        page.wait_for_function('!!window.testChat')
        cases = [
            ('{"type":"delta","seq":1,"through":3}', '{"type":"done","seq":4}', True),
            ('{"type":"delta","seq":1,"through":3}', '{"type":"done","seq":5}', False),
            ('{"type":"delta","seq":1}', '{"type":"done"}', False),
            ('{"type":"delta","seq":1}', '', False),
            ('malformed', '{"type":"done"}', False),
            ('{"type":"delta"}', '{"type":"done"}', True),
        ]
        for first, end, ok in cases:
            body = ''.join('data: ' + item + '\n\n' for item in (first, end) if item)
            page.route("**/api/v1/sessions/s/stream", lambda r: r.fulfill(
                body=body, content_type='text/event-stream'), times=1)
            result = page.evaluate("""async () => {
                const host = {deviceId:'test', baseUrl:location.origin, sharedKey:btoa('a'.repeat(32))};
                const events = [];
                try { await testChat.BridgeApi.attachStream(host, 's', e => events.push(e.type)); }
                catch { return false; }
                return events.join() === 'delta,done';
            }""")
            self.assertEqual(result, ok, body)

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
            # The visual viewport height updates on the next animation frame.
            # Wait only for the resize, then compare all three boxes in one layout.
            page.wait_for_function("""size => {
                const modal = document.querySelector('#pairModal');
                return modal.clientWidth === size.width && modal.clientHeight === size.height;
            }""", arg=size)
            video, frame, guide = page.evaluate("""() =>
                ['#qrVideo', '.qr-cam-box', '.qr-reticle'].map(selector => {
                    const {x, y, width, height} = document.querySelector(selector).getBoundingClientRect();
                    return {x, y, width, height};
                })""")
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
