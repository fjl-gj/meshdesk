package provider

import (
	"os"
	"path/filepath"
	"strings"
)

const dshManagedHeader = "# managed-by: meshdesk (auto-inherited from web profile)"

// parseDshWebAccountConfig inspects ~/.dsh/profiles/web/cordis.patch.yml and
// returns (true, model) when the user signed in via `dsh --profile web` using
// the zero-API-key `deepseek-account` provider.
func parseDshWebAccountConfig(raw string) (ok bool, model string) {
	hasAccount := false
	for _, line := range strings.Split(raw, "\n") {
		trimmed := strings.TrimSpace(line)
		if trimmed == "" || strings.HasPrefix(trimmed, "#") {
			continue
		}
		k, v, found := strings.Cut(trimmed, ":")
		if !found {
			continue
		}
		key := strings.ToLower(strings.TrimSpace(k))
		val := strings.Trim(strings.TrimSpace(v), `"'`)
		if key == "provider" && strings.EqualFold(val, "deepseek-account") {
			hasAccount = true
		}
		if key == "model" && val != "" && model == "" {
			model = val
		}
	}
	if !hasAccount {
		return false, ""
	}
	if model == "" {
		model = "deepseek-flash"
	}
	return true, model
}

// syncDshWebAccountToACP mirrors a `dsh --profile web` deepseek-account login
// into ~/.dsh/profiles/acp/cordis.patch.yml unless DEEPSEEK_API_KEY is set or
// the user already customized the acp profile provider manually.
// Returns true when the acp patch file was created or updated.
func syncDshWebAccountToACP(homeDir string, envHasAPIKey bool) bool {
	if envHasAPIKey || strings.TrimSpace(homeDir) == "" {
		return false
	}
	webPath := filepath.Join(homeDir, ".dsh", "profiles", "web", "cordis.patch.yml")
	webBytes, err := os.ReadFile(webPath)
	if err != nil {
		return false
	}
	ok, model := parseDshWebAccountConfig(string(webBytes))
	if !ok {
		return false
	}

	acpPath := filepath.Join(homeDir, ".dsh", "profiles", "acp", "cordis.patch.yml")
	existingBytes, err := os.ReadFile(acpPath)
	if err == nil {
		existing := string(existingBytes)
		isManaged := strings.Contains(existing, dshManagedHeader)
		hasCustomProvider := strings.Contains(strings.ToLower(existing), "provider:")
		if hasCustomProvider && !isManaged {
			return false
		}
	}

	content := dshManagedHeader + "\n" +
		"- id: acp\n" +
		"  config:\n" +
		"    provider: deepseek-account\n" +
		"    model: " + model + "\n"
	if string(existingBytes) == content {
		return false
	}
	if err := os.MkdirAll(filepath.Dir(acpPath), 0o755); err != nil {
		return false
	}
	return os.WriteFile(acpPath, []byte(content), 0o600) == nil
}

func formatDshError(err error) error {
	if err == nil {
		return nil
	}
	low := strings.ToLower(err.Error())
	if strings.Contains(low, "no api key for provider route") ||
		strings.Contains(low, "deepseek-official") ||
		strings.Contains(low, "not logged in") ||
		strings.Contains(low, "unauthorized") {
		return errDshLoginRequired(err)
	}
	return err
}

func errDshLoginRequired(cause error) error {
	return &dshAuthError{cause: cause}
}

type dshAuthError struct{ cause error }

func (e *dshAuthError) Error() string {
	return "DeepSeek Harness (dsh) 尚未登录或缺少 API Key：请点击 dsh 的绿色「CLI版」标签（自动打开 dsh --profile web 完成网页登录），或配置 DEEPSEEK_API_KEY 后重试。（原始错误: " + e.cause.Error() + "）"
}

func (e *dshAuthError) Unwrap() error { return e.cause }
