const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Cents = i64;
pub const Hundredths = i64;
pub const BasisPoints = u16;

pub const Date = struct {
    year: u16,
    month: u8,
    day: u8,

    pub fn parseIso8601(s: []const u8) ?Date {
        if (s.len != 10 or s[4] != '-' or s[7] != '-') return null;
        const y = digits(s[0..4]) orelse return null;
        const m = digits(s[5..7]) orelse return null;
        const d = digits(s[8..10]) orelse return null;
        if (y < 1000 or m < 1 or m > 12 or d < 1 or d > daysInMonth(y, m)) return null;
        return .{ .year = @intCast(y), .month = @intCast(m), .day = @intCast(d) };
    }

    /// A date as people type it: `2024-12-31`, `31.12.2024`, `31.12.24` or
    /// `1.6.2024`. Two-digit years are 2000-2099.
    pub fn parseInput(s: []const u8) ?Date {
        if (parseIso8601(s)) |d| return d;
        var it = std.mem.splitScalar(u8, s, '.');
        const d_text = it.next() orelse return null;
        const m_text = it.next() orelse return null;
        const y_text = it.next() orelse return null;
        if (it.next() != null) return null;
        if (d_text.len < 1 or d_text.len > 2 or m_text.len < 1 or m_text.len > 2) return null;
        if (y_text.len != 2 and y_text.len != 4) return null;
        const d = digits(d_text) orelse return null;
        const m = digits(m_text) orelse return null;
        var y = digits(y_text) orelse return null;
        if (y_text.len == 2) y += 2000;
        if (y < 1000 or m < 1 or m > 12 or d < 1 or d > daysInMonth(y, m)) return null;
        return .{ .year = @intCast(y), .month = @intCast(m), .day = @intCast(d) };
    }

    /// Days since 1970-01-01 (negative before), for date arithmetic.
    pub fn toEpochDays(self: Date) i32 {
        // Howard Hinnant's days_from_civil.
        const y: i32 = @as(i32, self.year) - @intFromBool(self.month <= 2);
        const era = @divFloor(y, 400);
        const yoe = y - era * 400;
        const mp: i32 = @mod(@as(i32, self.month) + 9, 12);
        const doy = @divFloor(153 * mp + 2, 5) + @as(i32, self.day) - 1;
        const doe = yoe * 365 + @divFloor(yoe, 4) - @divFloor(yoe, 100) + doy;
        return era * 146097 + doe - 719468;
    }

    /// Null outside the years 1000-9999 that `Date` can represent.
    pub fn fromEpochDays(days: i32) ?Date {
        // Well outside years 1000-9999; keeps the arithmetic below from overflowing.
        if (days < -400_000 or days > 3_000_000) return null;
        const z = days + 719468;
        const era = @divFloor(z, 146097);
        const doe = z - era * 146097;
        const yoe = @divFloor(doe - @divFloor(doe, 1460) + @divFloor(doe, 36524) - @divFloor(doe, 146096), 365);
        const doy = doe - (365 * yoe + @divFloor(yoe, 4) - @divFloor(yoe, 100));
        const mp = @divFloor(5 * doy + 2, 153);
        const d = doy - @divFloor(153 * mp + 2, 5) + 1;
        const m = if (mp < 10) mp + 3 else mp - 9;
        const y = yoe + era * 400 + @intFromBool(m <= 2);
        if (y < 1000 or y > 9999) return null;
        return .{ .year = @intCast(y), .month = @intCast(m), .day = @intCast(d) };
    }

    pub fn addDays(self: Date, n: i32) ?Date {
        return fromEpochDays(self.toEpochDays() +| n);
    }

    /// 0 is Monday.
    pub fn weekday(self: Date) u3 {
        // 1970-01-01 was a Thursday.
        return @intCast(@mod(self.toEpochDays() + 3, 7));
    }

    /// `31.12.2024`, the German way of writing a date.
    pub fn ddmmyyyy(self: Date, buf: *[10]u8) []const u8 {
        putDigits(buf[0..2], self.day);
        buf[2] = '.';
        putDigits(buf[3..5], self.month);
        buf[5] = '.';
        putDigits(buf[6..10], self.year);
        return buf;
    }

    pub fn yyyymmdd(self: Date, buf: *[8]u8) []const u8 {
        putDigits(buf[0..4], self.year);
        putDigits(buf[4..6], self.month);
        putDigits(buf[6..8], self.day);
        return buf;
    }

    pub fn iso8601(self: Date, buf: *[10]u8) []const u8 {
        putDigits(buf[0..4], self.year);
        buf[4] = '-';
        putDigits(buf[5..7], self.month);
        buf[7] = '-';
        putDigits(buf[8..10], self.day);
        return buf;
    }

    fn digits(s: []const u8) ?u32 {
        var n: u32 = 0;
        for (s) |c| {
            if (c < '0' or c > '9') return null;
            n = n * 10 + (c - '0');
        }
        return n;
    }

    fn daysInMonth(y: u32, m: u32) u32 {
        return switch (m) {
            2 => if ((y % 4 == 0 and y % 100 != 0) or y % 400 == 0) 29 else 28,
            4, 6, 9, 11 => 30,
            else => 31,
        };
    }

    fn putDigits(out: []u8, v: u16) void {
        var x = v;
        var i = out.len;
        while (i > 0) {
            i -= 1;
            out[i] = '0' + @as(u8, @intCast(x % 10));
            x /= 10;
        }
    }
};

pub const CurrencyCode = struct { text: []const u8 };
pub const CountryCode = struct { text: []const u8 };
pub const UnitCode = struct { text: []const u8 };

pub const Party = struct {
    name: []const u8,
    street: ?[]const u8,
    zip: ?[]const u8,
    city: ?[]const u8,
    country: ?CountryCode,
    vat_id: ?[]const u8,
    email: ?[]const u8,
};

pub const Period = union(enum) {
    from: Date,
    until: Date,
    between: struct { start: Date, end: Date },

    pub fn start(p: Period) ?Date {
        return switch (p) {
            .from => |d| d,
            .until => null,
            .between => |b| b.start,
        };
    }

    pub fn end(p: Period) ?Date {
        return switch (p) {
            .from => null,
            .until => |d| d,
            .between => |b| b.end,
        };
    }
};

