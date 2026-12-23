//! Assembles the ZUGFeRD/Factur-X PDF for an invoice.
//!
//! This module owns only the invoice-specific *layout*; all PDF mechanics —
//! the object model, cross-reference table, content-stream operators, WinAnsi
//! text handling and the XMP metadata packet — live in `pdf_builder.zig`.
//!
//! Scope note: the structure follows PDF/A-3 conventions (AF array, embedded
//! file, XMP with the Factur-X extension schema) so invoice readers detect and
//! extract the XML. Strict PDF/A-3 conformance (embedded fonts, ICC output
//! intent) is intentionally out of scope to keep the output simple.
const std = @import("std");
const Allocator = std.mem.Allocator;
const model = @import("model.zig");
const B = @import("pdf_builder.zig");

const Obj = B.Obj;
const a4_width_pt = 595;
const a4_height_pt = 842;
const margin = 50;
const last_item_row_y = 120;

/// Build a complete ZUGFeRD/Factur-X PDF for `inv`. Bytes are allocated in `a`.
pub fn build(a: Allocator, inv: model.Invoice, invoice_xml: []const u8) Allocator.Error![]u8 {
    const content = try buildContent(a, inv);
    const xmp = try B.xmpFacturX(a, .{ .title = inv.number, .conformance_level = "BASIC" });

    var moddate_buf: [8]u8 = undefined;
    const moddate = inv.issue_date.yyyymmdd(&moddate_buf);

    var doc = B.Document.init(a);

    // --- Leaf objects (built before the parents that reference them) ---
    const content_ref = try doc.add(.{ .stream = .{ .dict = &.{}, .data = content } });
    // Standard Type1 fonts with WinAnsi encoding. Inlined (not a returning
    // helper) so the entry slices live in this function's frame until render.
    const font_regular = try doc.add(Obj.dictOf(&.{
        .{ .key = "Type", .value = Obj.nameOf("Font") },
        .{ .key = "Subtype", .value = Obj.nameOf("Type1") },
        .{ .key = "BaseFont", .value = Obj.nameOf("Helvetica") },
        .{ .key = "Encoding", .value = Obj.nameOf("WinAnsiEncoding") },
    }));
    const font_bold = try doc.add(Obj.dictOf(&.{
        .{ .key = "Type", .value = Obj.nameOf("Font") },
        .{ .key = "Subtype", .value = Obj.nameOf("Type1") },
        .{ .key = "BaseFont", .value = Obj.nameOf("Helvetica-Bold") },
        .{ .key = "Encoding", .value = Obj.nameOf("WinAnsiEncoding") },
    }));

    const embedded = try doc.add(.{ .stream = .{
        .dict = &.{
            .{ .key = "Type", .value = Obj.nameOf("EmbeddedFile") },
            .{ .key = "Subtype", .value = Obj.nameOf("text/xml") },
            .{ .key = "Params", .value = Obj.dictOf(&.{
                .{ .key = "ModDate", .value = Obj.str(try std.fmt.allocPrint(a, "D:{s}000000", .{moddate})) },
                .{ .key = "Size", .value = Obj.int(@intCast(invoice_xml.len)) },
            }) },
        },
        .data = invoice_xml,
    } });

    const filespec = try doc.add(Obj.dictOf(&.{
        .{ .key = "Type", .value = Obj.nameOf("Filespec") },
        .{ .key = "F", .value = Obj.str("factur-x.xml") },
        .{ .key = "UF", .value = Obj.str("factur-x.xml") },
        .{ .key = "AFRelationship", .value = Obj.nameOf("Alternative") },
        .{ .key = "Desc", .value = Obj.str("Factur-X/ZUGFeRD invoice metadata") },
        .{ .key = "EF", .value = Obj.dictOf(&.{
            .{ .key = "F", .value = Obj.refTo(embedded) },
            .{ .key = "UF", .value = Obj.refTo(embedded) },
        }) },
    }));

    const names = try doc.add(Obj.dictOf(&.{
        .{ .key = "Names", .value = Obj.arr(&.{ Obj.str("factur-x.xml"), Obj.refTo(filespec) }) },
    }));

    const metadata = try doc.add(.{ .stream = .{
        .dict = &.{
            .{ .key = "Type", .value = Obj.nameOf("Metadata") },
            .{ .key = "Subtype", .value = Obj.nameOf("XML") },
        },
        .data = xmp,
    } });

    // --- Page tree (Page <-> Pages is cyclic, so reserve Pages first) ---
    const pages_ref = try doc.reserve();
    const page = try doc.add(Obj.dictOf(&.{
        .{ .key = "Type", .value = Obj.nameOf("Page") },
        .{ .key = "Parent", .value = Obj.refTo(pages_ref) },
        .{ .key = "MediaBox", .value = Obj.arr(&.{ Obj.int(0), Obj.int(0), Obj.int(a4_width_pt), Obj.int(a4_height_pt) }) },
        .{ .key = "Resources", .value = Obj.dictOf(&.{
            .{ .key = "Font", .value = Obj.dictOf(&.{
                .{ .key = "F1", .value = Obj.refTo(font_regular) },
                .{ .key = "F2", .value = Obj.refTo(font_bold) },
            }) },
        }) },
        .{ .key = "Contents", .value = Obj.refTo(content_ref) },
    }));
    doc.set(pages_ref, Obj.dictOf(&.{
        .{ .key = "Type", .value = Obj.nameOf("Pages") },
        .{ .key = "Kids", .value = Obj.arr(&.{Obj.refTo(page)}) },
        .{ .key = "Count", .value = Obj.int(1) },
    }));

    // --- Catalog ---
    const catalog = try doc.add(Obj.dictOf(&.{
        .{ .key = "Type", .value = Obj.nameOf("Catalog") },
        .{ .key = "Pages", .value = Obj.refTo(pages_ref) },
        .{ .key = "Names", .value = Obj.dictOf(&.{
            .{ .key = "EmbeddedFiles", .value = Obj.refTo(names) },
        }) },
        .{ .key = "AF", .value = Obj.arr(&.{Obj.refTo(filespec)}) },
        .{ .key = "Metadata", .value = Obj.refTo(metadata) },
        .{ .key = "MarkInfo", .value = Obj.dictOf(&.{
            .{ .key = "Marked", .value = .{ .boolean = true } },
        }) },
    }));

    return doc.render(catalog, inv.number);
}

