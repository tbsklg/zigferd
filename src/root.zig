//! zigferd: create ZUGFeRD / Factur-X (BASIC) e-invoices.
//!
//! 1. Fill a `Draft` (or decode one from JSON) with untrusted input.
//! 2. `parse` it into an `Invoice`; this is the only check of the input.
//! 3. `renderPdf` the invoice into a PDF with the embedded `factur-x.xml`.
//!
//! The library does no I/O and works on any target, including
//! `wasm32-freestanding`. Non-Zig programs use the C ABI in `c_api.zig`.
const std = @import("std");
const Allocator = std.mem.Allocator;

const model = @import("model.zig");
const xml = @import("xml.zig");
const pdf = @import("pdf.zig");
const profile = @import("profile.zig");

/// Labels, help texts, code lists, messages and number formatting for front
/// ends, in English and German.
pub const catalog = @import("catalog.zig");
pub const Lang = catalog.Lang;

/// Seller, customers and last invoice number kept between invoices.
pub const Profile = profile.Profile;
pub const decodeProfile = profile.decodeProfile;
pub const encodeProfile = profile.encodeProfile;
pub const rememberCustomer = profile.rememberCustomer;
pub const findCustomers = profile.findCustomers;
pub const nextInvoiceNumber = profile.nextInvoiceNumber;

pub const Draft = model.Draft;
pub const DraftParty = model.DraftParty;
pub const DraftItem = model.DraftItem;
pub const Diagnostic = model.Diagnostic;
pub const Problem = model.Problem;
pub const ParseError = model.ParseError;

pub const Invoice = model.Invoice;
pub const Party = model.Party;
pub const Line = model.Line;
pub const Totals = model.Totals;
pub const TaxGroup = model.TaxGroup;
pub const Date = model.Date;
pub const CurrencyCode = model.CurrencyCode;
pub const CountryCode = model.CountryCode;
pub const UnitCode = model.UnitCode;
pub const Cents = model.Cents;
pub const Hundredths = model.Hundredths;
pub const BasisPoints = model.BasisPoints;

pub const parse = model.parse;
pub const check = model.check;
pub const parseItem = model.parseItem;
pub const itemNet = model.itemNet;
pub const itemTotals = model.itemTotals;
pub const resolveDueDate = model.resolveDueDate;
pub const parseJson = model.parseJson;
pub const decodeJson = model.decodeJson;
pub const encodeJson = model.encodeJson;
pub const message = model.message;
pub const vatCategory = model.vatCategory;
/// Formats cents, hundredths or basis points with two decimals, e.g. `1190.50`.
pub const formatFixed2 = model.fixed2;
pub const example_json = model.example_json;

/// The Cross Industry Invoice XML (Factur-X BASIC). Caller owns the bytes.
pub fn renderXml(gpa: Allocator, inv: Invoice) Allocator.Error![]u8 {
    return xml.build(gpa, inv);
}

/// The PDF with the invoice XML embedded. Caller owns the bytes.
pub fn renderPdf(gpa: Allocator, inv: Invoice) Allocator.Error![]u8 {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    return gpa.dupe(u8, try pdf.build(a, inv, try xml.build(a, inv)));
}

/// JSON in, PDF out. Caller owns the bytes.
pub fn generate(gpa: Allocator, json: []const u8, diag: ?*Diagnostic) ParseError![]u8 {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    return renderPdf(gpa, try parseJson(arena.allocator(), json, diag));
}

test {
    std.testing.refAllDecls(@This());
    _ = model;
    _ = catalog;
    _ = profile;
    _ = xml;
    _ = pdf;
    _ = @import("pdf_builder.zig");
}

test "generate produces a PDF" {
    const bytes = try generate(std.testing.allocator, example_json, null);
    defer std.testing.allocator.free(bytes);
    try std.testing.expect(std.mem.startsWith(u8, bytes, "%PDF"));
    try std.testing.expect(std.mem.indexOf(u8, bytes, "factur-x.xml") != null);
}

test "generate rejects invalid input" {
    try std.testing.expectError(error.MissingInvoiceNumber, generate(std.testing.allocator,
        \\{ "issueDate": "2024-01-01", "seller": {"name":"a"}, "buyer": {"name":"b"}, "items": [{"description":"x","quantity":1,"unitPrice":1,"taxRate":0}] }
    , null));
}