pub const Line = struct {
    description: []const u8,
    quantity: Hundredths,
    unit: UnitCode,
    unit_price: Cents,
    rate: BasisPoints,
    net: Cents,
    period: ?Period,
};

pub const TaxGroup = struct {
    rate: BasisPoints,
    basis: Cents,
    tax: Cents,
};

pub const Totals = struct {
    groups: []const TaxGroup,
    line_total: Cents,
    tax_total: Cents,
    grand_total: Cents,
};

pub const Invoice = struct {
    number: []const u8,
    issue_date: Date,
    due_date: ?Date,
    currency: CurrencyCode,
    buyer_reference: ?[]const u8,
    order_reference: ?[]const u8,
    contract_reference: ?[]const u8,
    period: ?Period,
    note: ?[]const u8,
    seller: Party,
    buyer: Party,
    lines: []const Line,
    totals: Totals,
};

pub fn vatCategory(rate: BasisPoints) []const u8 {
    return if (rate == 0) "Z" else "S";
}

/// Untrusted invoice input, shaped like the JSON format (field names match).
/// Empty strings count as absent. Turn it into an `Invoice` with `parse`.
pub const Draft = struct {
    invoiceNumber: []const u8 = "",
    issueDate: []const u8 = "",
    dueDate: []const u8 = "",
    currency: []const u8 = "",
    buyerReference: []const u8 = "",
    orderReference: []const u8 = "",
    contractReference: []const u8 = "",
    billingPeriodStart: []const u8 = "",
    billingPeriodEnd: []const u8 = "",
    note: []const u8 = "",
    seller: DraftParty = .{},
    buyer: DraftParty = .{},
    items: []const DraftItem = &.{},
};

pub const DraftParty = struct {
    name: []const u8 = "",
    street: []const u8 = "",
    zip: []const u8 = "",
    city: []const u8 = "",
    country: []const u8 = "",
    vatId: []const u8 = "",
    email: []const u8 = "",
};

pub const DraftItem = struct {
    description: []const u8 = "",
    quantity: ?f64 = null,
    unit: []const u8 = "",
    unitPrice: ?f64 = null,
    taxRate: ?f64 = null,
    periodStart: []const u8 = "",
    periodEnd: []const u8 = "",
};

/// Where a `ParseError` came from, for errors that do not say it themselves.
pub const Diagnostic = struct {
    /// Index into `Draft.items` of the item that failed.
    item: ?usize = null,
};

/// One reason a draft is not a valid invoice; see `check`.
pub const Problem = struct {
    err: ParseError,
    /// Index into `Draft.items` for line item errors.
    item: ?usize = null,
};

pub const ParseError = error{
    InvalidJson,
    MissingInvoiceNumber,
    MissingIssueDate,
    InvalidIssueDate,
    InvalidDueDate,
    InvalidCurrency,
    MissingSellerName,
    MissingBuyerName,
    InvalidSellerCountry,
    InvalidBuyerCountry,
    NoItems,
    TooManyItems,
    MissingItemDescription,
    InvalidUnit,
    MissingQuantity,
    MissingUnitPrice,
    MissingTaxRate,
    InvalidQuantity,
    InvalidUnitPrice,
    InvalidTaxRate,
    AmountTooLarge,
    InvalidZiggy,
    InvalidPeriodStart,
    InvalidPeriodEnd,
    PeriodEndBeforeStart,
    InvalidItemPeriodStart,
    InvalidItemPeriodEnd,
    ItemPeriodEndBeforeStart,
} || Allocator.Error;

const default_currency = "EUR";
const default_unit = "C62";
const max_lines = 1000;
const max_payment_days = 3650;
const max_quantity = 1e9;
const max_unit_price = 1e9;
const max_line_cents = std.math.maxInt(Cents) / (max_lines * 2);

/// Decode JSON into a `Draft` without checking any field.
pub fn decodeJson(a: Allocator, json: []const u8) ParseError!Draft {
    return std.json.parseFromSliceLeaky(Draft, a, json, .{
        .ignore_unknown_fields = true,
        .allocate = .alloc_always,
    }) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidJson,
    };
}

pub fn encodeJson(a: Allocator, draft: Draft) Allocator.Error![]u8 {
    return std.json.Stringify.valueAlloc(a, draft, .{ .whitespace = .indent_2 });
}

pub fn parseJson(a: Allocator, json: []const u8, diag: ?*Diagnostic) ParseError!Invoice {
    return parse(a, try decodeJson(a, json), diag);
}

/// The only way from untrusted input to an `Invoice`. Strings in the result
/// may point into `draft`. Stops at the first error; on an item error,
/// `diag.item` is set. `check` lists all errors instead.
pub fn parse(a: Allocator, raw: Draft, diag: ?*Diagnostic) ParseError!Invoice {
    var c: Collector = .{ .a = a, .diag = diag };
    return (try parseWith(a, raw, &c)).?;
}

/// Every problem that keeps `raw` from being an invoice, in form order; empty
/// when `parse` would succeed.
pub fn check(a: Allocator, raw: Draft) Allocator.Error![]const Problem {
    var problems: std.ArrayList(Problem) = .empty;
    var c: Collector = .{ .a = a, .problems = &problems };
    _ = parseWith(a, raw, &c) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => unreachable,
    };
    return problems.items;
}

/// One line item on its own, so a front end can show its net amount while
/// other parts of the invoice are still incomplete.
pub fn parseItem(a: Allocator, raw: DraftItem) ParseError!Line {
    var c: Collector = .{ .a = a };
    return (try parseLine(&c, raw)).?;
}

/// Runs the field rules either failing fast (`parse`) or collecting every
/// problem (`check`). A rule that failed while collecting yields null, and
/// rules that depend on it are skipped.
const Collector = struct {
    a: Allocator,
    problems: ?*std.ArrayList(Problem) = null,
    diag: ?*Diagnostic = null,
    item: ?usize = null,
    failed: bool = false,

    fn take(c: *Collector, comptime T: type, r: ParseError!T) ParseError!?T {
        return r catch |e| {
            if (e == error.OutOfMemory) return e;
            const list = c.problems orelse {
                if (c.diag) |d| d.item = c.item;
                return e;
            };
            try list.append(c.a, .{ .err = e, .item = c.item });
            c.failed = true;
            return null;
        };
    }
};

