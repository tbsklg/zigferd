# Library

The library does no I/O and builds for any target, including
`wasm32-freestanding`.

## From Zig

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

Other functions:

- `generate(gpa, json, &diag)`: JSON to PDF in one call.
- `decodeJson` / `encodeJson`: convert between a `Draft` and the
  [input format](#input-format).
- `check(a, draft)`: every problem (`Problem`: error and item index), for
  forms that mark all bad fields at once. `parse` stops at the first error.
- `parseItem`: parses a single line item.
- `itemNet` / `itemTotals`: a line's net, and the totals of the lines entered
  so far, for showing amounts while a form is incomplete.

## From C and other languages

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

- `zigferd_totals`: the VAT groups and totals as JSON.
- `zigferd_check`: all problems of a draft as JSON.
- `zigferd_error_name`: the error name for a status (e.g. `InvalidUnitPrice`).
  Status codes are stable.

`web/zigferd.wasm` exports the same functions; see `callZigferd` in
`web/index.html` for how to call them from JavaScript.

## Input format

```json
{
  "invoiceNumber": "RE-2024-001",
  "issueDate": "2024-06-01",
  "dueDate": "2024-06-30",
  "currency": "EUR",
  "buyerReference": "PO-42",
  "orderReference": "PO-4711",
  "contractReference": "V-2025-12",
  "billingPeriodStart": "2024-05-01",
  "billingPeriodEnd": "2024-05-31",
  "note": "Zahlbar innerhalb von 30 Tagen.",
  "seller": { "name": "Muster GmbH", "street": "Musterstraße 1", "zip": "12345", "city": "Berlin", "country": "DE", "vatId": "DE123456789", "email": "rechnung@muster.de" },
  "buyer":  { "name": "Kunde AG", "street": "Kundenweg 2", "zip": "54321", "city": "Köln", "country": "DE" },
  "items": [
    { "description": "Beratung", "quantity": 10, "unit": "HUR", "unitPrice": 100.0, "taxRate": 19.0,
      "periodStart": "2024-05-06", "periodEnd": "2024-05-17" },
    { "description": "Versand",  "quantity": 1,  "unit": "C62", "unitPrice": 15.5,  "taxRate": 7.0 }
  ]
}
```

This is also the shape of `zigferd.Draft`. `invoiceNumber`, `issueDate`,
`seller.name`, `buyer.name` and at least one line item are required; every
item needs `description`, `quantity`, `unitPrice` and `taxRate` (there is no
default rate). Empty strings count as absent.

- Dates are `YYYY-MM-DD`, `DD.MM.YYYY` or `D.M.YY` and must exist. `dueDate`
  may also be `+N`: N days after `issueDate` (payment terms).
- `billingPeriodStart` / `billingPeriodEnd` give the service period of the
  whole invoice (§14 Abs. 4 Nr. 6 UStG), `periodStart` / `periodEnd` that of
  one item. Either end may be left out; the end must not be before the start.
- `orderReference` and `contractReference` are the buyer's order and contract
  numbers.
- `currency` is a 3-letter ISO 4217 code (default `EUR`), `country` a 2-letter
  ISO 3166 code.
- `unit` is a UN/ECE Rec 20 code (default `C62` = piece; `HUR` = hour,
  `DAY` = day, `KGM` = kg, `MTR` = metre).
- `unitPrice` is 0..1e9, `taxRate` 0..100, `|quantity|` ≤ 1e9; amounts and
  quantities are rounded to two decimals.

Invalid input is rejected with a specific error such as `InvalidIssueDate` or
`InvalidUnitPrice`, a user-facing message for it (`zigferd.message`), and for
line item errors the index of the item (`Diagnostic.item`).
