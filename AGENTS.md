# zigferd

ZUGFeRD / Factur-X (BASIC) e-invoice library in Zig with a CLI, a TUI and a
website (WebAssembly). See HACKING.md.

## Commands

Run inside `devenv shell` (Zig 0.17.1).

```sh
zig build test --summary all
zig build
zig fmt src apps build.zig build.zig.zon
```

## Issues

Track all work with `git issue` (MCP tools, or the CLI if they're missing),
not in files.

- Search before creating. Label new issues `ai`; only actionable ones.
  Title `<area>: <what changes>`, body `### What` (done criteria as a list)
  and `### Why`; bugs add expected vs. actual and reproduction steps.
- One issue is one usable change with its tests and docs. Relate issues
  with a label, not parents or `blocked_by`.
- Move `workflow` along and comment decisions. Commit as
  `<area>: <what changed> (<short ID>)`, no `Co-Authored-By`. Close with
  `completed` and `fixed_by`.
- Pass `expect_version` on edits. Never run `git issue sync` unless asked.
