# Changelog

Interface entries start with CLI: or MCP:. Earlier releases are described in docs/DEVELOPMENT.md.

## [Unreleased]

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
