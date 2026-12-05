//! Generates a Factur-X / ZUGFeRD Cross Industry Invoice (CII) XML document
//! at the BASIC profile level. This is the metadata that gets embedded into
//! the PDF as `factur-x.xml`.
const std = @import("std");
const Allocator = std.mem.Allocator;
const model = @import("model.zig");

const Writer = std.Io.Writer;

/// Factur-X BASIC profile guideline identifier (BT-24).
const guideline_basic = "urn:cen.eu:en16931:2017#compliant#urn:factur-x.eu:1p0:basic";

/// Write `s` to `w`, escaping the five XML special characters.
fn esc(w: *Writer, s: []const u8) Writer.Error!void {
    for (s) |c| {
        switch (c) {
            '&' => try w.writeAll("&amp;"),
            '<' => try w.writeAll("&lt;"),
            '>' => try w.writeAll("&gt;"),
            '"' => try w.writeAll("&quot;"),
            '\'' => try w.writeAll("&apos;"),
            else => try w.writeByte(c),
        }
    }
}

/// Build the CII XML for `inv`. Returned bytes are allocated in `a`.
pub fn build(a: Allocator, inv: model.Invoice) Allocator.Error![]u8 {
    var aw = Writer.Allocating.init(a);
    const w = &aw.writer;
    // Allocating writer only fails on OOM; map that to Allocator.Error.
    buildInner(a, w, inv) catch return error.OutOfMemory;
    return aw.toOwnedSlice() catch return error.OutOfMemory;
}