fn parseWith(a: Allocator, raw: Draft, c: *Collector) ParseError!?Invoice {
    const number = try c.take([]const u8, requiredText(raw.invoiceNumber, error.MissingInvoiceNumber));
    const issue_date = try c.take(Date, parseIssueDate(raw.issueDate));
    const due_date = try c.take(?Date, parseDueDate(raw.dueDate, issue_date));
    const currency = try c.take([]const u8, parseCurrency(a, raw.currency));
    const period = try parsePeriod(c, raw.billingPeriodStart, raw.billingPeriodEnd, invoice_period_errors);
    const seller = try parseParty(c, raw.seller, error.MissingSellerName, error.InvalidSellerCountry);
    const buyer = try parseParty(c, raw.buyer, error.MissingBuyerName, error.InvalidBuyerCountry);

    _ = try c.take(void, itemCount(raw.items.len));
    const lines = try a.alloc(Line, @min(raw.items.len, max_lines));
    for (raw.items[0..lines.len], lines, 0..) |item, *out, i| {
        c.item = i;
        if (try parseLine(c, item)) |ln| out.* = ln;
    }
    c.item = null;

    if (c.failed) return null;
    return .{
        .number = number.?,
        .issue_date = issue_date.?,
        .due_date = due_date.?,
        .currency = .{ .text = currency.? },
        .buyer_reference = optionalText(raw.buyerReference),
        .order_reference = optionalText(raw.orderReference),
        .contract_reference = optionalText(raw.contractReference),
        .period = period.?,
        .note = optionalText(raw.note),
        .seller = seller.?,
        .buyer = buyer.?,
        .lines = lines,
        .totals = try computeTotals(a, lines),
    };
}

/// A line's net amount from quantity and unit price alone, rounded like
/// `parse`: for showing it while the rest of the line is incomplete.
pub fn itemNet(raw: DraftItem) ParseError!Cents {
    return lineNet(try parseQuantity(raw.quantity), try parseUnitPrice(raw.unitPrice));
}

/// Totals of an incomplete draft, grouped and rounded like `parse`: items
/// without a valid net count as nothing, items without a valid VAT rate
/// count with their net but no VAT. Equals `Invoice.totals` once the draft
/// parses.
pub fn itemTotals(a: Allocator, items: []const DraftItem) Allocator.Error!Totals {
    var amounts: std.ArrayList(Amount) = .empty;
    var unrated: Cents = 0;
    for (items) |item| {
        const net = itemNet(item) catch continue;
        const rate = parseTaxRate(item.taxRate) catch {
            unrated += net;
            continue;
        };
        try amounts.append(a, .{ .net = net, .rate = rate });
    }
    var t = try computeTotals(a, amounts.items);
    t.line_total += unrated;
    t.grand_total += unrated;
    return t;
}

const Amount = struct { net: Cents, rate: BasisPoints };

/// The due date `parse` would compute from these two fields, for showing it
/// while the form is incomplete; null if there is none or either is invalid.
pub fn resolveDueDate(issue_date: []const u8, due_date: []const u8) ?Date {
    const issue = parseIssueDate(issue_date) catch null;
    return parseDueDate(due_date, issue) catch null;
}

fn itemCount(n: usize) ParseError!void {
    if (n == 0) return error.NoItems;
    if (n > max_lines) return error.TooManyItems;
}

fn parseIssueDate(s: []const u8) ParseError!Date {
    const t = try requiredText(s, error.MissingIssueDate);
    return Date.parseInput(t) orelse error.InvalidIssueDate;
}

/// Also `+N`: N days after the issue date, as payment terms are usually given.
/// Null without a due date, or while the issue date is invalid.
fn parseDueDate(s: []const u8, issue: ?Date) ParseError!?Date {
    const t = optionalText(s) orelse return null;
    if (t[0] != '+') return Date.parseInput(t) orelse error.InvalidDueDate;
    const n = std.fmt.parseUnsigned(u16, t[1..], 10) catch return error.InvalidDueDate;
    if (n > max_payment_days) return error.InvalidDueDate;
    return (issue orelse return null).addDays(n) orelse error.InvalidDueDate;
}

fn parseCurrency(a: Allocator, s: []const u8) ParseError![]const u8 {
    return (try parseCode(a, optionalText(s) orelse default_currency, 3, 3, false)) orelse error.InvalidCurrency;
}

const PeriodErrors = struct {
    invalid_start: ParseError,
    invalid_end: ParseError,
    end_before_start: ParseError,
};

const invoice_period_errors: PeriodErrors = .{
    .invalid_start = error.InvalidPeriodStart,
    .invalid_end = error.InvalidPeriodEnd,
    .end_before_start = error.PeriodEndBeforeStart,
};

const item_period_errors: PeriodErrors = .{
    .invalid_start = error.InvalidItemPeriodStart,
    .invalid_end = error.InvalidItemPeriodEnd,
    .end_before_start = error.ItemPeriodEndBeforeStart,
};

fn parsePeriod(c: *Collector, start_text: []const u8, end_text: []const u8, errs: PeriodErrors) ParseError!??Period {
    const start = try c.take(?Date, optionalDate(start_text, errs.invalid_start));
    const end = try c.take(?Date, optionalDate(end_text, errs.invalid_end));
    return try c.take(?Period, periodOf(start orelse return null, end orelse return null, errs.end_before_start));
}

fn optionalDate(s: []const u8, invalid: ParseError) ParseError!?Date {
    const t = optionalText(s) orelse return null;
    return Date.parseInput(t) orelse invalid;
}

fn periodOf(start: ?Date, end: ?Date, end_before_start: ParseError) ParseError!?Period {
    const s = start orelse return if (end) |e| .{ .until = e } else null;
    const e = end orelse return .{ .from = s };
    if (e.toEpochDays() < s.toEpochDays()) return end_before_start;
    return .{ .between = .{ .start = s, .end = e } };
}

