# CLAUDE.md

Instructions for Claude Code. The full guide for all agents is AGENTS.md:

@AGENTS.md

## Claude Code specifics

- All code, identifiers, comments, docs and commit messages are English. Run `python3 scripts/language-check.py`
  before committing.

- Do not start simulators or UI tests unless the user asks; the package tests and `xcodebuild build`
  with `CODE_SIGNING_ALLOWED=NO` are enough for most changes.
- Connecting the app as an MCP server: `docs/mcp-app.md`; tools then appear as `mcp__cinevia-app__*`.
