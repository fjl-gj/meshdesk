package discovery

import "testing"

func TestSanitizeClaudeModel(t *testing.T) {
	cases := []struct {
		in   string
		want string
	}{
		{"<synthetic>", ""},
		{" <synthetic> ", ""},
		{"", ""},
		{"claude-sonnet-4-5", "claude-sonnet-4-5"},
	}
	for _, tc := range cases {
		if got := sanitizeClaudeModel(tc.in); got != tc.want {
			t.Errorf("sanitizeClaudeModel(%q) = %q, want %q", tc.in, got, tc.want)
		}
	}
}