/// A sentence for the user; prefix it with the item number from `Diagnostic`.
pub fn message(e: ParseError) [:0]const u8 {
    return switch (e) {
        error.OutOfMemory => "Out of memory.",
        error.InvalidJson => "The input is not valid invoice JSON.",
        error.MissingInvoiceNumber => "Invoice number is required.",
        error.MissingIssueDate => "Issue date is required.",
        error.InvalidIssueDate => "Issue date must be an existing date, e.g. 31.12.2024 or 2024-12-31.",
        error.InvalidDueDate => "Due date must be an existing date, or +14 for 14 days after the issue date.",
        error.InvalidCurrency => "Currency must be a 3-letter ISO 4217 code, e.g. EUR.",
        error.MissingSellerName => "Seller name is required.",
        error.MissingBuyerName => "Buyer name is required.",
        error.InvalidSellerCountry => "Seller country must be a 2-letter ISO 3166 code, e.g. DE.",
        error.InvalidBuyerCountry => "Buyer country must be a 2-letter ISO 3166 code, e.g. DE.",
        error.NoItems => "At least one line item is required.",
        error.TooManyItems => "At most 1000 line items are allowed.",
        error.MissingItemDescription => "Description is required.",
        error.InvalidUnit => "Unit must be a UN/ECE Rec 20 code, e.g. C62 or HUR.",
        error.MissingQuantity => "Quantity is required.",
        error.MissingUnitPrice => "Unit price is required.",
        error.MissingTaxRate => "VAT rate is required, also when it is 0.",
        error.InvalidQuantity => "Quantity must be between -1e9 and 1e9.",
        error.InvalidUnitPrice => "Unit price must be between 0 and 1e9.",
        error.InvalidTaxRate => "VAT rate must be between 0 and 100.",
        error.AmountTooLarge => "Line amount is too large.",
        error.InvalidZiggy => "The input is not a valid ziggy document.",
        error.InvalidPeriodStart => "Billing period start must be an existing date, e.g. 01.03.2026 or 2026-03-01.",
        error.InvalidPeriodEnd => "Billing period end must be an existing date, e.g. 31.03.2026 or 2026-03-31.",
        error.PeriodEndBeforeStart => "Billing period must not end before it starts.",
        error.InvalidItemPeriodStart => "Period start must be an existing date, e.g. 01.03.2026 or 2026-03-01.",
        error.InvalidItemPeriodEnd => "Period end must be an existing date, e.g. 31.03.2026 or 2026-03-31.",
        error.ItemPeriodEndBeforeStart => "Period must not end before it starts.",
    };
}

fn parseParty(c: *Collector, raw: DraftParty, missing_name: ParseError, invalid_country: ParseError) ParseError!?Party {
    const name = try c.take([]const u8, requiredText(raw.name, missing_name));
    const country = try c.take(?CountryCode, parseCountry(c.a, raw.country, invalid_country));
    return .{
        .name = name orelse return null,
        .street = optionalText(raw.street),
        .zip = optionalText(raw.zip),
        .city = optionalText(raw.city),
        .country = country orelse return null,
        .vat_id = optionalText(raw.vatId),
        .email = optionalText(raw.email),
    };
}

fn parseCountry(a: Allocator, s: []const u8, invalid: ParseError) ParseError!?CountryCode {
    const t = optionalText(s) orelse return null;
    return .{ .text = (try parseCode(a, t, 2, 2, false)) orelse return invalid };
}

fn parseLine(c: *Collector, raw: DraftItem) ParseError!?Line {
    const description = try c.take([]const u8, requiredText(raw.description, error.MissingItemDescription));
    const unit = try c.take([]const u8, parseUnit(c.a, raw.unit));
    const quantity = try c.take(Hundredths, parseQuantity(raw.quantity));
    const unit_price = try c.take(Cents, parseUnitPrice(raw.unitPrice));
    const rate = try c.take(BasisPoints, parseTaxRate(raw.taxRate));
    const period = try parsePeriod(c, raw.periodStart, raw.periodEnd, item_period_errors);
    const net = try c.take(Cents, lineNet(quantity orelse return null, unit_price orelse return null));
    return .{
        .description = description orelse return null,
        .quantity = quantity.?,
        .unit = .{ .text = unit orelse return null },
        .unit_price = unit_price.?,
        .rate = rate orelse return null,
        .period = period orelse return null,
        .net = net orelse return null,
    };
}

fn parseUnit(a: Allocator, s: []const u8) ParseError![]const u8 {
    return (try parseCode(a, optionalText(s) orelse default_unit, 2, 3, true)) orelse error.InvalidUnit;
}

fn parseQuantity(raw: ?f64) ParseError!Hundredths {
    return scaled100(raw orelse return error.MissingQuantity, max_quantity) orelse error.InvalidQuantity;
}

fn parseUnitPrice(raw: ?f64) ParseError!Cents {
    const v = scaled100(raw orelse return error.MissingUnitPrice, max_unit_price) orelse return error.InvalidUnitPrice;
    // EN 16931 BR-27
    if (v < 0) return error.InvalidUnitPrice;
    return v;
}

fn parseTaxRate(raw: ?f64) ParseError!BasisPoints {
    // A missing rate must not default to 0, which would make the line zero-rated (Z).
    const v = scaled100(raw orelse return error.MissingTaxRate, 100) orelse return error.InvalidTaxRate;
    if (v < 0) return error.InvalidTaxRate;
    return @intCast(v);
}

fn lineNet(quantity: Hundredths, unit_price: Cents) ParseError!Cents {
    const net = divRoundHalfAwayFromZero(@as(i128, quantity) * unit_price, 100);
    if (@abs(net) > max_line_cents) return error.AmountTooLarge;
    return @intCast(net);
}

/// `lines`: anything with `net` and `rate`, i.e. `Line` or `Amount`.
fn computeTotals(a: Allocator, lines: anytype) Allocator.Error!Totals {
    var groups: std.ArrayList(TaxGroup) = .empty;
    var line_total: Cents = 0;
    for (lines) |ln| {
        line_total += ln.net;
        for (groups.items) |*g| {
            if (g.rate == ln.rate) {
                g.basis += ln.net;
                break;
            }
        } else try groups.append(a, .{ .rate = ln.rate, .basis = ln.net, .tax = 0 });
    }

    var tax_total: Cents = 0;
    for (groups.items) |*g| {
        g.tax = @intCast(divRoundHalfAwayFromZero(@as(i128, g.basis) * g.rate, 10_000));
        tax_total += g.tax;
    }

    return .{
        .groups = groups.items,
        .line_total = line_total,
        .tax_total = tax_total,
        .grand_total = line_total + tax_total,
    };
}