// ------------------------------------------------------------------
// Invoice page layout
// ------------------------------------------------------------------

const col_left = margin;
const col_right = 320;
const col_desc = margin;
const col_qty = 280;
const col_unit = 320;
const col_price = 370;
const col_vat = 450;
const col_net = 500;

fn buildContent(a: Allocator, inv: model.Invoice) Allocator.Error![]const u8 {
    var c = B.Content.init(a);
    layout(a, &c, inv) catch return error.OutOfMemory;
    return c.bytes();
}

fn layout(a: Allocator, c: *B.Content, inv: model.Invoice) !void {
    var y: i32 = a4_height_pt - margin;
    var date_buf: [10]u8 = undefined;

    try line(c, .bold, 20, margin, y, "RECHNUNG / INVOICE");
    y -= 28;

    try lineFmt(a, c, .regular, 10, margin, y, "Invoice no:  {s}", .{inv.number});
    y -= 14;
    try lineFmt(a, c, .regular, 10, margin, y, "Issue date:  {s}", .{inv.issue_date.iso8601(&date_buf)});
    y -= 14;
    if (inv.due_date) |due_date| {
        try lineFmt(a, c, .regular, 10, margin, y, "Due date:    {s}", .{due_date.iso8601(&date_buf)});
        y -= 14;
    }
    if (inv.buyer_reference) |ref| {
        try lineFmt(a, c, .regular, 10, margin, y, "Buyer ref:   {s}", .{ref});
        y -= 14;
    }
    if (inv.order_reference) |ref| {
        try lineFmt(a, c, .regular, 10, margin, y, "Order no:    {s}", .{ref});
        y -= 14;
    }
    if (inv.contract_reference) |ref| {
        try lineFmt(a, c, .regular, 10, margin, y, "Contract no: {s}", .{ref});
        y -= 14;
    }
    if (inv.period) |p| {
        try lineFmt(a, c, .regular, 10, margin, y, "Period:      {s}", .{try periodText(a, p)});
        y -= 14;
    }

    y -= 14;
    const block_top = y;
    try partyBlock(a, c, col_left, block_top, "Seller / Verkaeufer", inv.seller);
    try partyBlock(a, c, col_right, block_top, "Buyer / Kaeufer", inv.buyer);
    y = block_top - partyHeight(inv) - 10;

    try c.rule(margin, y, a4_width_pt - margin);
    y -= 16;

    // Table header
    try line(c, .bold, 9, col_desc, y, "Description");
    try line(c, .bold, 9, col_qty, y, "Qty");
    try line(c, .bold, 9, col_unit, y, "Unit");
    try line(c, .bold, 9, col_price, y, "Unit price");
    try line(c, .bold, 9, col_vat, y, "VAT%");
    try line(c, .bold, 9, col_net, y, "Net");
    y -= 4;
    try c.rule(margin, y, a4_width_pt - margin);
    y -= 14;

    for (inv.lines) |ln| {
        try line(c, .regular, 9, col_desc, y, ln.description);
        try line(c, .regular, 9, col_qty, y, try model.fixed2(a, ln.quantity));
        try line(c, .regular, 9, col_unit, y, ln.unit.text);
        try line(c, .regular, 9, col_price, y, try model.fixed2(a, ln.unit_price));
        try line(c, .regular, 9, col_vat, y, try model.fixed2(a, ln.rate));
        try line(c, .regular, 9, col_net, y, try model.fixed2(a, ln.net));
        y -= 13;
        if (ln.period) |p| {
            try lineFmt(a, c, .regular, 8, col_desc + 10, y + 2, "Period: {s}", .{try periodText(a, p)});
            y -= 11;
        }
        if (y < last_item_row_y) break; // single-page guard
    }

    y -= 2;
    try c.rule(col_price - 10, y, a4_width_pt - margin);
    y -= 16;

    // Totals (right side)
    const cur = inv.currency.text;
    try totalLine(a, c, y, "Net total", inv.totals.line_total, cur, false);
    y -= 14;
    try totalLine(a, c, y, "VAT total", inv.totals.tax_total, cur, false);
    y -= 14;
    try totalLine(a, c, y, "Grand total", inv.totals.grand_total, cur, true);
    y -= 28;

    if (inv.note) |note| {
        try line(c, .bold, 9, margin, y, "Note:");
        y -= 13;
        try line(c, .regular, 9, margin, y, note);
        y -= 20;
    }

    // Footer
    try line(c, .regular, 8, margin, 60, "This PDF contains an embedded ZUGFeRD / Factur-X (BASIC profile) XML invoice: factur-x.xml");
    try line(c, .regular, 8, margin, 48, "Generated by zigferd.");
}

