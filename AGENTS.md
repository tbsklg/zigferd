# zigferd

ZUGFeRD / Factur-X (BASIC) e-invoice library in Zig with a CLI, a TUI and a
website (WebAssembly) as front ends. See README.md for architecture, input
format and the public API.

## Commands

Run inside `devenv shell` (provides Zig 0.17.1 and python3).

```sh
zig build test --summary all   # unit tests
zig build                      # CLI, TUI, C library, web/zigferd.wasm
zig build tui                  # run the TUI
python3 -m http.server 8000 --directory web
devenv up                      # both: rebuild wasm on change + serve web/
```

## Rules

### One library, thin front ends

- All invoice logic lives in the library (`src/`). `apps/cli`, `apps/tui`,
  `web/index.html` and third-party programs only collect input into a
  `Draft` (or JSON), call the library and show its results. They do not
  re-implement checks, defaults, rounding or totals; if a front end needs
  something, add it to the library (and to the C ABI if the web needs it).
- `src/root.zig` is the public Zig API; keep internals out of it. The C ABI
  (`src/c_api.zig`, `include/zigferd.h`) is the only export layer, shared by
  native C users and `zigferd.wasm`. Keep the header in sync, and append new
  status codes: never renumber them.

### Parse, don't validate

Untrusted input is converted exactly once, at the boundary, into types that
cannot represent invalid data. Code past the boundary never re-checks or
re-converts.

- `model.parse` is the only path from untrusted input (`Draft`, or JSON via
  `parseJson`) to `model.Invoice`. `Draft` is plain text and numbers, exactly
  as the user entered them; it carries no checked data.
- A check must produce a more precise type, not just a `bool` or `error`:
  dates are `Date`, money is integer `Cents`, codes are `CurrencyCode` /
  `CountryCode` / `UnitCode`, optional fields are `?T` (never `""` as "absent").
- Derived values (line nets, VAT groups, totals) are computed in `parse` and
  stored on the parsed type, not recomputed or kept in parallel arrays.
- Range-check numbers before converting them (`@intFromFloat` on an
  out-of-range float is undefined behaviour in ReleaseSmall).
- `xml.zig` and `pdf.zig` only format. If they need an `if` to guard against
  bad data, move that check into `parse` and change the type instead.
- Every new parse rule gets a test that feeds the bad input and expects the
  specific `ParseError`.

### Style

- Keep comments sparse: only explain *why* or reference a spec rule (e.g.
  `BR-27`). Do not restate what the code does.

## Issues

All work (tasks, bugs, plans) is tracked with git-native-issuez
(`git issue`) in the repository's `refs/issues/*`. Not in TODO files, plan
files, a `tasks/` folder, or a forge's issue tracker.

### Tools

- Use the `git-issue` MCP tools.
- If they are missing, fall back to the `git issue` CLI
  (`git issue <command> --help`) and tell the user the server is missing.
- Setup, with `git-issue` on the PATH: `git issue mcp install`, or
  `git issue mcp install --scope project` for a `.mcp.json` to commit.

### Lifecycle

1. **Find:** before creating an issue, check for an existing one with
   `list_issues`, `search_issues` and `show_issue`.
2. **Create:** label every issue you create `ai`. Write it as a user story
   that delivers something usable through every layer it needs, with its
   tests and docs. Group related stories with a label, not a parent issue,
   and avoid `blocked_by`.
3. **Work:** move `workflow` along (backlog → ready → in-progress →
   review) and record decisions and progress with `comment_issue`.
4. **Commit:** subject `<area>: <what changed> (<issue short ID>)`, e.g.
   `TUI: pasting into the file name prompt (6db002b)`; the body says why. No `Co-Authored-By` trailer.
5. **Close:** once the work is committed and verified, `set_issue_state`
   with reason `completed` and `fixed_by` set to the commit.

### Constraints

- Pass `expect_version` when editing an issue you read earlier, so a change
  made in the meantime isn't overwritten.
- Never sync on your own. `git issue sync origin` shares the issues like a
  push, so run it only when asked.