fn trim(s: []const u8) []const u8 {
    return std.mem.trim(u8, s, " \t\r\n");
}

fn requiredText(s: []const u8, missing: ParseError) ParseError![]const u8 {
    const t = trim(s);
    if (t.len == 0) return missing;
    return t;
}

fn optionalText(s: []const u8) ?[]const u8 {
    const t = trim(s);
    return if (t.len == 0) null else t;
}

fn parseCode(a: Allocator, s: []const u8, min_len: usize, max_len: usize, allow_digits: bool) Allocator.Error!?[]const u8 {
    if (s.len < min_len or s.len > max_len) return null;
    for (s) |c| {
        if (!(std.ascii.isAlphabetic(c) or (allow_digits and std.ascii.isDigit(c)))) return null;
    }
    const out = try a.alloc(u8, s.len);
    for (s, out) |c, *o| o.* = std.ascii.toUpper(c);
    return out;
}

fn scaled100(x: f64, max_abs: f64) ?i64 {
    if (!std.math.isFinite(x) or @abs(x) > max_abs) return null;
    const v: i64 = @intFromFloat(@round(x * 100.0));
    return v;
}

fn divRoundHalfAwayFromZero(n: i128, d: i128) i128 {
    const half = @divTrunc(d, 2);
    return if (n >= 0) @divTrunc(n + half, d) else @divTrunc(n - half, d);
}

pub fn fixed2(a: Allocator, v: i64) Allocator.Error![]u8 {
    const abs: u64 = @abs(v);
    return std.fmt.allocPrint(a, "{s}{d}.{d:0>2}", .{
        if (v < 0) "-" else "",
        abs / 100,
        abs % 100,
    });
}

pub const example_json =
    \\{
    \\  "invoiceNumber": "RE-2024-001",
    \\  "issueDate": "2024-06-01",
    \\  "dueDate": "2024-06-30",
    \\  "currency": "EUR",
    \\  "buyerReference": "PO-42",
    \\  "note": "Zahlbar innerhalb von 30 Tagen.",
    \\  "seller": { "name": "Muster GmbH", "street": "Musterstr. 1", "zip": "12345", "city": "Berlin", "country": "DE", "vatId": "DE123456789" },
    \\  "buyer": { "name": "Kunde AG", "street": "Kundenweg 2", "zip": "54321", "city": "Koeln", "country": "DE" },
    \\  "items": [
    \\    { "description": "Beratung", "quantity": 10, "unit": "HUR", "unitPrice": 100.0, "taxRate": 19.0 },
    \\    { "description": "Lizenz", "quantity": 1, "unit": "C62", "unitPrice": 500.0, "taxRate": 19.0 },
    \\    { "description": "Versand", "quantity": 1, "unitPrice": 15.5, "taxRate": 7 }
    \\  ]
    \\}
;

fn expectParseError(expected: ParseError, json: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectError(expected, parseJson(arena.allocator(), json, null));
}

fn withItem(comptime item: []const u8) []const u8 {
    return
    \\{ "invoiceNumber": "1", "issueDate": "2024-01-01", "seller": {"name":"S"}, "buyer": {"name":"B"}, "items": [
    ++ item ++
        \\] }
    ;
}

test "parse example invoice" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const inv = try parseJson(arena.allocator(), example_json, null);

    try std.testing.expectEqualStrings("RE-2024-001", inv.number);
    try std.testing.expectEqual(Date{ .year = 2024, .month = 6, .day = 1 }, inv.issue_date);
    try std.testing.expectEqual(Date{ .year = 2024, .month = 6, .day = 30 }, inv.due_date.?);
    try std.testing.expectEqualStrings("EUR", inv.currency.text);
    try std.testing.expectEqualStrings("DE", inv.seller.country.?.text);
    try std.testing.expect(inv.buyer.vat_id == null);
    try std.testing.expectEqualStrings("C62", inv.lines[2].unit.text);

    try std.testing.expectEqual(@as(Cents, 100000), inv.lines[0].net);
    try std.testing.expectEqual(@as(Cents, 1550), inv.lines[2].net);
    try std.testing.expectEqual(@as(usize, 2), inv.totals.groups.len);
    try std.testing.expectEqual(@as(Cents, 151550), inv.totals.line_total);
    try std.testing.expectEqual(@as(Cents, 28609), inv.totals.tax_total);
    try std.testing.expectEqual(@as(Cents, 180159), inv.totals.grand_total);
}

test "empty optional fields become null and codes are uppercased" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const inv = try parseJson(arena.allocator(),
        \\{ "invoiceNumber": " 7 ", "issueDate": "2024-02-29", "dueDate": "", "currency": "usd", "note": "  ",
        \\  "seller": {"name":"S", "country": "de"}, "buyer": {"name":"B"},
        \\  "items": [{"description":"x","quantity":1,"unit":"hur","unitPrice":1,"taxRate":0}] }
    , null);
    try std.testing.expectEqualStrings("7", inv.number);
    try std.testing.expect(inv.due_date == null);
    try std.testing.expect(inv.note == null);
    try std.testing.expectEqualStrings("USD", inv.currency.text);
    try std.testing.expectEqualStrings("DE", inv.seller.country.?.text);
    try std.testing.expectEqualStrings("HUR", inv.lines[0].unit.text);
    try std.testing.expectEqualStrings("Z", vatCategory(inv.lines[0].rate));
}

test "parse rejects missing required fields" {
    try expectParseError(error.InvalidJson, "{");
    try expectParseError(error.MissingInvoiceNumber,
        \\{ "issueDate": "2024-01-01", "seller": {"name":"a"}, "buyer": {"name":"b"}, "items": [{"description":"x","quantity":1,"unitPrice":1,"taxRate":0}] }
    );
    try expectParseError(error.MissingIssueDate,
        \\{ "invoiceNumber": "1", "seller": {"name":"a"}, "buyer": {"name":"b"}, "items": [{"description":"x","quantity":1,"unitPrice":1,"taxRate":0}] }
    );
    try expectParseError(error.MissingSellerName,
        \\{ "invoiceNumber": "1", "issueDate": "2024-01-01", "seller": {"name":" "}, "buyer": {"name":"b"}, "items": [{"description":"x","quantity":1,"unitPrice":1,"taxRate":0}] }
    );
    try expectParseError(error.NoItems,
        \\{ "invoiceNumber": "1", "issueDate": "2024-01-01", "seller": {"name":"a"}, "buyer": {"name":"b"}, "items": [] }
    );
    try expectParseError(error.MissingItemDescription, withItem(
        \\{"quantity":1,"unitPrice":1,"taxRate":0}
    ));
}

