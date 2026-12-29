package provider

import (
	"context"
	"encoding/json"
	"fmt"
	"regexp"
	"strconv"
	"strings"
)

var semverExtractRe = regexp.MustCompile(`(\d+)\.(\d+)\.(\d+)(-[0-9A-Za-z.-]+)?`)

func parseCodexSemver(raw string) (major, minor, patch int, pre string, ok bool) {
	m := semverExtractRe.FindStringSubmatch(raw)
	if len(m) < 4 {
		return 0, 0, 0, "", false
	}
	major, _ = strconv.Atoi(m[1])
	minor, _ = strconv.Atoi(m[2])
	patch, _ = strconv.Atoi(m[3])
	if len(m) >= 5 {
		pre = m[4]
	}
	return major, minor, patch, pre, true
}

func isNewerCodexVersion(candVer, curVer string) bool {
	cMaj, cMin, cPat, cPre, cOk := parseCodexSemver(candVer)
	if !cOk {
		return false
	}
	oMaj, oMin, oPat, oPre, oOk := parseCodexSemver(curVer)
	if !oOk {
		return true
	}
	if cMaj != oMaj {
		return cMaj > oMaj
	}
	if cMin != oMin {
		return cMin > oMin
	}
	if cPat != oPat {
		return cPat > oPat
	}
	if oPre != "" && cPre == "" {
		return true
	}
	if oPre == "" && cPre != "" {
		return false
	}
	return cPre > oPre
}

func detectCodexBinary() (string, string) {
	bestBin, bestVer := detectBinary("codex", "codex.cmd", "codex.exe")
	for _, cand := range detectCodexDesktopPaths() {
		if cand == "" || strings.EqualFold(cand, bestBin) {
			continue
		}
		bin, ver := detectBinary(cand)
		if bin == "" {
			continue
		}
		if bestBin == "" || isNewerCodexVersion(ver, bestVer) {
			bestBin, bestVer = bin, ver
		}
	}
	return bestBin, bestVer
}

func isCodexModelUnsupportedErr(err error) bool {
	if err == nil {
		return false
	}
	s := strings.ToLower(err.Error())
	return strings.Contains(s, "model_not_found") ||
		strings.Contains(s, "model_not_in_accessible_catalog") ||
		strings.Contains(s, "is not supported when using codex")
}

type CodexProvider struct{}

func NewCodexProvider() *CodexProvider { return &CodexProvider{} }

func (p *CodexProvider) ID() string { return "codex" }

func (p *CodexProvider) Info() ProviderInfo {
	bin, ver := detectCodexBinary()
	return ProviderInfo{
		ID:          p.ID(),
		Name:        "ChatGPT / Codex",
		Available:   bin != "",
		BinaryPath:  bin,
		Version:     ver,
		Description: "OpenAI Codex CLI（流式 JSONL + 原生多轮续聊）",
		Models:      fetchCodexModels(),
	}
}

func (p *CodexProvider) RunTurn(
	ctx context.Context,
	req TurnRequest,
	emit func(StreamEvent),
) (TurnResult, error) {
	info := p.Info()
	bin := resolveProviderExecBinary(p.ID(), info, req.OriginForm)
	if bin == "" {
		return TurnResult{}, fmt.Errorf("未检测到 codex CLI，请先安装并登录 Codex")
	}

	// Primary path: persistent `codex app-server` JSON-RPC (T3 Code architecture)
	// Supports native thread/resume, real-time token streaming, effort control, and graceful turn/interrupt.
	res, err := getCodexAppServerClient(bin).runTurn(ctx, req, emit)
	if err == nil {
		return res, nil
	}
	if ctx.Err() != nil {
		return res, err
	}
	if strings.TrimSpace(res.AssistantText) == "" && isCodexModelUnsupportedErr(err) {
		cli := getCodexAppServerClient(bin)
		failedModel := strings.TrimSpace(req.Model)
		fallbacks := []string{""}
		for _, m := range fetchCodexModels() {
			id := strings.TrimSpace(m.ID)
			if id != "" && !strings.EqualFold(id, failedModel) {
				fallbacks = append(fallbacks, id)
				if len(fallbacks) >= 3 {
					break
				}
			}
		}
		if len(fallbacks) < 2 {
			fallbacks = append(fallbacks, "gpt-6-sol")
		}
		for _, candModel := range fallbacks {
			if req.RemoteSessionID == "" && res.RemoteSessionID != "" {
				// The unsupported model may already have created a thread.
				// Retry on that same thread, never create a second one.
				req.RemoteSessionID = res.RemoteSessionID
			}
			if candModel == "" && failedModel == "" {
				continue
			}
			label := candModel
			if label == "" {
				label = "Codex 默认模型"
			}
			emit(StreamEvent{
				Type: "status",
				Text: fmt.Sprintf("模型 %s 当前 CLI/账号不可用，已自动切回 %s 重试...", failedModel, label),
			})
			cli.evictThread(strings.TrimSpace(req.RemoteSessionID))
			retryReq := req
			retryReq.Model = candModel
			if r2, e2 := cli.runTurn(ctx, retryReq, emit); e2 == nil {
				return r2, nil
			} else {
				res, err = r2, e2
				if !isCodexModelUnsupportedErr(e2) {
					break
				}
			}
		}
	}
	// Only fall back to one-shot `codex exec` if an older Codex CLI lacks `app-server` support.
	lowerErr := strings.ToLower(err.Error())
	if !strings.Contains(lowerErr, "initialize failed") && !strings.Contains(lowerErr, "unrecognized subcommand") {
		return res, err
	}

	if req.PermissionMode != "full_access" {
		return TurnResult{}, fmt.Errorf("此版本的 Codex 无法保证所选审批或只读模式，请升级 CLI")
	}
	return p.runExecFallback(ctx, bin, req, emit)
}

