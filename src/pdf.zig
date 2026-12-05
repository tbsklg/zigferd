const std = @import("std");
const Allocator = std.mem.Allocator;
const model = @import("model.zig");
const xml = @import("xml.zig");

const Writer = std.Io.Writer;
const a4_width_pt = 595;
const a4_height_pt = 842;
const margin = 50;
const last_item_row_y = 120;

pub fn build(a: Allocator, inv: model.Invoice, invoice_xml: []const u8) Allocator.Error![]u8 {
    const content = try buildContent(a, inv);
    const xmp = try buildXmp(a, inv);

    var aw = Writer.Allocating.init(a);
    const w = &aw.writer;
    assemble(w, inv, content, xmp, invoice_xml) catch return error.OutOfMemory;
    return aw.toOwnedSlice() catch return error.OutOfMemory;
}

fn assemble(w: *Writer, inv: model.Invoice, content: []const u8, xmp: []const u8, invoice_xml: []const u8) !void {
    const n_objs = 10;
    var off: [n_objs + 1]usize = undefined;

    try w.writeAll("%PDF-1.7\n%\xE2\xE3\xCF\xD3\n");

    off[1] = w.end;
    try w.writeAll("1 0 obj\n<< /Type /Catalog /Pages 2 0 R /Names << /EmbeddedFiles 7 0 R >> /AF [8 0 R] /Metadata 9 0 R /MarkInfo << /Marked true >> >>\nendobj\n");

    off[2] = w.end;
    try w.writeAll("2 0 obj\n<< /Type /Pages /Kids [3 0 R] /Count 1 >>\nendobj\n");

    off[3] = w.end;
    try w.print("3 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 {d} {d}] /Resources << /Font << /F1 5 0 R /F2 6 0 R >> >> /Contents 4 0 R >>\nendobj\n", .{ a4_width_pt, a4_height_pt });

    off[4] = w.end;
    try w.print("4 0 obj\n<< /Length {d} >>\nstream\n", .{content.len});
    try w.writeAll(content);
    try w.writeAll("\nendstream\nendobj\n");

    off[5] = w.end;
    try w.writeAll("5 0 obj\n<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>\nendobj\n");
    off[6] = w.end;
    try w.writeAll("6 0 obj\n<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold /Encoding /WinAnsiEncoding >>\nendobj\n");

    off[7] = w.end;
    try w.writeAll("7 0 obj\n<< /Names [ (factur-x.xml) 8 0 R ] >>\nendobj\n");

    off[8] = w.end;
    try w.writeAll("8 0 obj\n<< /Type /Filespec /F (factur-x.xml) /UF (factur-x.xml) /AFRelationship /Alternative /Desc (Factur-X/ZUGFeRD invoice metadata) /EF << /F 10 0 R /UF 10 0 R >> >>\nendobj\n");

    off[9] = w.end;
    try w.print("9 0 obj\n<< /Type /Metadata /Subtype /XML /Length {d} >>\nstream\n", .{xmp.len});
    try w.writeAll(xmp);
    try w.writeAll("\nendstream\nendobj\n");

    var moddate_buf: [8]u8 = undefined;
    const moddate = inv.issue_date.yyyymmdd(&moddate_buf);
    off[10] = w.end;
    try w.print("10 0 obj\n<< /Type /EmbeddedFile /Subtype /text#2Fxml /Length {d} /Params << /ModDate (D:{s}000000) /Size {d} >> >>\nstream\n", .{ invoice_xml.len, moddate, invoice_xml.len });
    try w.writeAll(invoice_xml);
    try w.writeAll("\nendstream\nendobj\n");

    const xref_off = w.end;
    try w.print("xref\n0 {d}\n", .{n_objs + 1});
    try w.writeAll("0000000000 65535 f \n");
    var i: usize = 1;
    while (i <= n_objs) : (i += 1) {
        try w.print("{d:0>10} 00000 n \n", .{off[i]});
    }

    // PDF/A requires a document /ID; derive it from the invoice number so it is stable.
    const id = std.hash.Wyhash.hash(0x2b1e, inv.number);
    try w.print("trailer\n<< /Size {d} /Root 1 0 R /ID [<{x:0>16}><{x:0>16}>] >>\nstartxref\n{d}\n%%EOF\n", .{ n_objs + 1, id, id, xref_off });
}