test "parse rejects line items with missing numbers" {
    try expectParseError(error.MissingQuantity, withItem(
        \\{"description":"x","unitPrice":1,"taxRate":19}
    ));
    try expectParseError(error.MissingQuantity, withItem(
        \\{"description":"x","quantity":null,"unitPrice":1,"taxRate":19}
    ));
    try expectParseError(error.MissingUnitPrice, withItem(
        \\{"description":"x","quantity":1,"taxRate":19}
    ));
    try expectParseError(error.MissingUnitPrice, withItem(
        \\{"description":"x","quantity":1,"unitPrice":null,"taxRate":19}
    ));
    try expectParseError(error.MissingTaxRate, withItem(
        \\{"description":"x","quantity":1,"unitPrice":1}
    ));
    try expectParseError(error.MissingTaxRate, withItem(
        \\{"description":"x","quantity":1,"unitPrice":1,"taxRate":null}
    ));
}

test "parse rejects malformed dates and codes" {
    try expectParseError(error.InvalidIssueDate,
        \\{ "invoiceNumber": "1", "issueDate": "1.6.124", "seller": {"name":"a"}, "buyer": {"name":"b"}, "items": [{"description":"x","quantity":1,"unitPrice":1,"taxRate":0}] }
    );
    try expectParseError(error.InvalidIssueDate,
        \\{ "invoiceNumber": "1", "issueDate": "2023-02-29", "seller": {"name":"a"}, "buyer": {"name":"b"}, "items": [{"description":"x","quantity":1,"unitPrice":1,"taxRate":0}] }
    );
    try expectParseError(error.InvalidDueDate,
        \\{ "invoiceNumber": "1", "issueDate": "2024-01-01", "dueDate": "soon", "seller": {"name":"a"}, "buyer": {"name":"b"}, "items": [{"description":"x","quantity":1,"unitPrice":1,"taxRate":0}] }
    );
    try expectParseError(error.InvalidCurrency,
        \\{ "invoiceNumber": "1", "issueDate": "2024-01-01", "currency": "EURO", "seller": {"name":"a"}, "buyer": {"name":"b"}, "items": [{"description":"x","quantity":1,"unitPrice":1,"taxRate":0}] }
    );
    try expectParseError(error.InvalidSellerCountry,
        \\{ "invoiceNumber": "1", "issueDate": "2024-01-01", "seller": {"name":"a", "country":"Germany"}, "buyer": {"name":"b"}, "items": [{"description":"x","quantity":1,"unitPrice":1,"taxRate":0}] }
    );
    try expectParseError(error.InvalidBuyerCountry,
        \\{ "invoiceNumber": "1", "issueDate": "2024-01-01", "seller": {"name":"a"}, "buyer": {"name":"b", "country":"D"}, "items": [{"description":"x","quantity":1,"unitPrice":1,"taxRate":0}] }
    );
    try expectParseError(error.InvalidUnit, withItem(
        \\{"description":"x","quantity":1,"unit":"piece","unitPrice":1,"taxRate":0}
    ));
}

test "parse rejects out-of-range numbers instead of overflowing" {
    try expectParseError(error.InvalidUnitPrice, withItem(
        \\{"description":"x","quantity":1,"unitPrice":1e300,"taxRate":19}
    ));
    try expectParseError(error.InvalidUnitPrice, withItem(
        \\{"description":"x","quantity":1,"unitPrice":-5,"taxRate":19}
    ));
    try expectParseError(error.InvalidQuantity, withItem(
        \\{"description":"x","quantity":1e300,"unitPrice":1,"taxRate":19}
    ));
    try expectParseError(error.InvalidTaxRate, withItem(
        \\{"description":"x","quantity":1,"unitPrice":1,"taxRate":150}
    ));
    try expectParseError(error.InvalidTaxRate, withItem(
        \\{"description":"x","quantity":1,"unitPrice":1,"taxRate":-1}
    ));
    try expectParseError(error.AmountTooLarge, withItem(
        \\{"description":"x","quantity":1e9,"unitPrice":1e9,"taxRate":19}
    ));
}

test "Date parse and format" {
    try std.testing.expect(Date.parseIso8601("2024-13-01") == null);
    try std.testing.expect(Date.parseIso8601("2024-04-31") == null);
    try std.testing.expect(Date.parseIso8601("2024-4-01") == null);
    try std.testing.expect(Date.parseIso8601("1900-02-29") == null);
    try std.testing.expect(Date.parseIso8601("2000-02-29") != null);

    const d = Date.parseIso8601("2024-06-01").?;
    var b8: [8]u8 = undefined;
    var b10: [10]u8 = undefined;
    try std.testing.expectEqualStrings("20240601", d.yyyymmdd(&b8));
    try std.testing.expectEqualStrings("2024-06-01", d.iso8601(&b10));
}

test "fixed2 formatting" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("1190.50", try fixed2(a, 119050));
    try std.testing.expectEqualStrings("0.09", try fixed2(a, 9));
    try std.testing.expectEqualStrings("-19.00", try fixed2(a, -1900));
}

test "divRound rounds half away from zero" {
    try std.testing.expectEqual(@as(i128, 2), divRoundHalfAwayFromZero(150, 100));
    try std.testing.expectEqual(@as(i128, -2), divRoundHalfAwayFromZero(-150, 100));
    try std.testing.expectEqual(@as(i128, 1), divRoundHalfAwayFromZero(149, 100));
}

test "diagnostic names the failing item" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: Diagnostic = .{};
    try std.testing.expectError(error.InvalidUnitPrice, parseJson(arena.allocator(),
        \\{ "invoiceNumber": "1", "issueDate": "2024-01-01", "seller": {"name":"S"}, "buyer": {"name":"B"}, "items": [
        \\  {"description":"ok","quantity":1,"unitPrice":1,"taxRate":0},
        \\  {"description":"bad","quantity":1,"unitPrice":-1,"taxRate":0}
        \\] }
    , &diag));
    try std.testing.expectEqual(@as(?usize, 1), diag.item);
}