const Font = enum { regular, bold };

fn fontRes(f: Font) []const u8 {
    return switch (f) {
        .regular => "F1",
        .bold => "F2",
    };
}

/// Draw one line of text, mapping the font role to its page resource name.
fn line(c: *B.Content, f: Font, size: i32, x: i32, y: i32, text: []const u8) !void {
    try c.text(fontRes(f), size, x, y, text);
}

fn lineFmt(a: Allocator, c: *B.Content, f: Font, size: i32, x: i32, y: i32, comptime fmt: []const u8, args: anytype) !void {
    try line(c, f, size, x, y, try std.fmt.allocPrint(a, fmt, args));
}

/// A right-column label + amount line for the totals section.
fn totalLine(a: Allocator, c: *B.Content, y: i32, label: []const u8, cents: i64, cur: []const u8, bold: bool) !void {
    const f: Font = if (bold) .bold else .regular;
    try line(c, f, 10, col_price - 10, y, label);
    try line(c, f, 10, col_net - 30, y, try std.fmt.allocPrint(a, "{s} {s}", .{ try model.fixed2(a, cents), cur }));
}

fn periodText(a: Allocator, p: model.Period) Allocator.Error![]const u8 {
    var start_buf: [10]u8 = undefined;
    var end_buf: [10]u8 = undefined;
    return switch (p) {
        .from => |d| std.fmt.allocPrint(a, "from {s}", .{d.iso8601(&start_buf)}),
        .until => |d| std.fmt.allocPrint(a, "until {s}", .{d.iso8601(&end_buf)}),
        .between => |b| std.fmt.allocPrint(a, "{s} - {s}", .{ b.start.iso8601(&start_buf), b.end.iso8601(&end_buf) }),
    };
}

