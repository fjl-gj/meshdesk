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
