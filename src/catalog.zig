//! What front ends show around the input fields: labels, help, code lists,
//! messages and number formatting, in English and German. Nothing here
//! checks input; that is `model.parse`.
const std = @import("std");
const model = @import("model.zig");
const Allocator = std.mem.Allocator;
const ParseError = model.ParseError;

pub const Lang = enum {
    en,
    de,

    /// German for `de`, `de_DE.UTF-8` and the like, English otherwise.
    pub fn fromLocale(locale: []const u8) Lang {
        return if (std.mem.startsWith(u8, locale, "de")) .de else .en;
    }
};

pub const Text = struct {
    en: []const u8,
    de: []const u8,

    pub fn in(t: Text, lang: Lang) []const u8 {
        return switch (lang) {
            .en => t.en,
            .de => t.de,
        };
    }
};

// ---------------------------------------------------------------- units

pub const Unit = struct { code: []const u8, name: Text };

/// The UN/ECE Rec 20 codes most invoices need; any other valid code is
/// accepted by `parse` too.
pub const units = [_]Unit{
    .{ .code = "C62", .name = .{ .en = "piece", .de = "Stück" } },
    .{ .code = "HUR", .name = .{ .en = "hour", .de = "Stunde" } },
    .{ .code = "DAY", .name = .{ .en = "day", .de = "Tag" } },
    .{ .code = "WEE", .name = .{ .en = "week", .de = "Woche" } },
    .{ .code = "MON", .name = .{ .en = "month", .de = "Monat" } },
    .{ .code = "ANN", .name = .{ .en = "year", .de = "Jahr" } },
    .{ .code = "MIN", .name = .{ .en = "minute", .de = "Minute" } },
    .{ .code = "KGM", .name = .{ .en = "kilogram", .de = "Kilogramm" } },
    .{ .code = "GRM", .name = .{ .en = "gram", .de = "Gramm" } },
    .{ .code = "TNE", .name = .{ .en = "tonne", .de = "Tonne" } },
    .{ .code = "MTR", .name = .{ .en = "metre", .de = "Meter" } },
    .{ .code = "KMT", .name = .{ .en = "kilometre", .de = "Kilometer" } },
    .{ .code = "MTK", .name = .{ .en = "square metre", .de = "Quadratmeter" } },
    .{ .code = "MTQ", .name = .{ .en = "cubic metre", .de = "Kubikmeter" } },
    .{ .code = "LTR", .name = .{ .en = "litre", .de = "Liter" } },
    .{ .code = "KWH", .name = .{ .en = "kilowatt hour", .de = "Kilowattstunde" } },
    .{ .code = "LS", .name = .{ .en = "lump sum", .de = "Pauschale" } },
    .{ .code = "SET", .name = .{ .en = "set", .de = "Satz" } },
    .{ .code = "XPK", .name = .{ .en = "package", .de = "Packung" } },
};

/// Case-insensitive, like `parse`.
pub fn unitName(code: []const u8, lang: Lang) ?[]const u8 {
    for (units) |u| {
        if (std.ascii.eqlIgnoreCase(u.code, code)) return u.name.in(lang);
    }
    return null;
}

/// German VAT rates in percent: standard, reduced, zero (§12 UStG).
pub const vat_rates = [_][]const u8{ "19", "7", "0" };

// ---------------------------------------------------------------- fields

pub const Requirement = enum { required, recommended, optional };

pub const Field = enum {
    invoice_number,
    issue_date,
    due_date,
    currency,
    buyer_reference,
    order_reference,
    contract_reference,
    period_start,
    period_end,
    note,
    seller_name,
    seller_street,
    seller_zip,
    seller_city,
    seller_country,
    seller_vat_id,
    seller_email,
    buyer_name,
    buyer_street,
    buyer_zip,
    buyer_city,
    buyer_country,
    buyer_vat_id,
    buyer_email,
    item_description,
    item_quantity,
    item_unit,
    item_unit_price,
    item_tax_rate,
    item_period_start,
    item_period_end,
};