fn buildInner(a: Allocator, w: *Writer, inv: model.Invoice) !void {
    const cur = inv.currency.text;
    var issue_buf: [8]u8 = undefined;
    const issue = inv.issue_date.compact(&issue_buf);

    try w.writeAll(
        \\<?xml version="1.0" encoding="UTF-8"?>
        \\<rsm:CrossIndustryInvoice xmlns:rsm="urn:un:unece:uncefact:data:standard:CrossIndustryInvoice:100" xmlns:ram="urn:un:unece:uncefact:data:standard:ReusableAggregateBusinessInformationEntity:100" xmlns:qdt="urn:un:unece:uncefact:data:standard:QualifiedDataType:100" xmlns:udt="urn:un:unece:uncefact:data:standard:UnqualifiedDataType:100" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
        \\
    );

    // --- Document context: declares the Factur-X profile ---
    try w.writeAll(
        \\  <rsm:ExchangedDocumentContext>
        \\    <ram:GuidelineSpecifiedDocumentContextParameter>
        \\      <ram:ID>
    );
    try esc(w, guideline_basic);
    try w.writeAll(
        \\</ram:ID>
        \\    </ram:GuidelineSpecifiedDocumentContextParameter>
        \\  </rsm:ExchangedDocumentContext>
        \\
    );

    // --- Document header ---
    try w.writeAll("  <rsm:ExchangedDocument>\n    <ram:ID>");
    try esc(w, inv.number);
    try w.writeAll("</ram:ID>\n    <ram:TypeCode>380</ram:TypeCode>\n");
    try w.print("    <ram:IssueDateTime>\n      <udt:DateTimeString format=\"102\">{s}</udt:DateTimeString>\n    </ram:IssueDateTime>\n", .{issue});
    if (inv.note) |note| {
        try w.writeAll("    <ram:IncludedNote>\n      <ram:Content>");
        try esc(w, note);
        try w.writeAll("</ram:Content>\n    </ram:IncludedNote>\n");
    }
    try w.writeAll("  </rsm:ExchangedDocument>\n");

    try w.writeAll("  <rsm:SupplyChainTradeTransaction>\n");

    // --- Line items ---
    for (inv.lines, 1..) |ln, line_id| {
        const line_net = try model.fixed2(a, ln.net);
        const unit_price = try model.fixed2(a, ln.unit_price);
        const qty = try model.fixed2(a, ln.quantity);
        const rate = try model.fixed2(a, ln.rate);

        try w.print("    <ram:IncludedSupplyChainTradeLineItem>\n", .{});
        try w.print("      <ram:AssociatedDocumentLineDocument>\n        <ram:LineID>{d}</ram:LineID>\n      </ram:AssociatedDocumentLineDocument>\n", .{line_id});
        try w.writeAll("      <ram:SpecifiedTradeProduct>\n        <ram:Name>");
        try esc(w, ln.description);
        try w.writeAll("</ram:Name>\n      </ram:SpecifiedTradeProduct>\n");
        try w.print("      <ram:SpecifiedLineTradeAgreement>\n        <ram:NetPriceProductTradePrice>\n          <ram:ChargeAmount>{s}</ram:ChargeAmount>\n        </ram:NetPriceProductTradePrice>\n      </ram:SpecifiedLineTradeAgreement>\n", .{unit_price});
        try w.print("      <ram:SpecifiedLineTradeDelivery>\n        <ram:BilledQuantity unitCode=\"{s}\">{s}</ram:BilledQuantity>\n      </ram:SpecifiedLineTradeDelivery>\n", .{ ln.unit.text, qty });
        try w.writeAll("      <ram:SpecifiedLineTradeSettlement>\n");
        try w.print("        <ram:ApplicableTradeTax>\n          <ram:TypeCode>VAT</ram:TypeCode>\n          <ram:CategoryCode>{s}</ram:CategoryCode>\n          <ram:RateApplicablePercent>{s}</ram:RateApplicablePercent>\n        </ram:ApplicableTradeTax>\n", .{ model.vatCategory(ln.rate), rate });
        try w.print("        <ram:SpecifiedTradeSettlementLineMonetarySummation>\n          <ram:LineTotalAmount>{s}</ram:LineTotalAmount>\n        </ram:SpecifiedTradeSettlementLineMonetarySummation>\n", .{line_net});
        try w.writeAll("      </ram:SpecifiedLineTradeSettlement>\n    </ram:IncludedSupplyChainTradeLineItem>\n");
    }

    // --- Header trade agreement (parties) ---
    try w.writeAll("    <ram:ApplicableHeaderTradeAgreement>\n");
    if (inv.buyer_reference) |ref| {
        try w.writeAll("      <ram:BuyerReference>");
        try esc(w, ref);
        try w.writeAll("</ram:BuyerReference>\n");
    }
    try writeParty(w, "SellerTradeParty", inv.seller);
    try writeParty(w, "BuyerTradeParty", inv.buyer);
    try w.writeAll("    </ram:ApplicableHeaderTradeAgreement>\n");

    // --- Delivery (empty in BASIC when no explicit delivery date) ---
    try w.writeAll("    <ram:ApplicableHeaderTradeDelivery/>\n");

    // --- Settlement: currency, VAT breakdown, payment terms, totals ---
    try w.writeAll("    <ram:ApplicableHeaderTradeSettlement>\n");
    try w.print("      <ram:InvoiceCurrencyCode>{s}</ram:InvoiceCurrencyCode>\n", .{cur});

    const totals = inv.totals;
    for (totals.groups) |g| {
        const basis = try model.fixed2(a, g.basis);
        const tax = try model.fixed2(a, g.tax);
        const rate = try model.fixed2(a, g.rate);
        try w.writeAll("      <ram:ApplicableTradeTax>\n");
        try w.print("        <ram:CalculatedAmount>{s}</ram:CalculatedAmount>\n", .{tax});
        try w.writeAll("        <ram:TypeCode>VAT</ram:TypeCode>\n");
        try w.print("        <ram:BasisAmount>{s}</ram:BasisAmount>\n", .{basis});
        try w.print("        <ram:CategoryCode>{s}</ram:CategoryCode>\n", .{model.vatCategory(g.rate)});
        try w.print("        <ram:RateApplicablePercent>{s}</ram:RateApplicablePercent>\n", .{rate});
        try w.writeAll("      </ram:ApplicableTradeTax>\n");
    }

    if (inv.due_date) |due_date| {
        var due_buf: [8]u8 = undefined;
        try w.print("      <ram:SpecifiedTradePaymentTerms>\n        <ram:DueDateDateTime>\n          <udt:DateTimeString format=\"102\">{s}</udt:DateTimeString>\n        </ram:DueDateDateTime>\n      </ram:SpecifiedTradePaymentTerms>\n", .{due_date.compact(&due_buf)});
    }

    const line_total = try model.fixed2(a, totals.line_total);
    const tax_total = try model.fixed2(a, totals.tax_total);
    const grand = try model.fixed2(a, totals.grand_total);
    try w.writeAll("      <ram:SpecifiedTradeSettlementHeaderMonetarySummation>\n");
    try w.print("        <ram:LineTotalAmount>{s}</ram:LineTotalAmount>\n", .{line_total});
    try w.print("        <ram:TaxBasisTotalAmount>{s}</ram:TaxBasisTotalAmount>\n", .{line_total});
    try w.print("        <ram:TaxTotalAmount currencyID=\"{s}\">{s}</ram:TaxTotalAmount>\n", .{ cur, tax_total });
    try w.print("        <ram:GrandTotalAmount>{s}</ram:GrandTotalAmount>\n", .{grand});
    try w.print("        <ram:DuePayableAmount>{s}</ram:DuePayableAmount>\n", .{grand});
    try w.writeAll("      </ram:SpecifiedTradeSettlementHeaderMonetarySummation>\n");
    try w.writeAll("    </ram:ApplicableHeaderTradeSettlement>\n");

    try w.writeAll("  </rsm:SupplyChainTradeTransaction>\n");
    try w.writeAll("</rsm:CrossIndustryInvoice>\n");
}

