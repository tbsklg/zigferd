# Hacking on zigferd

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

## Source layout

- `src/root.zig`: the public Zig API (`Draft`, `parse`, `Invoice`,
  `renderPdf`, `renderXml`, `generate`, `message`, …).
- `src/model.zig`: invoice data model, `Draft` → `Invoice` parsing, VAT
  grouping and totals (all amounts in integer cents to avoid float rounding
  surprises).
- `src/catalog.zig`: what front ends show around the fields, in English and
  German: labels, EN 16931 terms, help texts, which fields §14 UStG expects,
  common units and VAT rates, error messages, number formatting.
- `src/profile.zig`: master data a front end keeps between invoices (seller,
  customers, last invoice number) as [ziggy](https://ziggy-lang.io), and the
  next consecutive invoice number. Storing it is up to the front end.
- `src/xml.zig`: Cross Industry Invoice (CII) XML at the Factur-X BASIC
  profile, built with the `zig-xml` streaming writer.
- `src/pdf_builder.zig`: a small PDF object model with automatic object
  numbering, stream `/Length`, xref table and trailer.
- `src/pdf.zig`: assembles the ZUGFeRD PDF via the builder: renders the
  invoice page and embeds the XML (`/AFRelationship /Alternative`) plus XMP
  metadata with the Factur-X extension schema and a PDF/A-3 identifier.
- `src/c_api.zig` + `include/zigferd.h`: the C ABI, built as a native
  static/shared library and as the WebAssembly module for the website.
- `apps/cli/`: batch CLI, JSON in, PDF out.
- `apps/tui/`: full-screen terminal form, built on libvaxis (`vxfw` widgets).
- `web/index.html`: the website (form, live totals, in-browser preview,
  download).
- `examples/c/`: a C program using the library, built and run by
  `zig build test`.

## Dependencies

- [`zig-xml`](https://github.com/ianprime0509/zig-xml) (0BSD): pure-Zig XML
  reader/writer, pinned in `build.zig.zon`.
- [`ziggy`](https://github.com/kristoff-it/ziggy) (MIT): data serialization
  format for the profile, pinned in `build.zig.zon`.
- [`libvaxis`](https://github.com/rockorager/libvaxis) (MIT): terminal UI
  library, used only by the TUI, not by the library.

`zig build` fetches them. The PDF side has no external dependency: no mature
Zig PDF library supports PDF/A-3 embedded files for `wasm32-freestanding`.

## Build and test

Run inside `devenv shell` (provides Zig 0.17.1 and python3).

```sh
zig build                         # CLI, TUI, C library + header, web/zigferd.wasm
zig build wasm                    # only web/zigferd.wasm
zig build lib                     # only zig-out/lib/libzigferd.a + zig-out/include/zigferd.h
zig build lib -Dlinkage=dynamic   # shared library instead
zig build test --summary all      # unit tests, plus the C example against the library
zig fmt .
```

## Website

`zig build` places `zigferd.wasm` next to `web/index.html`. Serve the folder
over HTTP; the browser will not load the module from a `file://` URL:

```sh
python3 -m http.server 8000 --directory web
```

`devenv up` does both: it rebuilds `web/zigferd.wasm` on every change and
serves `web/` on http://localhost:8000.

## Issues

Work is tracked with git-native-issuez (`git issue`) in `refs/issues/*`. For agents, install its MCP server with
`git issue mcp install` (or `--scope project` for a `.mcp.json` to commit).
