# zigferd

ZUGFeRD / Factur-X (BASIC) e-invoice generator in Zig, compiled to WebAssembly
for the browser. See README.md for architecture and input format.

## Commands

Run inside `devenv shell` (provides Zig 0.17.1 and python3).

```sh
zig build test --summary all   # unit tests
zig build                      # native CLI + web/zigferd.wasm
python3 -m http.server 8000 --directory web
```

## Rules

### Parse, don't validate

Untrusted input is converted exactly once, at the boundary, into types that
cannot represent invalid data. Code past the boundary never re-checks or
re-converts.

- `model.parse` is the only path from JSON to `model.Invoice`. The raw JSON
  structs (`Input*`) stay private to `model.zig`.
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