fn optElem(w: *Writer, tag: []const u8, value: ?[]const u8) !void {
    const v = value orelse return;
    try w.print("          <ram:{s}>", .{tag});
    try esc(w, v);
    try w.print("</ram:{s}>\n", .{tag});
}

fn writeParty(w: *Writer, tag: []const u8, p: model.Party) !void {
    try w.print("      <ram:{s}>\n        <ram:Name>", .{tag});
    try esc(w, p.name);
    try w.writeAll("</ram:Name>\n");
    if (p.street != null or p.zip != null or p.city != null or p.country != null) {
        try w.writeAll("        <ram:PostalTradeAddress>\n");
        try optElem(w, "PostcodeCode", p.zip);
        try optElem(w, "LineOne", p.street);
        try optElem(w, "CityName", p.city);
        if (p.country) |c| try w.print("          <ram:CountryID>{s}</ram:CountryID>\n", .{c.text});
        try w.writeAll("        </ram:PostalTradeAddress>\n");
    }
    if (p.email) |email| {
        try w.writeAll("        <ram:URIUniversalCommunication>\n          <ram:URIID schemeID=\"EM\">");
        try esc(w, email);
        try w.writeAll("</ram:URIID>\n        </ram:URIUniversalCommunication>\n");
    }
    if (p.vat_id) |vat_id| {
        try w.writeAll("        <ram:SpecifiedTaxRegistration>\n          <ram:ID schemeID=\"VA\">");
        try esc(w, vat_id);
        try w.writeAll("</ram:ID>\n        </ram:SpecifiedTaxRegistration>\n");
    }
    try w.print("      </ram:{s}>\n", .{tag});
}

test "xml builds and contains key fields" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const inv = try model.parse(a, model.example_json);
    const xml = try build(a, inv);
    try std.testing.expect(std.mem.indexOf(u8, xml, "urn:factur-x.eu:1p0:basic") != null);
    try std.testing.expect(std.mem.indexOf(u8, xml, "<ram:ID>RE-2024-001</ram:ID>") != null);
    try std.testing.expect(std.mem.indexOf(u8, xml, "format=\"102\">20240601<") != null);
    try std.testing.expect(std.mem.indexOf(u8, xml, "format=\"102\">20240630<") != null);
    try std.testing.expect(std.mem.indexOf(u8, xml, "<ram:BilledQuantity unitCode=\"C62\">1.00</ram:BilledQuantity>") != null);
    try std.testing.expect(std.mem.indexOf(u8, xml, "<ram:CountryID>DE</ram:CountryID>") != null);
    try std.testing.expect(std.mem.indexOf(u8, xml, "<ram:GrandTotalAmount>1801.59</ram:GrandTotalAmount>") != null);
}