pub const FieldInfo = struct {
    label: Text,
    /// The EN 16931 business term, e.g. `BT-1`.
    term: []const u8,
    help: Text,
    /// A short example or format, shown in an empty field. Never a value
    /// that could be mistaken for one entered, unless `parse` uses it as the
    /// default (unit C62, currency EUR).
    hint: Text = .{ .en = "", .de = "" },
    requirement: Requirement = .optional,
};

pub fn fieldInfo(f: Field) FieldInfo {
    return switch (f) {
        .invoice_number => .{
            .label = .{ .en = "Invoice number", .de = "Rechnungsnummer" },
            .term = "BT-1",
            .help = .{ .en = "Unique, consecutive number of this invoice (§14 Abs. 4 Nr. 4 UStG).", .de = "Fortlaufende, einmalige Nummer dieser Rechnung (§14 Abs. 4 Nr. 4 UStG)." },
            .hint = .{ .en = "e.g. RE-2026-0001", .de = "z. B. RE-2026-0001" },
            .requirement = .required,
        },
        .issue_date => .{
            .label = .{ .en = "Issue date", .de = "Rechnungsdatum" },
            .term = "BT-2",
            .help = .{ .en = "Date the invoice is issued.", .de = "Ausstellungsdatum der Rechnung." },
            .hint = .{ .en = "DD.MM.YYYY", .de = "TT.MM.JJJJ" },
            .requirement = .required,
        },
        .due_date => .{
            .label = .{ .en = "Due date", .de = "Fällig am" },
            .term = "BT-9",
            .help = .{ .en = "Payment due date; +14 means 14 days after the issue date.", .de = "Zahlungsziel; +14 heißt 14 Tage nach dem Rechnungsdatum." },
            .hint = .{ .en = "DD.MM.YYYY or +14", .de = "TT.MM.JJJJ oder +14" },
        },
        .currency => .{
            .label = .{ .en = "Currency", .de = "Währung" },
            .term = "BT-5",
            .help = .{ .en = "ISO 4217 currency code of all amounts.", .de = "ISO-4217-Währungscode aller Beträge." },
            .hint = .{ .en = "EUR", .de = "EUR" },
        },
        .buyer_reference => .{
            .label = .{ .en = "Buyer reference", .de = "Käuferreferenz" },
            .term = "BT-10",
            .help = .{ .en = "Reference given by the buyer; for public-sector buyers the Leitweg-ID.", .de = "Referenz des Käufers; bei öffentlichen Auftraggebern die Leitweg-ID." },
        },
        .order_reference => .{
            .label = .{ .en = "Order number", .de = "Bestellnummer" },
            .term = "BT-13",
            .help = .{ .en = "The buyer's order number; many buyers only pay invoices that name it.", .de = "Bestellnummer des Käufers; viele Käufer bezahlen nur Rechnungen, die sie nennen." },
            .hint = .{ .en = "e.g. PO-4711", .de = "z. B. PO-4711" },
        },
        .contract_reference => .{
            .label = .{ .en = "Contract number", .de = "Vertragsnummer" },
            .term = "BT-12",
            .help = .{ .en = "Number of the contract this invoice is based on, e.g. a maintenance contract.", .de = "Nummer des Vertrags, auf dem die Rechnung beruht, z. B. ein Wartungsvertrag." },
        },
        .period_start => period(.start, "BT-73"),
        .period_end => period(.end, "BT-74"),
        .item_period_start => period(.start, "BT-134"),
        .item_period_end => period(.end, "BT-135"),
        .note => .{
            .label = .{ .en = "Note", .de = "Bemerkung" },
            .term = "BT-22",
            .help = .{ .en = "Free text on the invoice, e.g. payment terms.", .de = "Freitext auf der Rechnung, z. B. Zahlungsbedingungen." },
        },
        .seller_name => party(.seller, "BT-27", .name),
        .seller_street => party(.seller, "BT-35", .street),
        .seller_zip => party(.seller, "BT-38", .zip),
        .seller_city => party(.seller, "BT-37", .city),
        .seller_country => party(.seller, "BT-40", .country),
        .seller_vat_id => .{
            .label = .{ .en = "VAT ID", .de = "USt-IdNr." },
            .term = "BT-31",
            .help = .{ .en = "Your VAT ID (or tax number); an invoice needs one of them (§14 Abs. 4 Nr. 2 UStG).", .de = "Ihre USt-IdNr. (oder Steuernummer); eine davon muss auf der Rechnung stehen (§14 Abs. 4 Nr. 2 UStG)." },
            .hint = .{ .en = "e.g. DE123456789", .de = "z. B. DE123456789" },
            .requirement = .recommended,
        },
        .seller_email => party(.seller, "BT-34", .email),
        .buyer_name => party(.buyer, "BT-44", .name),
        .buyer_street => party(.buyer, "BT-50", .street),
        .buyer_zip => party(.buyer, "BT-53", .zip),
        .buyer_city => party(.buyer, "BT-52", .city),
        .buyer_country => party(.buyer, "BT-55", .country),
        .buyer_vat_id => .{
            .label = .{ .en = "VAT ID", .de = "USt-IdNr." },
            .term = "BT-48",
            .help = .{ .en = "The buyer's VAT ID; needed for reverse charge and EU deliveries.", .de = "USt-IdNr. des Käufers; nötig bei Reverse Charge und EU-Lieferungen." },
            .hint = .{ .en = "e.g. DE987654321", .de = "z. B. DE987654321" },
        },
        .buyer_email => party(.buyer, "BT-49", .email),
        .item_description => .{
            .label = .{ .en = "Description", .de = "Beschreibung" },
            .term = "BT-153",
            .help = .{ .en = "What was delivered or done (§14 Abs. 4 Nr. 5 UStG).", .de = "Was geliefert oder geleistet wurde (§14 Abs. 4 Nr. 5 UStG)." },
            .requirement = .required,
        },
        .item_quantity => .{
            .label = .{ .en = "Qty", .de = "Menge" },
            .term = "BT-129",
            .help = .{ .en = "Quantity; negative for a credit.", .de = "Menge; negativ für eine Gutschrift." },
            .requirement = .required,
        },
        .item_unit => .{
            .label = .{ .en = "Unit", .de = "Einh." },
            .term = "BT-130",
            .help = .{ .en = "UN/ECE Rec 20 unit code, e.g. HUR for hours; default C62 (piece).", .de = "Einheit als UN/ECE-Rec-20-Code, z. B. HUR für Stunden; ohne Angabe C62 (Stück)." },
            .hint = .{ .en = "C62", .de = "C62" },
        },
        .item_unit_price => .{
            .label = .{ .en = "Unit price", .de = "Einzelpreis" },
            .term = "BT-146",
            .help = .{ .en = "Net price of one unit.", .de = "Nettopreis pro Einheit." },
            .requirement = .required,
        },
        .item_tax_rate => .{
            .label = .{ .en = "VAT %", .de = "USt %" },
            .term = "BT-152",
            .help = .{ .en = "VAT rate in percent; in Germany 19, 7 or 0.", .de = "Umsatzsteuersatz in Prozent; in Deutschland 19, 7 oder 0." },
            .requirement = .required,
        },
    };
}

