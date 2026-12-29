package provider

import "testing"

func TestNativeAgyCrossModeOwnership(t *testing.T) {
	writer := getAgyACPClient("fake-test", "antigravity")
	reader := getAgyReadonlyACPClient("fake-test", "antigravity")
	w, e := writer.reserveTurn("same-thread", &acpApprovalTurn{readOnly: false})
	if e != nil {
		t.Fatal(e)
	}
	r, e := reader.reserveTurn("same-thread", &acpApprovalTurn{readOnly: true})
	if e == nil {
		r()
		t.Error("same native thread reserved on both ACP clients")
	}
	if _, ok := reader.nativeTurns.Load("same-thread"); ok {
		t.Error("approval ownership crossed processes")
	}
	for _, item := range []struct {
		client *agyACPClient
		id     string
	}{{reader, "another-thread"}, {getAgyReadonlyACPClient("fake-test", "antigravity-cli"), "same-thread"}} {
		release, err := item.client.reserveTurn(item.id, &acpApprovalTurn{readOnly: true})
		if err != nil {
			t.Error("independent thread blocked:", err)
		} else {
			release()
		}
	}
	w()
	r, e = reader.reserveTurn("same-thread", &acpApprovalTurn{readOnly: true})
	if e != nil {
		t.Fatal("ownership was not released:", e)
	}
	defer r()
	if release, err := writer.reserveTurn("same-thread", &acpApprovalTurn{}); err == nil {
		release()
		t.Fatal("writer displaced read-only owner")
	}
}
