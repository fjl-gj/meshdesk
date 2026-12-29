package server

import (
	"context"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/messaging"
	"github.com/fjl-gj/meshdesk/services/bridge/internal/telegrambot"
	"net/http/httptest"
	"os"
	"path/filepath"
	"sync"
	"testing"
	"time"
)

func TestProjectChatOwnerControls(t *testing.T) {
	s, p, _, _, dir := newPolicyFixture(t)
	id := s.store.Create("unit", "own", dir, "").ID
	if err := s.setSessionAccess("chat"); err != nil {
		t.Fatal(err)
	}
	d, _ := s.loadAnySession(id)
	submit := func(dev, prompt string) (*detachedRun, bool, []QueuedTurn) {
		return s.dispatchChatTurn(id, d, p, d.Workdir, prompt, "", "", "mobile", nil, nil, dev)
	}
	r, _, _ := submit("my-phone", "first")
	defer r.cancel()
	select {
	case <-p.started:
	case <-time.After(3 * time.Second):
		t.Fatal("not started")
	}
	owner, other := taskActor{device: "my-phone"}, taskActor{device: "other-phone"}
	_, _, q := submit("my-phone", "later")
	_, _, all := submit("other-phone", "unrelated")
	if len(q) != 1 || len(all) != 2 {
		t.Fatal("not queued")
	}
	if s.taskState(taskActor{local: true}, chat, d)["canCancel"].(bool) || s.taskState(other, chat, d)["canCancel"].(bool) || !s.taskState(owner, chat, d)["canCancel"].(bool) {
		t.Fatal("wrong owner")
	}
	if code, ok := s.cancelTask(other, d, r.runID); code != 403 || ok {
		t.Fatal("other device cancelled")
	}
	if code, ok := s.cancelTask(owner, d, "previous"); code != 409 || ok {
		t.Fatal("stale stop")
	}
	if code, _ := s.withdraw(other, d, q[0].ID); code != 403 {
		t.Fatal("removed other device's item")
	}
	if code, n := s.withdraw(owner, d, ""); code != 200 || n != 1 {
		t.Fatal("failed to remove own queue")
	}
	if rem := s.listQueue(id); len(rem) != 1 || rem[0].Prompt != "unrelated" {
		t.Fatal("wrong queue removed")
	}
	s.revokeDeviceTasks("other-phone")
	if len(s.listQueue(id)) > 0 {
		t.Fatal("revoked device retained")
	}
	w := httptest.NewRecorder()
	req := httptest.NewRequest("POST", "/api/v1/sessions/"+id+"/cancel?runId="+r.runID, nil)
	ctx := context.WithValue(req.Context(), ctxDeviceID, "my-phone")
	ctx = context.WithValue(ctx, ctxSharedKey, make([]byte, 32))
	ctx = context.WithValue(ctx, ctxReqAAD, []byte("fixture"))
	s.mux.ServeHTTP(w, req.WithContext(ctx))
	if w.Code != 200 {
		t.Fatal("chat cancel via encrypted API", w.Code)
	}
	waitRunEnd(t, s, id)
}

func TestProjectWeixinBindingStop(t *testing.T) {
	s, p, _, _, dir := newPolicyFixture(t)
	id := s.store.Create("unit", "wx", dir, "").ID
	if err := s.setSessionAccess("chat"); err != nil {
		t.Fatal(err)
	}
	b := &chatBackend{s}
	d, _ := s.loadAnySession(id)
	owner, release := context.WithCancel(context.Background())
	defer release()
	r, _, _ := s.dispatchOrEnqueueTurn(id, d, p, d.Workdir, "wx", "", "", "weixin", owner)
	defer r.cancel()
	ref, ok := b.ResolveSession(id)
	if !ok || ref.RunID != r.runID {
		t.Fatal("missing live run")
	}
	if b.StopWeixin(context.Background(), ref, false) {
		t.Fatal("wrong binding accepted")
	}
	stale := ref
	stale.RunID = "ended"
	if b.StopWeixin(owner, stale, false) {
		t.Fatal("stale run accepted")
	}
	if !b.StopWeixin(owner, ref, false) {
		t.Fatal("owner refused")
	}
	waitRunEnd(t, s, id)
	if b.StopWeixin(owner, messaging.Session{}, false) {
		t.Fatal("missing target accepted")
	}
}

