# Contributing to MeshDesk

## From issue to pull request

1. [Search the issues](https://github.com/fjl-gj/meshdesk/issues) before opening a [bug report or feature request](https://github.com/fjl-gj/meshdesk/issues/new/choose). Redact tokens, pairing codes, messages and private project details.
2. Start a focused branch from `develop`. Include regression tests with the change. Reference the issue with `Refs #123` and open the PR against `develop`. Include the test results, known limitations and a rollback plan.
3. Run the relevant [checks](.github/workflows/develop.yml) locally. For UI changes, run `node --test scripts/*.test.mjs` and test the PWA with Playwright WebKit. For Go changes, run `go vet ./...` and `go test ./...` in each changed service. For mobile changes, run `flutter analyze` and `flutter test` from `apps/mobile`.

## Maintainer checklist

- Triage defects as `bug` and requests as `enhancement`. Assign a milestone only when a change is planned for a version.
- Integrate `main` changes into `develop` before opening a promotion PR from `develop` to `main`. Use `Fixes #123` for each issue the PR resolves. Keep deferred requests open.
- Resolve discussions and wait for all required checks on the current revision. Use a merge commit to preserve history. Fast-forward `develop` to the merged `main` commit if no newer work has landed.
- Merging and publishing are separate. After explicit release approval, verify the tested `main` tip, component versions, release notes and `versions.json`. Only a new `v<release>` tag pushed on that commit can publish through the [release workflow](.github/workflows/ci.yml). Check the published files and manifest before closing the milestone.

## 中文贡献指南

1. 先[查重](https://github.com/fjl-gj/meshdesk/issues)，再[提交缺陷或功能建议](https://github.com/fjl-gj/meshdesk/issues/new/choose)。截图和日志需移除密钥、配对码、私有路径及聊天内容。
2. 从 `develop` 创建短期分支，每项改动附带回归测试。提交说明用 `Refs #123` 引用问题，向 `develop` 提交 PR，写明验证结果、已知限制和回退方法。按改动范围执行[本地检查](.github/workflows/develop.yml)。
3. 维护者给缺陷加 `bug`，给需求加 `enhancement`。确定版本计划后再分配里程碑。
4. 先将 `main` 的变动同步到 `develop`，再由 `develop` 向 `main` 提交 PR。逐项用 `Fixes #123` 标记合并即解决的问题，未完需求保持开放。解决讨论、通过必需检查后用合并提交保留历史。若期间没有新改动，将 `develop` 快进到合并后的 `main`。
5. 合并不会发布。正式发布需另行授权，核对 `main` 最新提交的检查结果、组件版本、发行说明及 `versions.json`。仅在该提交上推送匹配 `v<release>` 的新标签触发[发布流程](.github/workflows/ci.yml)，核对发布文件和清单后再关闭里程碑。