const PeriodEnd = enum { start, end };

fn period(which: PeriodEnd, term: []const u8) FieldInfo {
    const hint: Text = .{ .en = "DD.MM.YYYY", .de = "TT.MM.JJJJ" };
    return switch (which) {
        .start => .{
            .label = .{ .en = "Period from", .de = "Zeitraum von" },
            .term = term,
            .help = .{ .en = "First day of the service period; the invoice must say when the service was performed (§14 Abs. 4 Nr. 6 UStG).", .de = "Erster Tag des Leistungszeitraums; die Rechnung muss den Zeitpunkt der Leistung nennen (§14 Abs. 4 Nr. 6 UStG)." },
            .hint = hint,
        },
        .end => .{
            .label = .{ .en = "Period to", .de = "Zeitraum bis" },
            .term = term,
            .help = .{ .en = "Last day of the service period; not before its first day.", .de = "Letzter Tag des Leistungszeitraums; nicht vor dem ersten Tag." },
            .hint = hint,
        },
    };
}

const PartyRole = enum { seller, buyer };
const PartyField = enum { name, street, zip, city, country, email };

fn party(role: PartyRole, term: []const u8, f: PartyField) FieldInfo {
    // Full name and address of both parties are required on a German
    // invoice (§14 Abs. 4 Nr. 1 UStG), though not by the BASIC profile.
    const address: Requirement = .recommended;
    return switch (f) {
        .name => .{
            .label = .{ .en = "Name", .de = "Name" },
            .term = term,
            .help = switch (role) {
                .seller => .{ .en = "Your full name or company name.", .de = "Ihr vollständiger Name oder Firmenname." },
                .buyer => .{ .en = "The buyer's full name or company name.", .de = "Vollständiger Name oder Firmenname des Käufers." },
            },
            .requirement = .required,
        },
        .street => .{
            .label = .{ .en = "Street", .de = "Straße" },
            .term = term,
            .help = .{ .en = "Street and house number (§14 Abs. 4 Nr. 1 UStG).", .de = "Straße und Hausnummer (§14 Abs. 4 Nr. 1 UStG)." },
            .requirement = address,
        },
        .zip => .{
            .label = .{ .en = "ZIP", .de = "PLZ" },
            .term = term,
            .help = .{ .en = "Postal code.", .de = "Postleitzahl." },
            .requirement = address,
        },
        .city => .{
            .label = .{ .en = "City", .de = "Ort" },
            .term = term,
            .help = .{ .en = "City.", .de = "Ort." },
            .requirement = address,
        },
        .country => .{
            .label = .{ .en = "Country", .de = "Land" },
            .term = term,
            .help = .{ .en = "ISO 3166 country code.", .de = "Ländercode nach ISO 3166." },
            .hint = .{ .en = "DE", .de = "DE" },
            .requirement = address,
        },
        .email => .{
            .label = .{ .en = "Email", .de = "E-Mail" },
            .term = term,
            .help = .{ .en = "Electronic address for invoices.", .de = "Elektronische Adresse für Rechnungen." },
        },
    };
}