test "draft round-trips through JSON" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const draft = try decodeJson(a, example_json);
    const again = try decodeJson(a, try encodeJson(a, draft));
    const inv = try parse(a, again, null);
    try std.testing.expectEqual(@as(Cents, 180159), inv.totals.grand_total);
}

test "check lists every problem, with the item it belongs to" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const problems = try check(a, try decodeJson(a,
        \\{ "issueDate": "2024-13-01", "seller": {"country":"Germany"}, "buyer": {"name":"B"}, "items": [
        \\  {"description":"ok","quantity":1,"unitPrice":1,"taxRate":0},
        \\  {"unit":"piece","quantity":1,"taxRate":200}
        \\] }
    ));
    const expected = [_]Problem{
        .{ .err = error.MissingInvoiceNumber },
        .{ .err = error.InvalidIssueDate },
        .{ .err = error.MissingSellerName },
        .{ .err = error.InvalidSellerCountry },
        .{ .err = error.MissingItemDescription, .item = 1 },
        .{ .err = error.InvalidUnit, .item = 1 },
        .{ .err = error.MissingUnitPrice, .item = 1 },
        .{ .err = error.InvalidTaxRate, .item = 1 },
    };
    try std.testing.expectEqualSlices(Problem, &expected, problems);
    try std.testing.expectEqual(@as(usize, 0), (try check(a, try decodeJson(a, example_json))).len);
    try std.testing.expectEqualSlices(Problem, &.{.{ .err = error.NoItems }}, try check(a, .{
        .invoiceNumber = "1",
        .issueDate = "2024-01-01",
        .seller = .{ .name = "S" },
        .buyer = .{ .name = "B" },
    }));
}

test "amounts of an incomplete draft" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqual(@as(Cents, 1004), try itemNet(.{ .quantity = 2, .unitPrice = 5.02 }));
    try std.testing.expectError(error.MissingUnitPrice, itemNet(.{ .quantity = 2 }));
    try std.testing.expectError(error.InvalidUnitPrice, itemNet(.{ .quantity = 2, .unitPrice = -1 }));

    const draft = try decodeJson(a, example_json);
    try std.testing.expectEqualDeep((try parse(a, draft, null)).totals, try itemTotals(a, draft.items));

    const t = try itemTotals(a, &.{
        .{ .quantity = 10, .unitPrice = 100, .taxRate = 19 },
        .{ .quantity = 1, .unitPrice = 50 },
        .{ .quantity = 1, .unitPrice = 15.5, .taxRate = 7 },
    });
    try std.testing.expectEqual(@as(Cents, 106550), t.line_total);
    try std.testing.expectEqual(@as(Cents, 19109), t.tax_total);
    try std.testing.expectEqual(@as(Cents, 125659), t.grand_total);
    try std.testing.expectEqual(@as(usize, 2), t.groups.len);
}

test "parseItem parses one line on its own" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const line = try parseItem(arena.allocator(), .{ .description = "x", .quantity = 3, .unitPrice = 1.5, .taxRate = 19 });
    try std.testing.expectEqual(@as(Cents, 450), line.net);
    try std.testing.expectError(error.MissingQuantity, parseItem(arena.allocator(), .{ .description = "x", .unitPrice = 1, .taxRate = 0 }));
}

test "dates as people type them" {
    const d: Date = .{ .year = 2024, .month = 6, .day = 1 };
    try std.testing.expectEqual(d, Date.parseInput("2024-06-01").?);
    try std.testing.expectEqual(d, Date.parseInput("01.06.2024").?);
    try std.testing.expectEqual(d, Date.parseInput("1.6.2024").?);
    try std.testing.expectEqual(d, Date.parseInput("1.6.24").?);
    for ([_][]const u8{ "1.6.", "1.6", "31.6.2024", "29.2.23", "1.6.2024.", "1..2024", "001.6.2024", "a.6.2024", "1.6.202" }) |bad| {
        try std.testing.expect(Date.parseInput(bad) == null);
    }
    var buf: [10]u8 = undefined;
    try std.testing.expectEqualStrings("01.06.2024", d.ddmmyyyy(&buf));
}

test "date arithmetic" {
    const d: Date = .{ .year = 2026, .month = 12, .day = 5 };
    try std.testing.expectEqual(@as(i32, 0), (Date{ .year = 1970, .month = 1, .day = 1 }).toEpochDays());
    try std.testing.expectEqual(Date{ .year = 2027, .month = 1, .day = 4 }, d.addDays(30).?);
    try std.testing.expectEqual(@as(u3, 5), d.weekday());
    try std.testing.expectEqual(Date{ .year = 2027, .month = 1, .day = 4 }, resolveDueDate("2026-12-05", "+30").?);
    try std.testing.expect(resolveDueDate("x", "+30") == null);
    try std.testing.expect(resolveDueDate("2026-12-05", "") == null);
    try std.testing.expectEqual(Date{ .year = 2024, .month = 2, .day = 29 }, (Date{ .year = 2024, .month = 3, .day = 1 }).addDays(-1).?);
    try std.testing.expect((Date{ .year = 9999, .month = 12, .day = 31 }).addDays(1) == null);
    try std.testing.expect(d.addDays(std.math.maxInt(i32)) == null);
    try std.testing.expect(d.addDays(std.math.minInt(i32)) == null);
    var day: i32 = -400_000;
    while (day < 3_000_000) : (day += 997) {
        const x = Date.fromEpochDays(day) orelse continue;
        try std.testing.expectEqual(day, x.toEpochDays());
    }
}

