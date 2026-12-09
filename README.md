# zigferd

Create German e-invoices (E-Rechnung) in the **ZUGFeRD / Factur-X** format,
written in Zig. The core compiles to **WebAssembly** and runs entirely in the
browser: you fill in a form, and it produces a single PDF with the
`factur-x.xml` metadata embedded (BASIC profile).

The input is JSON with the minimum information needed for an invoice; the
output is one PDF that is both human-readable and machine-readable.

## How it works

```
             ┌──────────────── zigferd library (src/) ────────────────┐
JSON / form  │ Draft ──parse──► Invoice ──► factur-x.xml (CII, BASIC)  │
 ──────────► │ (untrusted)      (checked,    └─► PDF page + embedded   │
             │                   totals)          XML and XMP          │
             └────────┬─────────────────────┬─────────────────────────┘
                      │ Zig module          │ C ABI (src/c_api.zig)
              apps/cli, apps/tui     libzigferd.a/.so, zigferd.wasm → web/
```

All invoice logic (checks, VAT grouping, totals, XML, PDF) lives in the
library. The CLI, the TUI, the website and any third-party program are thin
front ends over it.

- `src/root.zig`: the public Zig API (`Draft`, `parse`, `Invoice`,
  `renderPdf`, `renderXml`, `generate`, `message`, …).
- `src/catalog.zig`: what front ends show around the fields, in English
  and German: labels, EN 16931 terms, help texts, which fields §14 UStG
  expects, common units and VAT rates, error messages, number formatting.