fn buildContent(a: Allocator, inv: model.Invoice) Allocator.Error![]u8 {
    var aw = Writer.Allocating.init(a);
    const w = &aw.writer;
    contentInner(a, w, inv) catch return error.OutOfMemory;
    return aw.toOwnedSlice() catch return error.OutOfMemory;
}

fn contentInner(a: Allocator, w: *Writer, inv: model.Invoice) !void {
    var y: i32 = a4_height_pt - margin;
    var date_buf: [10]u8 = undefined;

    try line(w, .bold, 20, margin, y, "RECHNUNG / INVOICE");
    y -= 28;

    try lineFmt(a, w, .regular, 10, margin, y, "Invoice no:  {s}", .{inv.number});
    y -= 14;
    try lineFmt(a, w, .regular, 10, margin, y, "Issue date:  {s}", .{inv.issue_date.iso8601(&date_buf)});
    y -= 14;
    if (inv.due_date) |due_date| {
        try lineFmt(a, w, .regular, 10, margin, y, "Due date:    {s}", .{due_date.iso8601(&date_buf)});
        y -= 14;
    }
    if (inv.buyer_reference) |ref| {
        try lineFmt(a, w, .regular, 10, margin, y, "Buyer ref:   {s}", .{ref});
        y -= 14;
    }

    y -= 14;
    const block_top = y;
    try partyBlock(a, w, col_left, block_top, "Seller / Verkaeufer", inv.seller);
    try partyBlock(a, w, col_right, block_top, "Buyer / Kaeufer", inv.buyer);

    y = block_top - partyHeight(inv) - 10;

    try rule(w, margin, y, a4_width_pt - margin);
    y -= 16;

    try line(w, .bold, 9, col_desc, y, "Description");
    try line(w, .bold, 9, col_qty, y, "Qty");
    try line(w, .bold, 9, col_unit, y, "Unit");
    try line(w, .bold, 9, col_price, y, "Unit price");
    try line(w, .bold, 9, col_vat, y, "VAT%");
    try line(w, .bold, 9, col_net, y, "Net");
    y -= 4;
    try rule(w, margin, y, a4_width_pt - margin);
    y -= 14;

    for (inv.lines) |ln| {
        const net = try model.fixed2(a, ln.net);
        const price = try model.fixed2(a, ln.unit_price);
        const qty = try model.fixed2(a, ln.quantity);
        const vat = try model.fixed2(a, ln.rate);
        try line(w, .regular, 9, col_desc, y, ln.description);
        try line(w, .regular, 9, col_qty, y, qty);
        try line(w, .regular, 9, col_unit, y, ln.unit.text);
        try line(w, .regular, 9, col_price, y, price);
        try line(w, .regular, 9, col_vat, y, vat);
        try line(w, .regular, 9, col_net, y, net);
        y -= 13;
        if (y < last_item_row_y) break;
    }

    y -= 2;
    try rule(w, col_price - 10, y, a4_width_pt - margin);
    y -= 16;

    const cur = inv.currency.text;
    try totalLine(a, w, y, "Net total", inv.totals.line_total, cur, false);
    y -= 14;
    try totalLine(a, w, y, "VAT total", inv.totals.tax_total, cur, false);
    y -= 14;
    try totalLine(a, w, y, "Grand total", inv.totals.grand_total, cur, true);
    y -= 28;

    if (inv.note) |note| {
        try line(w, .bold, 9, margin, y, "Note:");
        y -= 13;
        try line(w, .regular, 9, margin, y, note);
        y -= 20;
    }

    try line(w, .regular, 8, margin, 60, "This PDF contains an embedded ZUGFeRD / Factur-X (BASIC profile) XML invoice: factur-x.xml");
    try line(w, .regular, 8, margin, 48, "Generated by zigferd.");
}

const col_left = margin;
const col_right = 320;
const col_desc = margin;
const col_qty = 280;
const col_unit = 320;
const col_price = 370;
const col_vat = 450;
const col_net = 500;

const Font = enum { regular, bold };

fn fontTag(f: Font) []const u8 {
    return switch (f) {
        .regular => "F1",
        .bold => "F2",
    };
}

fn line(w: *Writer, f: Font, size: i32, x: i32, y: i32, text: []const u8) !void {
    try w.print("BT /{s} {d} Tf {d} {d} Td (", .{ fontTag(f), size, x, y });
    try writeWinAnsiLiteral(w, text);
    try w.writeAll(") Tj ET\n");
}

