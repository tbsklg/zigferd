# Terminal UI

```sh
zig build tui                    # new invoice
zig build tui -- draft.json      # edit a draft (a new file starts a new invoice)
./zig-out/bin/zigferd-tui draft.json
ZIGFERD_LANG=de zigferd-tui      # German; also picked from LANG / LC_ALL
```

## Keys

F1 shows all keys. The essentials:

- **Moving:** Tab / Enter / ↑ ↓ move between fields, Alt-1 … Alt-4 jump to
  the sections, a mouse click edits a field.
- **Item period:** the row under an item holds its service period. It shows
  while the item is focused or has a period; Tab after the VAT rate leads
  into it.
- **Suggestions:** Ctrl-Space suggests a value for the focused field: today's
  date, `+14` days, the next invoice number, a unit or VAT rate, a saved
  customer, payment terms for the note.
- **Dates:** type `31.12.2026`, `2026-12-31` or `31.12.26`; the due date also
  as `+30` (days after the issue date). `+` / `-` move a date by a day.
- **Line items:** Ctrl-N / Ctrl-D add / delete, Ctrl-Z restores the deleted
  one, Alt-↑ / Alt-↓ move it, Alt-C duplicates it.
- **Files:**
  - Ctrl-S saves the draft (JSON, usable with the CLI too).
  - Ctrl-P writes the PDF together with the draft next to it.
  - Ctrl-O opens a draft: it lists the `.json` files of the current folder,
    newest first; ↑ ↓ / Tab pick, typing filters, Enter or a click opens.
  - Alt-N starts a new invoice.
  - Existing files are only overwritten after asking.
- **Quitting:** Ctrl-C (or Ctrl-Q). With unsaved changes it asks first, and a
  second Ctrl-C quits anyway.

## Problems and totals

Problems are shown for the fields you have left and, after Ctrl-P or F8,
for all of them; F8 jumps to the next one. The status line explains the
focused field (with its EN 16931 term). A line's net appears as soon as
quantity and unit price are entered; net, VAT and gross totals are always
shown, dimmed while the invoice is incomplete.

## Master data and recovery

- Master data lives in `$XDG_CONFIG_HOME/zigferd/profile.ziggy` (default
  `~/.config/…`). Writing a PDF records its invoice number and buyer (and the
  seller, the first time); Alt-P saves the current seller. A new invoice
  starts with that seller, today's date and the next invoice number.
- Unsaved changes are autosaved every few seconds to
  `$XDG_STATE_HOME/zigferd/recovery.json` (default `~/.local/state/…`). The
  next start without a file offers to restore them.