- `src/profile.zig`: master data a front end keeps between invoices (seller,
  customers, last invoice number) as [ziggy](https://ziggy-lang.io), and
  the next consecutive invoice number. Storing it is up to the front end.
- `src/model.zig`: invoice data model, `Draft` → `Invoice` parsing, VAT
  grouping and totals (all amounts in integer cents to avoid float rounding
  surprises).
- `src/xml.zig`: Cross Industry Invoice (CII) XML at the Factur-X BASIC
  profile, built with the [`zig-xml`](https://github.com/ianprime0509/zig-xml)
  streaming writer (auto-escaping, open-element tracking).
- `src/pdf_builder.zig`: a small PDF object model (typed dict/array/name/
  stream/ref values) with automatic object numbering, stream `/Length`, xref
  table and trailer. No hand-tracked byte offsets.
- `src/pdf.zig`: assembles the ZUGFeRD PDF via the builder: renders the
  invoice page and embeds the XML (`/AFRelationship /Alternative`) plus XMP
  metadata with the Factur-X extension schema and a PDF/A-3 identifier.
- `src/c_api.zig` + `include/zigferd.h`: the C ABI. Built as a native
  static/shared library and as the WebAssembly module for the website.
- `apps/cli/`: batch CLI, JSON in, PDF out.
- `apps/tui/`: full-screen terminal form for entering an invoice, built on
  [libvaxis](https://github.com/rockorager/libvaxis) (`vxfw` widgets).
- `web/index.html`: the website (form, live totals, in-browser preview,
  download).
- `examples/c/`: a C program using the library; built and run by
  `zig build test`.

## Dependencies

- [`zig-xml`](https://github.com/ianprime0509/zig-xml) (0BSD) — pure-Zig XML
  reader/writer, pinned in `build.zig.zon`.
- [`ziggy`](https://github.com/kristoff-it/ziggy) (MIT) — data
  serialization format for the profile, pinned in `build.zig.zon`.
- [`libvaxis`](https://github.com/rockorager/libvaxis) (MIT) — terminal UI
  library, used only by the TUI (`apps/tui`), not by the library. `zig build` fetches it
  automatically. The PDF side has no external dependency (no mature Zig PDF
  library supports PDF/A-3 embedded files for `wasm32-freestanding`), so the
  object-model builder in `src/pdf_builder.zig` is used instead.

## Build

```sh
zig build            # CLI, TUI, C library + header, web/zigferd.wasm
zig build wasm       # only web/zigferd.wasm
zig build lib        # only zig-out/lib/libzigferd.a + zig-out/include/zigferd.h
zig build lib -Dlinkage=dynamic   # shared library instead
zig build test       # unit tests, plus the C example against the library
```

## Run in the browser

`zig build` places `zigferd.wasm` next to `web/index.html`. Serve the folder
over HTTP (the browser will not load the module from a `file://` URL):

```sh
cd web
python3 -m http.server 8000
# open http://localhost:8000
```

With devenv, `devenv up` does both: it rebuilds `web/zigferd.wasm` on every
change and serves `web/` on http://localhost:8000.

## Run the TUI

```sh
zig build tui                    # new invoice
zig build tui -- draft.json      # edit a draft (a new file starts a new invoice)
./zig-out/bin/zigferd-tui draft.json
ZIGFERD_LANG=de zigferd-tui      # German; also picked from LANG / LC_ALL
```

F1 shows all keys. The essentials:

- Tab / Enter / ↑ ↓ move between fields, Alt-1 … Alt-4 jump to the
  sections, a mouse click edits a field.
- Ctrl-Space suggests a value for the focused field: today's date, `+14`
  days, the next invoice number, a unit or VAT rate, a saved customer,
  payment terms for the note.
- Dates can be typed as `31.12.2026`, `2026-12-31` or `31.12.26`; the due
  date also as `+30` (days after the issue date). `+` / `-` move a date by
  a day.
- Ctrl-N / Ctrl-D add / delete a line item, Ctrl-Z restores the deleted
  one, Alt-↑ / Alt-↓ move it, Alt-C duplicates it.
- Ctrl-S saves the draft (JSON, usable with the CLI too), Ctrl-P writes the
  PDF together with the draft next to it, Ctrl-O opens a draft (it lists
  the `.json` files of the current folder, newest first: ↑ ↓ / Tab pick,
  typing filters, Enter or a click opens), Alt-N
  starts a new invoice, Ctrl-C (or Ctrl-Q) quits; with unsaved changes it
  asks first, and a second Ctrl-C quits anyway. Existing files are only overwritten
  after asking.

Problems are shown for the fields you have left and, after Ctrl-P or F8,
for all of them; F8 jumps to the next one. The status line explains the
focused field (with its EN 16931 term). A line's net appears as soon as
quantity and unit price are entered; net, VAT and gross totals are always
shown, dimmed while the invoice is incomplete.

Master data lives in `$XDG_CONFIG_HOME/zigferd/profile.ziggy` (default
`~/.config/…`): writing a PDF records its invoice number and buyer (and the
seller, the first time); Alt-P saves the current seller. A new invoice
starts with that seller, today's date and the next invoice number.
Unsaved changes are autosaved every few seconds to
`$XDG_STATE_HOME/zigferd/recovery.json` (default `~/.local/state/…`); the
next start without a file offers to restore them.

## Run the CLI

```sh
zig build
./zig-out/bin/zigferd invoice.json invoice.pdf
```

## Use the library

### From Zig

```sh
zig fetch --save git+https://github.com/<owner>/zigferd
```

```zig
// build.zig
const zigferd = b.dependency("zigferd", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("zigferd", zigferd.module("zigferd"));
```

```zig
const zigferd = @import("zigferd");

var arena = std.heap.ArenaAllocator.init(gpa);
defer arena.deinit();
const draft: zigferd.Draft = .{
    .invoiceNumber = "RE-1",
    .issueDate = "2024-06-01",
    .seller = .{ .name = "Muster GmbH" },
    .buyer = .{ .name = "Kunde AG" },
    .items = &.{.{ .description = "Beratung", .quantity = 10, .unit = "HUR", .unitPrice = 100, .taxRate = 19 }},
};
var diag: zigferd.Diagnostic = .{};
const invoice = zigferd.parse(arena.allocator(), draft, &diag) catch |e| {
    // zigferd.message(e) is a sentence for the user; diag.item names the line item.
    return e;
};
const pdf = try zigferd.renderPdf(gpa, invoice); // or renderXml
defer gpa.free(pdf);
```

`zigferd.decodeJson` / `encodeJson` convert between a `Draft` and the JSON
format below; `zigferd.generate(gpa, json, &diag)` goes from JSON to PDF in
one call. `parse` stops at the first error; `zigferd.check(a, draft)` lists
every problem (`Problem`: error and item index) for forms that mark all bad
fields at once, and `zigferd.parseItem` parses a single line item. For showing amounts
while a form is incomplete, `itemNet` gives a line's net from quantity and
unit price, and `itemTotals` the totals of the lines entered so far. The library does no I/O and builds for any target, including
`wasm32-freestanding`.

### From C and other languages

Link `libzigferd` and include `zigferd.h`:

```c
zigferd_result out;
int status = zigferd_generate((const uint8_t *)json, strlen(json), &out);
if (status != 0) {
    fprintf(stderr, "%s\n", zigferd_error_message(status)); /* out.error_item: failing item or -1 */
} else {
    fwrite(out.data, 1, out.len, file);
    zigferd_free(out.data, out.len);
}
```

`zigferd_totals` returns the VAT groups and totals as JSON, `zigferd_check`
all problems of a draft as JSON. Status codes are
stable; `zigferd_error_name` gives the error name (e.g. `InvalidUnitPrice`).
The same functions are exported by `web/zigferd.wasm`; see `callZigferd` in
`web/index.html` for how to call them from JavaScript.

## Input format

```json
{
  "invoiceNumber": "RE-2024-001",
  "issueDate": "2024-06-01",
  "dueDate": "2024-06-30",
  "currency": "EUR",
  "buyerReference": "PO-42",
  "note": "Zahlbar innerhalb von 30 Tagen.",
  "seller": { "name": "Muster GmbH", "street": "Musterstraße 1", "zip": "12345", "city": "Berlin", "country": "DE", "vatId": "DE123456789", "email": "rechnung@muster.de" },
  "buyer":  { "name": "Kunde AG", "street": "Kundenweg 2", "zip": "54321", "city": "Köln", "country": "DE" },
  "items": [
    { "description": "Beratung", "quantity": 10, "unit": "HUR", "unitPrice": 100.0, "taxRate": 19.0 },
    { "description": "Versand",  "quantity": 1,  "unit": "C62", "unitPrice": 15.5,  "taxRate": 7.0 }
  ]
}
```

`invoiceNumber`, `issueDate`, `seller.name`, `buyer.name` and at least one line
item are required; every item needs `description`, `quantity`, `unitPrice` and
`taxRate` (there is no default rate). Empty strings count as absent. This is
also the shape of `zigferd.Draft`.

- Dates are `YYYY-MM-DD`, `DD.MM.YYYY` or `D.M.YY` and must exist. `dueDate`
  may also be `+N`: N days after `issueDate` (payment terms).
- `currency` is a 3-letter ISO 4217 code (default `EUR`), `country` a 2-letter
  ISO 3166 code.
- `unit` is a UN/ECE Rec 20 code (default `C62` = piece; `HUR` = hour,
  `DAY` = day, `KGM` = kg, `MTR` = metre).
- `unitPrice` is 0..1e9, `taxRate` 0..100, `|quantity|` ≤ 1e9; amounts and
  quantities are rounded to two decimals.

Invalid input is rejected with a specific error such as `InvalidIssueDate` or
`InvalidUnitPrice`, a user-facing message for it (`zigferd.message`), and for
line item errors the index of the item (`Diagnostic.item`).

## Scope / limitations

- Targets the **BASIC** Factur-X profile (header + line items + VAT breakdown).
- The PDF follows PDF/A-3 conventions (embedded file via the `/AF` array, XMP
  with the Factur-X extension schema) so invoice readers detect and extract the
  XML, but it is **not strictly PDF/A-3 conformant**: it uses the standard
  Helvetica font (not embedded) and no ICC output intent, which full PDF/A-3
  validation requires. This keeps the generator small and dependency-free.
- Validate generated files against a reference validator before production use.

## References

- [FeRD / ZUGFeRD specification](https://www.ferd-net.de/)
- [ZUGFeRD sample corpus](https://github.com/ZUGFeRD/corpus)
- [EN 16931 field to CII mapping](https://e-invoice.be/en16931-mapper)
- [Mustang validator](https://www.mustangproject.org/)