/// The field a problem is about, if it is about one.
pub fn problemField(e: ParseError) ?Field {
    return switch (e) {
        error.MissingInvoiceNumber => .invoice_number,
        error.MissingIssueDate, error.InvalidIssueDate => .issue_date,
        error.InvalidDueDate => .due_date,
        error.InvalidCurrency => .currency,
        error.MissingSellerName => .seller_name,
        error.InvalidSellerCountry => .seller_country,
        error.MissingBuyerName => .buyer_name,
        error.InvalidBuyerCountry => .buyer_country,
        error.MissingItemDescription => .item_description,
        error.InvalidUnit => .item_unit,
        error.MissingQuantity, error.InvalidQuantity, error.AmountTooLarge => .item_quantity,
        error.MissingUnitPrice, error.InvalidUnitPrice => .item_unit_price,
        error.MissingTaxRate, error.InvalidTaxRate => .item_tax_rate,
        error.InvalidPeriodStart => .period_start,
        error.InvalidPeriodEnd, error.PeriodEndBeforeStart => .period_end,
        error.InvalidItemPeriodStart => .item_period_start,
        error.InvalidItemPeriodEnd, error.ItemPeriodEndBeforeStart => .item_period_end,
        error.NoItems, error.TooManyItems, error.InvalidJson, error.InvalidZiggy, error.OutOfMemory => null,
    };
}

