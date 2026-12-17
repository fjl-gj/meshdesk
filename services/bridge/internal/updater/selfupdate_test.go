package updater

import "testing"

func TestValidateGhProxy(t *testing.T) {
	okCases := []struct {
		in   string
		want string
	}{
		{"", ""},
		{"https://gh-proxy.org", "https://gh-proxy.org/"},
		{"https://gh-proxy.org/", "https://gh-proxy.org/"},
	}
	for _, tc := range okCases {
		got, err := validateGhProxy(tc.in)
		if err != nil || got != tc.want {
			t.Fatalf("validateGhProxy(%q) = (%q, %v), want (%q, nil)", tc.in, got, err, tc.want)
		}
	}
	badCases := []string{
		"http://gh-proxy.org/",
		"https://127.0.0.1:8080/",
		"https://localhost/",
		"https://192.168.1.5/",
		"https://10.0.0.1/",
		"https://169.254.169.254/",
		"file:///etc/passwd",
		"https://user:pass@evil.example/",
	}
	for _, bad := range badCases {
		if _, err := validateGhProxy(bad); err == nil {
			t.Fatalf("expected validateGhProxy(%q) to fail", bad)
		}
	}
}


func TestBuildDownloadCandidatesOrderAndDedup(t *testing.T) {
	raw := "https://github.com/fjl-gj/meshdesk/releases/download/v0.12.29/meshdesk-desktop-windows-amd64.exe"
	c1 := buildDownloadCandidates("", raw)
	if len(c1) != 4 || c1[0] != "https://dl.meshdeskai.com/"+raw || c1[1] != "https://gh-proxy.org/"+raw || c1[2] != "https://ghfast.top/"+raw || c1[3] != raw {
		t.Fatalf("unexpected default candidates: %+v", c1)
	}
	c2 := buildDownloadCandidates("https://dl.meshdeskai.com/", raw)
	if len(c2) != 4 || c2[0] != "https://dl.meshdeskai.com/"+raw {
		t.Fatalf("expected deduped official mirror candidates, got: %+v", c2)
	}
	c3 := buildDownloadCandidates("https://mirror.example.com/", raw)
	if len(c3) != 5 || c3[0] != "https://mirror.example.com/"+raw || c3[1] != "https://dl.meshdeskai.com/"+raw || c3[4] != raw {
		t.Fatalf("expected custom mirror first, official mirror second and direct fallback last, got: %+v", c3)
	}
}