func TestProjectQueueRecoveryNeverReplays(t *testing.T) {
	s, p, a, _, _ := newPolicyFixture(t)
	id := s.store.Create("unit", "recover", a, "").ID
	path := filepath.Join(filepath.Dir(s.accessPath), "session_queue.json")
	s.loadQueueLocked(path)
	d, _ := s.loadAnySession(id)
	r, _, _ := s.dispatchOrEnqueueTurn(id, d, p, d.Workdir, "first", "", "", "desktop")
	defer r.cancel()
	select {
	case <-p.started:
	case <-time.After(3 * time.Second):
		t.Fatal("not started")
	}
	_, ok, _ := s.dispatchOrEnqueueTurn(id, d, p, d.Workdir, "later", "", "", "desktop")
	if !ok {
		t.Fatal("not queued")
	}
	clone := &Server{store: s.store, allowedDirs: s.allowedDirs}
	raw, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	copyPath := filepath.Join(t.TempDir(), "restored.json")
	if err = os.WriteFile(copyPath, raw, 0600); err != nil {
		t.Fatal(err)
	}
	clone.loadQueueLocked(copyPath)
	clone.tryAdvanceQueue(id)
	if len(clone.listQueue(id)) > 0 {
		t.Fatal("replayed work")
	}
	visible := clone.taskState(taskActor{local: true}, control, d)["queue"].([]QueuedTurn)
	if len(visible) != 2 || !visible[0].WasRunning || visible[1].WasRunning || !visible[1].Interrupted || visible[1].Prompt != "later" {
		t.Fatalf("lost recovery state %+v", visible)
	}
	if code, n := clone.withdraw(taskActor{local: true}, d, ""); code != 200 || n != 2 {
		t.Fatal("recovery cleanup", code, n)
	}
	clone.loadQueueLocked(copyPath)
	if len(clone.interrupted) > 0 {
		t.Fatal("removed work reappeared")
	}
	s.withdraw(taskActor{local: true}, d, "")
	r.cancel()
	waitRunEnd(t, s, id)
}

func TestProjectQueueJournalFailure(t *testing.T) {
	s, _, dir, _, _ := newPolicyFixture(t)
	s.queuePath = filepath.Join(dir, "missing", "tasks.json")
	r := newDetachedRun("a", "", "message", func() {})
	if ok, _ := s.tryRegisterRunOrEnqueue(r, &QueuedTurn{}); ok || s.getRun("a", "") != nil {
		t.Fatal("acknowledged unsaved turn")
	}
}

func TestProjectDowngradeHoldsQueuedEdit(t *testing.T) {
	s, agent, root, _, _ := newPolicyFixture(t)
	id := s.store.Create("unit", "edit", root, "").ID
	d, _ := s.loadAnySession(id)
	run, _, _ := s.dispatchOrEnqueueTurn(id, d, agent, d.Workdir, "first", "", "", "desktop")
	defer run.cancel()
	select {
	case <-agent.started:
	case <-time.After(3 * time.Second):
		t.Fatal("not running")
	}
	if _, queued, _ := s.dispatchOrEnqueueTurn(id, d, agent, d.Workdir, "later", "", "", "desktop"); !queued {
		t.Fatal("not queued")
	}
	if err := s.setAccess(root, "chat"); err != nil {
		t.Fatal(err)
	}
	waitRunEnd(t, s, id)
	q := s.taskState(taskActor{local: true}, chat, d)["queue"].([]QueuedTurn)
	if len(q) != 1 || !q[0].Interrupted || q[0].WasRunning || len(s.listQueue(id)) != 0 {
		t.Fatal("queued edit was silently replayed")
	}
}

func TestProjectWritersWaitOnlyForOverlappingProjects(t *testing.T) {
	s, _, a, b, _ := newPolicyFixture(t)
	first := &detachedRun{dir: a}
	release, ok := s.acquireWriter(context.Background(), first)
	if !ok {
		t.Fatal("first writer")
	}
	other, ok := s.acquireWriter(context.Background(), &detachedRun{dir: b})
	if !ok {
		t.Fatal("unrelated checkout blocked")
	}
	other()
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	for _, dir := range []string{a, filepath.Join(a, "sub"), filepath.Dir(a)} {
		if drop, acquired := s.acquireWriter(ctx, &detachedRun{dir: dir}); acquired {
			drop()
			t.Fatal("overlap admitted", dir)
		}
	}
	done := make(chan struct{})
	go func() {
		defer close(done)
		drop, acquired := s.acquireWriter(context.Background(), &detachedRun{dir: a})
		if !acquired {
			t.Error("second writer denied")
			return
		}
		drop()
	}()
	select {
	case <-done:
		t.Fatal("concurrent write admitted")
	case <-time.After(40 * time.Millisecond):
	}
	release()
	select {
	case <-done:
	case <-time.After(2 * time.Second):
		t.Fatal("writer did not resume")
	}
}

func TestProjectCompetingQueueWithdrawals(t *testing.T) {
	s, _, a, _, _ := newPolicyFixture(t)
	id := s.store.Create("unit", "race", a, "").ID
	d, _ := s.loadAnySession(id)
	if err := s.setAccess(a, "chat"); err != nil {
		t.Fatal(err)
	}
	a = d.Workdir
	var wg sync.WaitGroup
	for i := range 16 {
		wg.Add(1)
		go func(i int) {
			defer wg.Done()
			device := string(rune('A' + i))
			s.enqueueTurn(id, QueuedTurn{dir: a, provider: "unit", Source: "mobile", device: device, ID: device})
			if _, n := s.withdraw(taskActor{device: device}, d, device); n != 1 {
				t.Errorf("withdraw %s returned %d", device, n)
			}
		}(i)
	}
	wg.Wait()
	if len(s.listQueue(id)) > 0 {
		t.Fatal("stranded work")
	}
	// A grant without a chat level must not be able to take ownership.
	if (&chatBackend{s}).StopTelegram(&telegrambot.Job{Grant: &telegrambot.Grant{Context: context.Background()}}, "unknown", false) {
		t.Fatal("unnamed grant accepted")
	}
}