fn lineFmt(a: Allocator, w: *Writer, f: Font, size: i32, x: i32, y: i32, comptime fmt: []const u8, args: anytype) !void {
    const s = try std.fmt.allocPrint(a, fmt, args);
    try line(w, f, size, x, y, s);
}

fn totalLine(a: Allocator, w: *Writer, y: i32, label: []const u8, cents: i64, cur: []const u8, bold: bool) !void {
    const f: Font = if (bold) .bold else .regular;
    const amount = try model.fixed2(a, cents);
    try line(w, f, 10, col_price - 10, y, label);
    const s = try std.fmt.allocPrint(a, "{s} {s}", .{ amount, cur });
    try line(w, f, 10, col_net - 30, y, s);
}

fn partyBlock(a: Allocator, w: *Writer, x: i32, top: i32, title: []const u8, p: model.Party) !void {
    var y = top;
    try line(w, .bold, 10, x, y, title);
    y -= 14;
    try line(w, .regular, 9, x, y, p.name);
    y -= 12;
    if (p.street) |street| {
        try line(w, .regular, 9, x, y, street);
        y -= 12;
    }
    if (p.zip != null or p.city != null) {
        const s = try std.fmt.allocPrint(a, "{s} {s}", .{ p.zip orelse "", p.city orelse "" });
        try line(w, .regular, 9, x, y, std.mem.trim(u8, s, " "));
        y -= 12;
    }
    if (p.country) |country| {
        try line(w, .regular, 9, x, y, country.text);
        y -= 12;
    }
    if (p.vat_id) |vat_id| {
        const s = try std.fmt.allocPrint(a, "VAT: {s}", .{vat_id});
        try line(w, .regular, 9, x, y, s);
        y -= 12;
    }
    if (p.email) |email| {
        try line(w, .regular, 9, x, y, email);
        y -= 12;
    }
}

fn partyHeight(inv: model.Invoice) i32 {
    return @max(blockLines(inv.seller), blockLines(inv.buyer)) * 12 + 14;
}

fn blockLines(p: model.Party) i32 {
    var n: i32 = 1;
    if (p.street != null) n += 1;
    if (p.zip != null or p.city != null) n += 1;
    if (p.country != null) n += 1;
    if (p.vat_id != null) n += 1;
    if (p.email != null) n += 1;
    return n;
}

fn rule(w: *Writer, x1: i32, y: i32, x2: i32) !void {
    try w.print("{d} {d} m {d} {d} l 0.5 w S\n", .{ x1, y, x2, y });
}

const unicode_euro = 0x20AC;
const winansi_euro = 0x80;

fn writeWinAnsiLiteral(w: *Writer, utf8: []const u8) !void {
    var it = std.unicode.Utf8Iterator{ .bytes = utf8, .i = 0 };
    while (it.nextCodepoint()) |cp| {
        const b: u8 = if (cp <= 0xFF)
            @intCast(cp)
        else if (cp == unicode_euro)
            winansi_euro
        else
            '?';
        switch (b) {
            '(', ')', '\\' => {
                try w.writeByte('\\');
                try w.writeByte(b);
            },
            0...0x1F => try w.writeByte(' '),
            else => try w.writeByte(b),
        }
    }
}

const utf8_bom = "\xEF\xBB\xBF";

fn buildXmp(a: Allocator, inv: model.Invoice) Allocator.Error![]u8 {
    var aw = Writer.Allocating.init(a);
    const w = &aw.writer;
    xmpInner(w, inv) catch return error.OutOfMemory;
    return aw.toOwnedSlice() catch return error.OutOfMemory;
}

