//! Generates a Factur-X / ZUGFeRD Cross Industry Invoice (CII) XML document
//! at the BASIC profile level. This is the metadata that gets embedded into
//! the PDF as `factur-x.xml`.
//!
//! Uses the `xml` library's streaming `Writer`, which tracks the open-element
//! stack (so tags can never mismatch) and escapes all text/attribute values.
const std = @import("std");
const Allocator = std.mem.Allocator;
const model = @import("model.zig");
const xml = @import("xml");

const guideline_id_factur_x_basic = "urn:cen.eu:en16931:2017#compliant#urn:factur-x.eu:1p0:basic";

// CII namespace URIs.
const ns_rsm = "urn:un:unece:uncefact:data:standard:CrossIndustryInvoice:100";
const ns_ram = "urn:un:unece:uncefact:data:standard:ReusableAggregateBusinessInformationEntity:100";
const ns_qdt = "urn:un:unece:uncefact:data:standard:QualifiedDataType:100";
const ns_udt = "urn:un:unece:uncefact:data:standard:UnqualifiedDataType:100";

const W = xml.Writer;

/// Build the CII XML for `inv`. Returned bytes are allocated in `a`.
pub fn build(a: Allocator, inv: model.Invoice) Allocator.Error![]u8 {
    var aw = std.Io.Writer.Allocating.init(a);
    // We keep conventional rsm/ram/udt prefixes by driving the writer in
    // non-namespace-aware mode and declaring the namespaces ourselves.
    var w = W.init(a, &aw.writer, .{ .indent = "  ", .namespace_aware = false });
    defer w.deinit();
    buildInner(a, &w, inv) catch return error.OutOfMemory;
    return aw.toOwnedSlice() catch return error.OutOfMemory;
}

/// Write an element whose entire content is a single text value.
fn leaf(w: *W, name: []const u8, value: []const u8) !void {
    try w.elementStart(name);
    try w.text(value);
    try w.elementEnd();
}

/// Write the `<udt:DateTimeString format="102">YYYYMMDD</udt:DateTimeString>`.
fn dateString(w: *W, date: model.Date) !void {
    var buf: [8]u8 = undefined;
    try w.elementStart("udt:DateTimeString");
    try w.attribute("format", "102");
    try w.text(date.yyyymmdd(&buf));
    try w.elementEnd();
}