func (p *CodexProvider) runExecFallback(
	ctx context.Context,
	bin string,
	req TurnRequest,
	emit func(StreamEvent),
) (TurnResult, error) {

	var args []string
	if req.RemoteSessionID != "" {
		// codex exec resume [OPTIONS] [SESSION_ID] [PROMPT] (note: resume does NOT accept --sandbox)
		args = []string{"exec", "resume", "--json", "--skip-git-repo-check"}
		if req.Model != "" && !strings.HasPrefix(req.Model, "MODEL_") {
			args = append(args, "-m", req.Model)
		}
		if eff := normalizeEffort(req.ReasoningEffort); eff != "" {
			args = append(args, "-c", fmt.Sprintf(`model_reasoning_effort="%s"`, eff))
		}
		args = append(args, req.RemoteSessionID, req.Prompt)
	} else {
		args = []string{"exec", "--json", "--skip-git-repo-check", "--sandbox", "workspace-write"}
		if req.Model != "" && !strings.HasPrefix(req.Model, "MODEL_") {
			args = append(args, "-m", req.Model)
		}
		if eff := normalizeEffort(req.ReasoningEffort); eff != "" {
			args = append(args, "-c", fmt.Sprintf(`model_reasoning_effort="%s"`, eff))
		}
		if req.Workdir != "" {
			args = append(args, "-C", req.Workdir)
		}
		args = append(args, req.Prompt)
	}

	emit(StreamEvent{Type: "status", Text: "正在启动 Codex..."})

	var fullText strings.Builder
	remoteID := req.RemoteSessionID

	err := runStreamLines(ctx, bin, args, req.Workdir, func(line string) {
		var evt map[string]any
		if json.Unmarshal([]byte(line), &evt) != nil {
			fullText.WriteString(line + "\n")
			emit(StreamEvent{Type: "delta", Text: line + "\n"})
			return
		}
		typ, _ := evt["type"].(string)
		if tid, ok := evt["thread_id"].(string); ok && tid != "" {
			remoteID = tid
			emit(StreamEvent{Type: "session", RemoteSessionID: tid})
		}
		item, _ := evt["item"].(map[string]any)
		if item == nil {
			return
		}
		itemType, _ := item["type"].(string)
		switch itemType {
		case "agent_message":
			if txt, ok := item["text"].(string); ok && txt != "" && typ == "item.completed" {
				fullText.WriteString(txt)
				emit(StreamEvent{Type: "delta", Text: txt})
			}
		case "command_execution":
			cmd, _ := item["command"].(string)
			emit(StreamEvent{Type: "tool", ToolName: "shell", Text: cmd})
		case "file_change":
			emit(StreamEvent{Type: "tool", ToolName: "file_edit", Text: "正在修改工作区文件"})
		}
	})

	if err != nil {
		return TurnResult{AssistantText: fullText.String(), RemoteSessionID: remoteID}, err
	}
	return TurnResult{AssistantText: strings.TrimSpace(fullText.String()), RemoteSessionID: remoteID}, nil
}
