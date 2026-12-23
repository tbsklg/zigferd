# zigferd

[![test](https://github.com/tbsklg/zigferd/actions/workflows/test.yml/badge.svg)](https://github.com/tbsklg/zigferd/actions/workflows/test.yml)

In Germany, invoices between businesses have to be e-invoices: a PDF from a
word processor no longer counts, the data must be machine-readable. For a
few invoices a month, accounting software or an online service is overkill.

zigferd creates them in the **ZUGFeRD / Factur-X** format (BASIC profile).
You enter the invoice in a web form, a terminal UI or as JSON, and get one
PDF that is both human-readable and machine-readable, with `factur-x.xml`
embedded. The website runs entirely in the browser via WebAssembly, so your
invoice data never leaves your machine. Try it at
**https://tbsklg.github.io/zigferd/** (the current `main`).

## Quick start

```sh
zig build                                       # everything, into zig-out/ and web/
python3 -m http.server 8000 --directory web     # website on http://localhost:8000
zig build tui                                   # terminal form
./zig-out/bin/zigferd invoice.json invoice.pdf  # CLI: JSON in, PDF out
```

With devenv, `devenv up` rebuilds the WebAssembly module on every change and
serves the website.

## Documentation

- [Terminal UI](docs/tui.md): keys, suggestions, drafts and master data
- [Library](docs/library.md): using zigferd from Zig, C or JavaScript, and
  the JSON input format
- [Hacking](HACKING.md): how it works, source layout, building and testing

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