fn buildInner(a: Allocator, w: *W, inv: model.Invoice) !void {
    const cur = inv.currency.text;

    try w.xmlDeclaration("UTF-8", null);

    try w.elementStart("rsm:CrossIndustryInvoice");
    try w.attribute("xmlns:rsm", ns_rsm);
    try w.attribute("xmlns:ram", ns_ram);
    try w.attribute("xmlns:qdt", ns_qdt);
    try w.attribute("xmlns:udt", ns_udt);

    // --- Document context: declares the Factur-X profile ---
    try w.elementStart("rsm:ExchangedDocumentContext");
    try w.elementStart("ram:GuidelineSpecifiedDocumentContextParameter");
    try leaf(w, "ram:ID", guideline_id_factur_x_basic);
    try w.elementEnd();
    try w.elementEnd();

    // --- Document header ---
    try w.elementStart("rsm:ExchangedDocument");
    try leaf(w, "ram:ID", inv.number);
    try leaf(w, "ram:TypeCode", "380");
    try w.elementStart("ram:IssueDateTime");
    try dateString(w, inv.issue_date);
    try w.elementEnd();
    if (inv.note) |note| {
        try w.elementStart("ram:IncludedNote");
        try leaf(w, "ram:Content", note);
        try w.elementEnd();
    }
    try w.elementEnd();

    try w.elementStart("rsm:SupplyChainTradeTransaction");

    // --- Line items ---
    for (inv.lines, 1..) |ln, line_id| {
        try w.elementStart("ram:IncludedSupplyChainTradeLineItem");

        try w.elementStart("ram:AssociatedDocumentLineDocument");
        try leaf(w, "ram:LineID", try std.fmt.allocPrint(a, "{d}", .{line_id}));
        try w.elementEnd();

        try w.elementStart("ram:SpecifiedTradeProduct");
        try leaf(w, "ram:Name", ln.description);
        try w.elementEnd();

        try w.elementStart("ram:SpecifiedLineTradeAgreement");
        try w.elementStart("ram:NetPriceProductTradePrice");
        try leaf(w, "ram:ChargeAmount", try model.fixed2(a, ln.unit_price));
        try w.elementEnd();
        try w.elementEnd();

        try w.elementStart("ram:SpecifiedLineTradeDelivery");
        try w.elementStart("ram:BilledQuantity");
        try w.attribute("unitCode", ln.unit.text);
        try w.text(try model.fixed2(a, ln.quantity));
        try w.elementEnd();
        try w.elementEnd();

        try w.elementStart("ram:SpecifiedLineTradeSettlement");
        try w.elementStart("ram:ApplicableTradeTax");
        try leaf(w, "ram:TypeCode", "VAT");
        try leaf(w, "ram:CategoryCode", model.vatCategory(ln.rate));
        try leaf(w, "ram:RateApplicablePercent", try model.fixed2(a, ln.rate));
        try w.elementEnd();
        if (ln.period) |p| try writePeriod(w, p);
        try w.elementStart("ram:SpecifiedTradeSettlementLineMonetarySummation");
        try leaf(w, "ram:LineTotalAmount", try model.fixed2(a, ln.net));
        try w.elementEnd();
        try w.elementEnd();

        try w.elementEnd(); // IncludedSupplyChainTradeLineItem
    }

    // --- Header trade agreement (parties) ---
    try w.elementStart("ram:ApplicableHeaderTradeAgreement");
    if (inv.buyer_reference) |ref| try leaf(w, "ram:BuyerReference", ref);
    try writeParty(w, "ram:SellerTradeParty", inv.seller);
    try writeParty(w, "ram:BuyerTradeParty", inv.buyer);
    if (inv.order_reference) |ref| try writeReferencedDocument(w, "ram:BuyerOrderReferencedDocument", ref);
    if (inv.contract_reference) |ref| try writeReferencedDocument(w, "ram:ContractReferencedDocument", ref);
    try w.elementEnd();

    // --- Delivery (empty in BASIC when no explicit delivery date) ---
    try w.elementStart("ram:ApplicableHeaderTradeDelivery");
    try w.elementEnd();

    // --- Settlement: currency, VAT breakdown, payment terms, totals ---
    const totals = inv.totals;
    try w.elementStart("ram:ApplicableHeaderTradeSettlement");
    try leaf(w, "ram:InvoiceCurrencyCode", cur);

    for (totals.groups) |g| {
        try w.elementStart("ram:ApplicableTradeTax");
        try leaf(w, "ram:CalculatedAmount", try model.fixed2(a, g.tax));
        try leaf(w, "ram:TypeCode", "VAT");
        try leaf(w, "ram:BasisAmount", try model.fixed2(a, g.basis));
        try leaf(w, "ram:CategoryCode", model.vatCategory(g.rate));
        try leaf(w, "ram:RateApplicablePercent", try model.fixed2(a, g.rate));
        try w.elementEnd();
    }

    if (inv.period) |p| try writePeriod(w, p);

    if (inv.due_date) |due_date| {
        try w.elementStart("ram:SpecifiedTradePaymentTerms");
        try w.elementStart("ram:DueDateDateTime");
        try dateString(w, due_date);
        try w.elementEnd();
        try w.elementEnd();
    }

    const line_total = try model.fixed2(a, totals.line_total);
    try w.elementStart("ram:SpecifiedTradeSettlementHeaderMonetarySummation");
    try leaf(w, "ram:LineTotalAmount", line_total);
    try leaf(w, "ram:TaxBasisTotalAmount", line_total);
    try w.elementStart("ram:TaxTotalAmount");
    try w.attribute("currencyID", cur);
    try w.text(try model.fixed2(a, totals.tax_total));
    try w.elementEnd();
    const grand = try model.fixed2(a, totals.grand_total);
    try leaf(w, "ram:GrandTotalAmount", grand);
    try leaf(w, "ram:DuePayableAmount", grand);
    try w.elementEnd();

    try w.elementEnd(); // ApplicableHeaderTradeSettlement
    try w.elementEnd(); // SupplyChainTradeTransaction
    try w.elementEnd(); // CrossIndustryInvoice
    try w.eof();
}

fn writePeriod(w: *W, p: model.Period) !void {
    try w.elementStart("ram:BillingSpecifiedPeriod");
    if (p.start()) |d| try dateElement(w, "ram:StartDateTime", d);
    if (p.end()) |d| try dateElement(w, "ram:EndDateTime", d);
    try w.elementEnd();
}

fn dateElement(w: *W, tag: []const u8, date: model.Date) !void {
    try w.elementStart(tag);
    try dateString(w, date);
    try w.elementEnd();
}

fn writeReferencedDocument(w: *W, tag: []const u8, id: []const u8) !void {
    try w.elementStart(tag);
    try leaf(w, "ram:IssuerAssignedID", id);
    try w.elementEnd();
}

fn writeParty(w: *W, tag: []const u8, p: model.Party) !void {
    try w.elementStart(tag);
    try leaf(w, "ram:Name", p.name);
    if (p.street != null or p.zip != null or p.city != null or p.country != null) {
        try w.elementStart("ram:PostalTradeAddress");
        if (p.zip) |zip| try leaf(w, "ram:PostcodeCode", zip);
        if (p.street) |street| try leaf(w, "ram:LineOne", street);
        if (p.city) |city| try leaf(w, "ram:CityName", city);
        if (p.country) |country| try leaf(w, "ram:CountryID", country.text);
        try w.elementEnd();
    }
    if (p.email) |email| {
        try w.elementStart("ram:URIUniversalCommunication");
        try w.elementStart("ram:URIID");
        try w.attribute("schemeID", "EM");
        try w.text(email);
        try w.elementEnd();
        try w.elementEnd();
    }
    if (p.vat_id) |vat_id| {
        try w.elementStart("ram:SpecifiedTaxRegistration");
        try w.elementStart("ram:ID");
        try w.attribute("schemeID", "VA");
        try w.text(vat_id);
        try w.elementEnd();
        try w.elementEnd();
    }
    try w.elementEnd();
}