// ---------------------------------------------------------------- messages

/// A sentence for the user; prefix it with the item number for item errors.
pub fn message(e: ParseError, lang: Lang) [:0]const u8 {
    return switch (lang) {
        .en => model.message(e),
        .de => switch (e) {
            error.OutOfMemory => "Nicht genug Speicher.",
            error.InvalidJson => "Die Eingabe ist kein gültiges Rechnungs-JSON.",
            error.MissingInvoiceNumber => "Die Rechnungsnummer fehlt.",
            error.MissingIssueDate => "Das Rechnungsdatum fehlt.",
            error.InvalidIssueDate => "Das Rechnungsdatum muss ein gültiges Datum sein, z. B. 31.12.2024.",
            error.InvalidDueDate => "Fällig am muss ein gültiges Datum sein, oder +14 für 14 Tage nach dem Rechnungsdatum.",
            error.InvalidCurrency => "Die Währung muss ein dreistelliger ISO-4217-Code sein, z. B. EUR.",
            error.MissingSellerName => "Der Name des Verkäufers fehlt.",
            error.MissingBuyerName => "Der Name des Käufers fehlt.",
            error.InvalidSellerCountry => "Das Land des Verkäufers muss ein zweistelliger ISO-3166-Code sein, z. B. DE.",
            error.InvalidBuyerCountry => "Das Land des Käufers muss ein zweistelliger ISO-3166-Code sein, z. B. DE.",
            error.NoItems => "Mindestens eine Position ist nötig.",
            error.TooManyItems => "Höchstens 1000 Positionen sind möglich.",
            error.MissingItemDescription => "Die Beschreibung fehlt.",
            error.InvalidUnit => "Die Einheit muss ein UN/ECE-Rec-20-Code sein, z. B. C62 oder HUR.",
            error.MissingQuantity => "Die Menge fehlt.",
            error.MissingUnitPrice => "Der Einzelpreis fehlt.",
            error.MissingTaxRate => "Der Umsatzsteuersatz fehlt, auch wenn er 0 ist.",
            error.InvalidQuantity => "Die Menge muss zwischen -1e9 und 1e9 liegen.",
            error.InvalidUnitPrice => "Der Einzelpreis muss zwischen 0 und 1e9 liegen.",
            error.InvalidTaxRate => "Der Umsatzsteuersatz muss zwischen 0 und 100 liegen.",
            error.AmountTooLarge => "Der Positionsbetrag ist zu groß.",
            error.InvalidZiggy => "Die Eingabe ist kein gültiges Ziggy-Dokument.",
            error.InvalidPeriodStart => "Der Beginn des Leistungszeitraums muss ein gültiges Datum sein, z. B. 01.03.2026.",
            error.InvalidPeriodEnd => "Das Ende des Leistungszeitraums muss ein gültiges Datum sein, z. B. 31.03.2026.",
            error.PeriodEndBeforeStart => "Der Leistungszeitraum darf nicht vor seinem Beginn enden.",
            error.InvalidItemPeriodStart => "Der Beginn des Zeitraums muss ein gültiges Datum sein, z. B. 01.03.2026.",
            error.InvalidItemPeriodEnd => "Das Ende des Zeitraums muss ein gültiges Datum sein, z. B. 31.03.2026.",
            error.ItemPeriodEndBeforeStart => "Der Zeitraum darf nicht vor seinem Beginn enden.",
        },
    };
}

// ---------------------------------------------------------------- numbers

pub const NumberStyle = struct {
    decimal_comma: bool = true,
    /// 2 for amounts (`100,50`), 0 to drop trailing zeros (`1,5`, `19`).
    min_decimals: u2 = 2,
};