fn partyBlock(a: Allocator, c: *B.Content, x: i32, top: i32, title: []const u8, p: model.Party) !void {
    var y = top;
    try line(c, .bold, 10, x, y, title);
    y -= 14;
    try line(c, .regular, 9, x, y, p.name);
    y -= 12;
    if (p.street) |street| {
        try line(c, .regular, 9, x, y, street);
        y -= 12;
    }
    if (p.zip != null or p.city != null) {
        const s = try std.fmt.allocPrint(a, "{s} {s}", .{ p.zip orelse "", p.city orelse "" });
        try line(c, .regular, 9, x, y, std.mem.trim(u8, s, " "));
        y -= 12;
    }
    if (p.country) |country| {
        try line(c, .regular, 9, x, y, country.text);
        y -= 12;
    }
    if (p.vat_id) |vat_id| {
        try line(c, .regular, 9, x, y, try std.fmt.allocPrint(a, "VAT: {s}", .{vat_id}));
        y -= 12;
    }
    if (p.email) |email| {
        try line(c, .regular, 9, x, y, email);
        y -= 12;
    }
}

/// Worst-case height of a party block, used to place the next section.
fn partyHeight(inv: model.Invoice) i32 {
    return @max(blockLines(inv.seller), blockLines(inv.buyer)) * 12 + 14;
}

fn blockLines(p: model.Party) i32 {
    var n: i32 = 1; // name
    if (p.street != null) n += 1;
    if (p.zip != null or p.city != null) n += 1;
    if (p.country != null) n += 1;
    if (p.vat_id != null) n += 1;
    if (p.email != null) n += 1;
    return n;
}

test "pdf builds with header, xref and embedded file" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const inv = try model.parseJson(a, model.example_json, null);
    // The embedded XML payload is opaque to the PDF builder; a placeholder is
    // enough to exercise the file structure here.
    const pdf = try build(a, inv, "<test/>");
    try std.testing.expect(std.mem.startsWith(u8, pdf, "%PDF-1.7"));
    try std.testing.expect(std.mem.endsWith(u8, pdf, "%%EOF\n"));
    try std.testing.expect(std.mem.indexOf(u8, pdf, "factur-x.xml") != null);
    try std.testing.expect(std.mem.indexOf(u8, pdf, "/EmbeddedFile") != null);
    try std.testing.expect(std.mem.indexOf(u8, pdf, "startxref") != null);
}

test "period text names open ends" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const mar1: model.Date = .{ .year = 2026, .month = 3, .day = 1 };
    const mar31: model.Date = .{ .year = 2026, .month = 3, .day = 31 };
    try std.testing.expectEqualStrings("from 2026-03-01", try periodText(a, .{ .from = mar1 }));
    try std.testing.expectEqualStrings("until 2026-03-31", try periodText(a, .{ .until = mar31 }));
    try std.testing.expectEqualStrings("2026-03-01 - 2026-03-31", try periodText(a, .{ .between = .{ .start = mar1, .end = mar31 } }));
}

test "pdf shows order number, contract number and periods" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const inv = try model.parseJson(a,
        \\{ "invoiceNumber": "1", "issueDate": "2026-04-01", "orderReference": "PO-4711", "contractReference": "V-2025-12",
        \\  "billingPeriodStart": "2026-03-01", "billingPeriodEnd": "2026-03-31", "seller": {"name":"S"}, "buyer": {"name":"B"},
        \\  "items": [{"description":"Hosting","quantity":1,"unitPrice":1,"taxRate":19,"periodStart":"2026-01-01","periodEnd":"2026-03-31"}] }
    , null);
    const content = try buildContent(a, inv);
    for ([_][]const u8{ "Order no:    PO-4711", "Contract no: V-2025-12", "Period:      2026-03-01 - 2026-03-31", "Period: 2026-01-01 - 2026-03-31" }) |text| {
        try std.testing.expect(std.mem.indexOf(u8, content, text) != null);
    }
}