test "xml builds and contains key fields" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const inv = try model.parseJson(a, model.example_json, null);
    const out = try build(a, inv);
    try std.testing.expect(std.mem.indexOf(u8, out, "urn:factur-x.eu:1p0:basic") != null);
    try std.testing.expect(std.mem.indexOf(u8, out, "<ram:ID>RE-2024-001</ram:ID>") != null);
    try std.testing.expect(std.mem.indexOf(u8, out, "format=\"102\">20240601<") != null);
    try std.testing.expect(std.mem.indexOf(u8, out, "format=\"102\">20240630<") != null);
    try std.testing.expect(std.mem.indexOf(u8, out, "<ram:BilledQuantity unitCode=\"C62\">1.00</ram:BilledQuantity>") != null);
    try std.testing.expect(std.mem.indexOf(u8, out, "<ram:CountryID>DE</ram:CountryID>") != null);
    try std.testing.expect(std.mem.indexOf(u8, out, "<ram:GrandTotalAmount>1801.59</ram:GrandTotalAmount>") != null);
}

test "xml escapes special characters in text" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const inv = try model.parseJson(a,
        \\{ "invoiceNumber": "A&B<1>", "issueDate": "2024-06-01",
        \\  "seller": {"name":"S"}, "buyer": {"name":"B"},
        \\  "items": [{"description":"x","quantity":1,"unitPrice":1,"taxRate":0}] }
    , null);
    const out = try build(a, inv);
    try std.testing.expect(std.mem.indexOf(u8, out, "A&amp;B&lt;1>") != null);
}

fn expectInOrder(haystack: []const u8, needles: []const []const u8) !void {
    var from: usize = 0;
    for (needles) |needle| {
        const at = std.mem.indexOfPos(u8, haystack, from, needle) orelse {
            std.debug.print("missing after offset {d}: {s}\n", .{ from, needle });
            return error.TestExpectedInOrder;
        };
        from = at + needle.len;
    }
}

test "xml has billing periods and references in schema order" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const inv = try model.parseJson(a,
        \\{ "invoiceNumber": "1", "issueDate": "2026-04-01", "dueDate": "2026-04-30",
        \\  "orderReference": "PO-4711", "contractReference": "V-2025-12",
        \\  "billingPeriodStart": "2026-03-01", "billingPeriodEnd": "2026-03-31",
        \\  "seller": {"name":"S"}, "buyer": {"name":"B"},
        \\  "items": [{"description":"Hosting","quantity":1,"unitPrice":1,"taxRate":19,"periodStart":"2026-01-01"}] }
    , null);
    const out = try build(a, inv);
    try expectInOrder(out, &.{
        "<ram:ApplicableTradeTax>",
        "<ram:BillingSpecifiedPeriod>",
        "<ram:StartDateTime>",
        "format=\"102\">20260101<",
        "</ram:StartDateTime>",
        "</ram:BillingSpecifiedPeriod>",
        "<ram:SpecifiedTradeSettlementLineMonetarySummation>",
        "<ram:BuyerTradeParty>",
        "<ram:BuyerOrderReferencedDocument>",
        "<ram:IssuerAssignedID>PO-4711</ram:IssuerAssignedID>",
        "<ram:ContractReferencedDocument>",
        "<ram:IssuerAssignedID>V-2025-12</ram:IssuerAssignedID>",
        "</ram:ApplicableHeaderTradeAgreement>",
        "<ram:ApplicableTradeTax>",
        "<ram:BillingSpecifiedPeriod>",
        "format=\"102\">20260301<",
        "<ram:EndDateTime>",
        "format=\"102\">20260331<",
        "</ram:BillingSpecifiedPeriod>",
        "<ram:SpecifiedTradePaymentTerms>",
    });
    const line_period_start = std.mem.indexOf(u8, out, "<ram:BillingSpecifiedPeriod>").?;
    const line_period = out[line_period_start..std.mem.indexOfPos(u8, out, line_period_start, "</ram:BillingSpecifiedPeriod>").?];
    try std.testing.expect(std.mem.indexOf(u8, line_period, "EndDateTime") == null);
}

test "xml without the optional periods and references has none of their elements" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const out = try build(a, try model.parseJson(a, model.example_json, null));
    for ([_][]const u8{ "BillingSpecifiedPeriod", "BuyerOrderReferencedDocument", "ContractReferencedDocument" }) |tag| {
        try std.testing.expect(std.mem.indexOf(u8, out, tag) == null);
    }
}