/// A hundredths value (`model.Cents`, `model.Hundredths`, percent of
/// `model.BasisPoints`) as text for an input field.
pub fn formatHundredths(buf: *[32]u8, v: i64, style: NumberStyle) []const u8 {
    const abs: u64 = @abs(v);
    const frac = abs % 100;
    const sign = if (v < 0) "-" else "";
    const sep: u8 = if (style.decimal_comma) ',' else '.';
    const decimals: u2 = if (frac == 0) style.min_decimals else if (frac % 10 == 0) @max(1, style.min_decimals) else 2;
    return switch (decimals) {
        0 => std.fmt.bufPrint(buf, "{s}{d}", .{ sign, abs / 100 }),
        1 => std.fmt.bufPrint(buf, "{s}{d}{c}{d}", .{ sign, abs / 100, sep, frac / 10 }),
        else => std.fmt.bufPrint(buf, "{s}{d}{c}{d:0>2}", .{ sign, abs / 100, sep, frac }),
    } catch unreachable;
}

/// A typed number in hundredths, rounded like `parse` does; null when it is
/// far outside every valid range.
pub fn toHundredths(x: f64) ?i64 {
    if (!std.math.isFinite(x) or @abs(x) > 1e15) return null;
    return @intFromFloat(@round(x * 100.0));
}

test "unit names" {
    try std.testing.expectEqualStrings("Stunde", unitName("hur", .de).?);
    try std.testing.expectEqualStrings("piece", unitName("C62", .en).?);
    try std.testing.expect(unitName("XYZ", .de) == null);
}

test "every listed unit is accepted by parse" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    for (units) |u| {
        _ = try model.parseItem(arena.allocator(), .{ .description = "x", .unit = u.code, .quantity = 1, .unitPrice = 1, .taxRate = 0 });
    }
}

test "every problem about a field names one, and every message is translated" {
    inline for (@typeInfo(ParseError).error_set.error_names.?) |name| {
        const e = @field(anyerror, name);
        const pe: ParseError = @errorCast(e);
        try std.testing.expect(message(pe, .de).len > 0);
        try std.testing.expect(!std.mem.eql(u8, message(pe, .de), message(pe, .en)));
        _ = problemField(pe);
    }
    try std.testing.expectEqual(Field.item_tax_rate, problemField(error.MissingTaxRate).?);
    try std.testing.expectEqual(Requirement.recommended, fieldInfo(.buyer_street).requirement);
    try std.testing.expectEqualStrings("BT-44", fieldInfo(.buyer_name).term);
}

test "number formatting" {
    var buf: [32]u8 = undefined;
    try std.testing.expectEqualStrings("100,50", formatHundredths(&buf, 10050, .{}));
    try std.testing.expectEqualStrings("-0,05", formatHundredths(&buf, -5, .{}));
    try std.testing.expectEqualStrings("1.00", formatHundredths(&buf, 100, .{ .decimal_comma = false }));
    try std.testing.expectEqualStrings("1,5", formatHundredths(&buf, 150, .{ .min_decimals = 0 }));
    try std.testing.expectEqualStrings("19", formatHundredths(&buf, 1900, .{ .min_decimals = 0 }));
    try std.testing.expectEqualStrings("12,34", formatHundredths(&buf, 1234, .{ .min_decimals = 0 }));
    try std.testing.expectEqualStrings("-92233720368547758,08", formatHundredths(&buf, std.math.minInt(i64), .{}));
    try std.testing.expectEqual(@as(?i64, 10050), toHundredths(100.5));
    try std.testing.expect(toHundredths(std.math.inf(f64)) == null);
    try std.testing.expect(toHundredths(1e300) == null);
}

test "language from the locale" {
    try std.testing.expectEqual(Lang.de, Lang.fromLocale("de_DE.UTF-8"));
    try std.testing.expectEqual(Lang.en, Lang.fromLocale("C"));
}