fn xmpInner(w: *Writer, inv: model.Invoice) !void {
    try w.writeAll(
        \\<?xpacket begin="
    );
    try w.writeAll(utf8_bom);
    try w.writeAll(
        \\" id="W5M0MpCehiHzreSzNTczkc9d"?>
        \\<x:xmpmeta xmlns:x="adobe:ns:meta/">
        \\ <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        \\  <rdf:Description rdf:about="" xmlns:dc="http://purl.org/dc/elements/1.1/">
        \\   <dc:title><rdf:Alt><rdf:li xml:lang="x-default">
    );
    try xml.esc(w, inv.number);
    try w.writeAll(
        \\</rdf:li></rdf:Alt></dc:title>
        \\  </rdf:Description>
        \\  <rdf:Description rdf:about="" xmlns:pdf="http://ns.adobe.com/pdf/1.3/">
        \\   <pdf:Producer>zigferd</pdf:Producer>
        \\  </rdf:Description>
        \\  <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/">
        \\   <xmp:CreatorTool>zigferd</xmp:CreatorTool>
        \\  </rdf:Description>
        \\  <rdf:Description rdf:about="" xmlns:pdfaid="http://www.aiim.org/pdfa/ns/id/">
        \\   <pdfaid:part>3</pdfaid:part>
        \\   <pdfaid:conformance>B</pdfaid:conformance>
        \\  </rdf:Description>
        \\  <rdf:Description rdf:about="" xmlns:pdfaExtension="http://www.aiim.org/pdfa/ns/extension/" xmlns:pdfaSchema="http://www.aiim.org/pdfa/ns/schema#" xmlns:pdfaProperty="http://www.aiim.org/pdfa/ns/property#">
        \\   <pdfaExtension:schemas>
        \\    <rdf:Bag>
        \\     <rdf:li rdf:parseType="Resource">
        \\      <pdfaSchema:schema>Factur-X PDFA Extension Schema</pdfaSchema:schema>
        \\      <pdfaSchema:namespaceURI>urn:factur-x:pdfa:CrossIndustryDocument:invoice:1p0#</pdfaSchema:namespaceURI>
        \\      <pdfaSchema:prefix>fx</pdfaSchema:prefix>
        \\      <pdfaSchema:property>
        \\       <rdf:Seq>
        \\        <rdf:li rdf:parseType="Resource"><pdfaProperty:name>DocumentFileName</pdfaProperty:name><pdfaProperty:valueType>Text</pdfaProperty:valueType><pdfaProperty:category>external</pdfaProperty:category><pdfaProperty:description>Name of the embedded XML invoice file</pdfaProperty:description></rdf:li>
        \\        <rdf:li rdf:parseType="Resource"><pdfaProperty:name>DocumentType</pdfaProperty:name><pdfaProperty:valueType>Text</pdfaProperty:valueType><pdfaProperty:category>external</pdfaProperty:category><pdfaProperty:description>INVOICE</pdfaProperty:description></rdf:li>
        \\        <rdf:li rdf:parseType="Resource"><pdfaProperty:name>Version</pdfaProperty:name><pdfaProperty:valueType>Text</pdfaProperty:valueType><pdfaProperty:category>external</pdfaProperty:category><pdfaProperty:description>Version of the Factur-X standard</pdfaProperty:description></rdf:li>
        \\        <rdf:li rdf:parseType="Resource"><pdfaProperty:name>ConformanceLevel</pdfaProperty:name><pdfaProperty:valueType>Text</pdfaProperty:valueType><pdfaProperty:category>external</pdfaProperty:category><pdfaProperty:description>Conformance level of the embedded XML</pdfaProperty:description></rdf:li>
        \\       </rdf:Seq>
        \\      </pdfaSchema:property>
        \\     </rdf:li>
        \\    </rdf:Bag>
        \\   </pdfaExtension:schemas>
        \\  </rdf:Description>
        \\  <rdf:Description rdf:about="" xmlns:fx="urn:factur-x:pdfa:CrossIndustryDocument:invoice:1p0#">
        \\   <fx:DocumentType>INVOICE</fx:DocumentType>
        \\   <fx:DocumentFileName>factur-x.xml</fx:DocumentFileName>
        \\   <fx:Version>1.0</fx:Version>
        \\   <fx:ConformanceLevel>BASIC</fx:ConformanceLevel>
        \\  </rdf:Description>
        \\ </rdf:RDF>
        \\</x:xmpmeta>
        \\<?xpacket end="w"?>
    );
}

test "pdf builds with header, xref and embedded file" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const inv = try model.parse(a, model.example_json);
    const x = try xml.build(a, inv);
    const pdf = try build(a, inv, x);
    try std.testing.expect(std.mem.startsWith(u8, pdf, "%PDF-1.7"));
    try std.testing.expect(std.mem.endsWith(u8, pdf, "%%EOF\n"));
    try std.testing.expect(std.mem.indexOf(u8, pdf, "factur-x.xml") != null);
    try std.testing.expect(std.mem.indexOf(u8, pdf, "/EmbeddedFile") != null);
    try std.testing.expect(std.mem.indexOf(u8, pdf, "startxref") != null);
}
