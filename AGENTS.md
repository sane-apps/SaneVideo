# SaneVideo Agent Instructions

Follow `~/AGENTS.md` first (cross-LLM policy source of truth). This file carries SaneVideo-specific facts.

Philosophy: `~/SaneApps/meta/Brand/NORTH_STAR.md`

## What Is This

Native macOS video recording and editing app. Local recording, editing, and export. Free PolyForm Shield app: setup stays, every feature stays unlocked, Buy is Donate.

## Source Of Truth

- Product behavior and setup: `README.md`
- Development workflow: `DEVELOPMENT.md`
- Architecture: `ARCHITECTURE.md`
- Current session context: `SESSION_HANDOFF.md`
- Project config: `project.yml` (XcodeGen)
- Feature status: [GitHub Issues](https://github.com/sane-apps/SaneVideo/issues)
- Swift services: `SaneVideo/Services/`; UI components: `SaneVideo/Views/`
- Code patterns: `.claude/rules/` directory
- Shared UI: `~/SaneApps/infra/SaneUI/`; hooks/tooling: `~/SaneApps/infra/SaneProcess/`

Product roster & pricing (canonical): see ~/SaneApps/infra/SaneProcess/docs/FLEET_RESOURCES.md (and ~/SaneApps/apps/SaneBar/AGENTS.md for SaneBar v3 details/pricing — never copy-paste prices here).

## Build and test

The order is in SaneProcess `docs/AI_RESOURCES.md`. From this checkout, before a Mini build or test:

```bash
./scripts/SaneMaster.rb github_mac --app SaneVideo --commit SHA
```

Do not prefix that with ruby. `SHA` is the full commit. `scripts/SaneMaster.rb` remains the CLI for verify, gen_test and gen_mock. Call github_mac before the heavy lock. If GitHub's Mac queue is still waiting after 20 minutes, the command cancels that run and exits 75. It does not start the Mini. Exit 75 means the Mini job may start. An app that is not proven yet may still use the Mini queue. A green run does not replace the Mini until three matching test counts are accepted. Release is never refused. The Mini still does signing, notarizing, uploads, Mac screen checks, update checks, and tests that need a real screen, camera or Touch ID. Do not build on the Air. Use the wrapper instead of raw `xcodebuild`.
- Release: `bash ~/SaneApps/infra/SaneProcess/scripts/release.sh --project <path> --full` (ships ZIPs).
- Hooks are managed globally at `~/SaneApps/infra/SaneProcess/`; MCP health checks go through the shared `check-mcps` / `mcp_watchdog` tooling there.

## UI Readability Guardrail

- Do not ship gray-on-gray text.
- Do not use `.caption` or `.caption2` for normal body/supporting copy.
- Do not use hard-coded `.gray` or `Color.stone` for primary information.
- Prefer `Theme.Typography` and the `saneReadable*` modifiers for titles, labels, support text, and metadata.
- If a screen looks "subtle" at the cost of readability, it is wrong. Raise contrast and size first.

## Project Skills (`.claude/skills/`)

| Skill | Use for |
|-------|---------|
| `audio-timeline-sync` | Audio/video sync questions |
| `crash-analysis` | Crash log triage |
| `metal-performance` | GPU/Metal optimization |
| `swift-concurrency` | Async/await patterns |
| `swiftui-performance` | SwiftUI rendering performance |

## Research & Memory

- Past bugs/learnings: agentmemory `memory_recall` / `memory_smart_search` + Claude file memory. Serena is code-navigation only; its old memories are absorbed into agentmemory.
- Apple frameworks: `apple-docs` MCP. Library docs: `plugin:context7:context7` (resolve-library-id → query-docs). GitHub search: `gh` CLI.
- Verify APIs exist (`.swiftinterface`, apple-docs, type definitions) before coding against them; after 2 failures stop and research (see `~/AGENTS.md`).