test "due date relative to the issue date" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const inv = try parseJson(arena.allocator(),
        \\{ "invoiceNumber": "1", "issueDate": "5.12.2026", "dueDate": "+30", "seller": {"name":"S"}, "buyer": {"name":"B"},
        \\  "items": [{"description":"x","quantity":1,"unitPrice":1,"taxRate":0}] }
    , null);
    try std.testing.expectEqual(Date{ .year = 2026, .month = 12, .day = 5 }, inv.issue_date);
    try std.testing.expectEqual(Date{ .year = 2027, .month = 1, .day = 4 }, inv.due_date.?);
    for ([_][]const u8{ "+", "+x", "+-3", "+3651", "+ 3" }) |bad| {
        var buf: [256]u8 = undefined;
        try expectParseError(error.InvalidDueDate, try std.fmt.bufPrint(&buf,
            \\{{ "invoiceNumber": "1", "issueDate": "2024-01-01", "dueDate": "{s}", "seller": {{"name":"S"}}, "buyer": {{"name":"B"}}, "items": [{{"description":"x","quantity":1,"unitPrice":1,"taxRate":0}}] }}
        , .{bad}));
    }
    // An invalid issue date is reported once, not again for the due date.
    const problems = try check(arena.allocator(), .{ .invoiceNumber = "1", .issueDate = "x", .dueDate = "+14", .seller = .{ .name = "S" }, .buyer = .{ .name = "B" }, .items = &.{.{ .description = "x", .quantity = 1, .unitPrice = 1, .taxRate = 0 }} });
    try std.testing.expectEqualSlices(Problem, &.{.{ .err = error.InvalidIssueDate }}, problems);
}

test "billing period, order and contract reference" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const inv = try parseJson(arena.allocator(),
        \\{ "invoiceNumber": "1", "issueDate": "2026-04-01", "orderReference": " PO-4711 ", "contractReference": "V-2025-12",
        \\  "billingPeriodStart": "1.3.2026", "billingPeriodEnd": "2026-03-31", "seller": {"name":"S"}, "buyer": {"name":"B"},
        \\  "items": [
        \\    {"description":"Hosting","quantity":3,"unitPrice":50,"taxRate":19,"periodStart":"01.01.2026","periodEnd":"31.03.2026"},
        \\    {"description":"Setup","quantity":1,"unitPrice":100,"taxRate":19,"periodStart":"15.01.2026"},
        \\    {"description":"Support","quantity":1,"unitPrice":10,"taxRate":19,"periodEnd":"31.01.2026"},
        \\    {"description":"Domain","quantity":1,"unitPrice":5,"taxRate":19,"periodStart":"1.2.2026","periodEnd":"1.2.2026"}
        \\  ] }
    , null);
    try std.testing.expectEqualStrings("PO-4711", inv.order_reference.?);
    try std.testing.expectEqualStrings("V-2025-12", inv.contract_reference.?);
    const march: Period = .{ .between = .{ .start = .{ .year = 2026, .month = 3, .day = 1 }, .end = .{ .year = 2026, .month = 3, .day = 31 } } };
    try std.testing.expectEqual(march, inv.period.?);
    try std.testing.expectEqual(Date{ .year = 2026, .month = 1, .day = 1 }, inv.lines[0].period.?.start().?);
    try std.testing.expectEqual(Period{ .from = .{ .year = 2026, .month = 1, .day = 15 } }, inv.lines[1].period.?);
    try std.testing.expectEqual(Period{ .until = .{ .year = 2026, .month = 1, .day = 31 } }, inv.lines[2].period.?);
    try std.testing.expect(inv.lines[2].period.?.start() == null);
    const single_day = inv.lines[3].period.?;
    try std.testing.expectEqual(single_day.start(), single_day.end());

    const plain = try parseJson(arena.allocator(), example_json, null);
    try std.testing.expect(plain.period == null and plain.order_reference == null and plain.contract_reference == null);
    try std.testing.expect(plain.lines[0].period == null);
}

test "billing period problems" {
    try expectParseError(error.InvalidPeriodStart,
        \\{ "invoiceNumber": "1", "issueDate": "2024-01-01", "billingPeriodStart": "31.2.2024", "seller": {"name":"S"}, "buyer": {"name":"B"}, "items": [{"description":"x","quantity":1,"unitPrice":1,"taxRate":0}] }
    );
    try expectParseError(error.PeriodEndBeforeStart,
        \\{ "invoiceNumber": "1", "issueDate": "2024-01-01", "billingPeriodStart": "2024-02-01", "billingPeriodEnd": "2024-01-31", "seller": {"name":"S"}, "buyer": {"name":"B"}, "items": [{"description":"x","quantity":1,"unitPrice":1,"taxRate":0}] }
    );

    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: Diagnostic = .{};
    try std.testing.expectError(error.ItemPeriodEndBeforeStart, parseJson(a, withItem(
        \\{"description":"ok","quantity":1,"unitPrice":1,"taxRate":0},
        \\{"description":"x","quantity":1,"unitPrice":1,"taxRate":0,"periodStart":"2024-02-01","periodEnd":"2024-01-01"}
    ), &diag));
    try std.testing.expectEqual(@as(?usize, 1), diag.item);
}

test "check reports both invalid period ends, and the order only of valid ones" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const problems = try check(arena.allocator(), .{
        .invoiceNumber = "1",
        .issueDate = "2024-01-01",
        .billingPeriodStart = "soon",
        .billingPeriodEnd = "later",
        .seller = .{ .name = "S" },
        .buyer = .{ .name = "B" },
        .items = &.{
            .{ .description = "x", .quantity = 1, .unitPrice = 1, .taxRate = 0, .periodStart = "1.13.2024" },
            .{ .description = "y", .quantity = 1, .unitPrice = 1, .taxRate = 0, .periodStart = "2.1.2024", .periodEnd = "1.1.2024" },
        },
    });
    const expected = [_]Problem{
        .{ .err = error.InvalidPeriodStart },
        .{ .err = error.InvalidPeriodEnd },
        .{ .err = error.InvalidItemPeriodStart, .item = 0 },
        .{ .err = error.ItemPeriodEndBeforeStart, .item = 1 },
    };
    try std.testing.expectEqualSlices(Problem, &expected, problems);
}

test "periodOf" {
    const jan1: Date = .{ .year = 2024, .month = 1, .day = 1 };
    const jan2: Date = .{ .year = 2024, .month = 1, .day = 2 };
    const err = error.PeriodEndBeforeStart;
    try std.testing.expectEqual(@as(?Period, null), try periodOf(null, null, err));
    try std.testing.expectEqual(@as(?Period, .{ .from = jan1 }), try periodOf(jan1, null, err));
    try std.testing.expectEqual(@as(?Period, .{ .until = jan2 }), try periodOf(null, jan2, err));
    try std.testing.expectEqual(@as(?Period, .{ .between = .{ .start = jan1, .end = jan2 } }), try periodOf(jan1, jan2, err));
    try std.testing.expectError(err, periodOf(jan2, jan1, err));
}
