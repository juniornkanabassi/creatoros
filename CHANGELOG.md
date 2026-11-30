# Changelog

Interface entries start with CLI: or MCP:. Earlier releases are described in docs/DEVELOPMENT.md.

## [Unreleased]

## [1.10.2] - 2026-11-30

Maturity: α. Agent opens of a closed app start it hidden.

### Changed

- CLI and MCP: `project open-premiere` and `project open-file` without `--show` now start a closed app hidden as well as in the background, so Premiere or After Effects no longer puts a window on Junior's displays when an agent opens a project. An app that is already running is left as it is. No commands, flags or JSON fields change. Premiere may still unhide itself while starting; agents that launch it directly use `~/JuniorOS/.agents/skills/agent-screen/scripts/agent-launch.swift`, which keeps re-hiding it.

## [1.10.1] - 2026-11-27

Maturity: α. Final-review fixes. No tool names, commands, flags, JSON fields or exit codes change.

### Fixed

- CLI and MCP: the `socials clear-local` description now says it first tries to revoke this Mac on the Socials server, which it always did. Legacy-visible: this one description changes in `--help`, `socials clear-local --help`, `mcp-manifest` and legacy `tools/list`, and the `--confirm` refusal message says the same. Both conformance baselines (`baseline.json`, `harness-baseline.json`) were updated for this one string only.
- MCP: modern `socials_clear_local` is `openWorldHint: true` (it calls the Socials server), modern `template_import` is `destructiveHint: true` (with `--set` and `--format` it replaces that format's template in the set), and so is modern `project_create` (with `--from-idea` it removes the idea record it starts from). Legacy replies are unchanged.
- MCP: an argument named after an `Object.prototype` property, such as `toString`, is reported as an unknown argument instead of a garbled type error. The legacy reply is the same -32602 as before.
- MCP: the modern server instructions list `idea_create_workspace` among the long jobs `app_cancel` can stop.
- Conformance: the harness app suite (`harness-fixture.json`) builds in `CREATOROS_BUILD`, like `Scripts/agent-conformance.sh`, instead of always `/private/tmp/aistd-build/creatoros`; the wrapper exports it.

## [1.10.0] - 2026-11-27

Maturity: α.

### Added

- MCP: the shim serves MCP 2026-07-28 per request (`server/discover`, `tools/list`, `tools/call`), with no handshake, alongside the unchanged 2025-06-18 session. Callers that send `io.modelcontextprotocol/protocolVersion` in `_meta` get the modern path; everyone else is unaffected.
- MCP: modern tools have a title and `readOnlyHint`, `destructiveHint`, `idempotentHint` and `openWorldHint`. Every tool that overwrites or discards existing state is destructive; only reads, creating something new, opening something, refreshing the Socials cache and getting a consent link are not. Socials tools and the hand-offs to Finder, a default app or Premiere (`project_reveal`, `project_open_file`, `project_open_premiere`) are marked open-world, since an opened document can load remote content.
- MCP: modern object results include `structuredContent` equal to the JSON text, which stays as before.
- MCP: on the modern path a wrong argument of a known tool returns `isError` naming the field and how to recover, and nothing runs. An unknown tool, `arguments` that are null, an array or a scalar, and a request carrying only one of the two 2026-07-28 `_meta` keys are JSON-RPC -32602 and never reach the app; an absent `arguments` key means none. An unsupported version is -32022 with the supported list.
- CLI: `mcp-manifest annotations` prints the manifest plus an `annotations` map by tool name, for the MCP shim. Plain `mcp-manifest` is byte-for-byte as in 1.9.1.

### Changed

- MCP: a 2025-06-18-era `initialize` that offers 2025-11-25 is now answered with 2025-11-25; every other offer still gets 2025-06-18. All other legacy replies are byte-for-byte as in 1.9.1.
- MCP: the CLI child's stdin is closed at start, so a call can never wait on input.
