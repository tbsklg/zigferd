const std = @import("std");
const zigferd = @import("zigferd");
const catalog = zigferd.catalog;
const Draft = zigferd.Draft;
const DraftParty = zigferd.DraftParty;
const DraftItem = zigferd.DraftItem;
const Lang = zigferd.Lang;
const Allocator = std.mem.Allocator;
const date_step = @import("date_step.zig");

pub const H = enum { number, issue_date, due_date, currency, buyer_reference, order_reference, contract_reference, period_start, period_end, note };
pub const P = enum { name, street, zip, city, country, vat_id, email };
pub const I = enum { description, quantity, unit, unit_price, tax_rate, period_start, period_end };

pub fn headerField(h: H) catalog.Field {
    return switch (h) {
        .number => .invoice_number,
        .issue_date => .issue_date,
        .due_date => .due_date,
        .currency => .currency,
        .buyer_reference => .buyer_reference,
        .order_reference => .order_reference,
        .contract_reference => .contract_reference,
        .period_start => .period_start,
        .period_end => .period_end,
        .note => .note,
    };
}

pub const Role = enum { seller, buyer };

pub fn partyField(role: Role, f: P) catalog.Field {
    return switch (role) {
        .seller => switch (f) {
            .name => .seller_name,
            .street => .seller_street,
            .zip => .seller_zip,
            .city => .seller_city,
            .country => .seller_country,
            .vat_id => .seller_vat_id,
            .email => .seller_email,
        },
        .buyer => switch (f) {
            .name => .buyer_name,
            .street => .buyer_street,
            .zip => .buyer_zip,
            .city => .buyer_city,
            .country => .buyer_country,
            .vat_id => .buyer_vat_id,
            .email => .buyer_email,
        },
    };
}

pub fn itemField(c: I) catalog.Field {
    return switch (c) {
        .description => .item_description,
        .quantity => .item_quantity,
        .unit => .item_unit,
        .unit_price => .item_unit_price,
        .tax_rate => .item_tax_rate,
        .period_start => .item_period_start,
        .period_end => .item_period_end,
    };
}

pub fn fieldsOf(comptime E: type, comptime toField: fn (E) catalog.Field) [std.enums.values(E).len]catalog.Field {
    var out: [std.enums.values(E).len]catalog.Field = undefined;
    for (std.enums.values(E), &out) |e, *f| f.* = toField(e);
    return out;
}

fn sellerField(f: P) catalog.Field {
    return partyField(.seller, f);
}

fn buyerField(f: P) catalog.Field {
    return partyField(.buyer, f);
}

pub const header_fields = fieldsOf(H, headerField);
pub const seller_fields = fieldsOf(P, sellerField);
pub const buyer_fields = fieldsOf(P, buyerField);
pub const item_fields = fieldsOf(I, itemField);

pub fn numberStyleOf(f: catalog.Field, lang: Lang) ?catalog.NumberStyle {
    const kind: NumberKind = switch (f) {
        .item_quantity, .item_tax_rate => .count,
        .item_unit_price => .amount,
        else => return null,
    };
    return numberStyle(kind, lang);
}

pub fn tidy(buf: *[32]u8, f: catalog.Field, typed: []const u8, lang: Lang) ?[]const u8 {
    const t = std.mem.trim(u8, typed, " \t");
    if (t.len == 0) return null;
    const tidied: []const u8 = switch (f) {
        .issue_date, .due_date, .period_start, .period_end, .item_period_start, .item_period_end => date_step.format(buf[0..10], zigferd.Date.parseInput(t) orelse return null, lang),
        .currency, .seller_country, .buyer_country, .item_unit => if (t.len <= buf.len) std.ascii.upperString(buf, t) else return null,
        .item_quantity, .item_unit_price, .item_tax_rate => blk: {
            const v = (parseNumber(t) catch return null) orelse return null;
            const h = catalog.toHundredths(v) orelse return null;
            break :blk catalog.formatHundredths(buf, h, numberStyleOf(f, lang).?);
        },
        else => return null,
    };
    if (std.mem.eql(u8, tidied, t)) return null;
    return tidied;
}

pub fn headerSlot(d: *Draft, h: H) *[]const u8 {
    return switch (h) {
        .number => &d.invoiceNumber,
        .issue_date => &d.issueDate,
        .due_date => &d.dueDate,
        .currency => &d.currency,
        .buyer_reference => &d.buyerReference,
        .order_reference => &d.orderReference,
        .contract_reference => &d.contractReference,
        .period_start => &d.billingPeriodStart,
        .period_end => &d.billingPeriodEnd,
        .note => &d.note,
    };
}

pub fn partySlot(p: *DraftParty, f: P) *[]const u8 {
    return switch (f) {
        .name => &p.name,
        .street => &p.street,
        .zip => &p.zip,
        .city => &p.city,
        .country => &p.country,
        .vat_id => &p.vatId,
        .email => &p.email,
    };
}

pub const NumberKind = enum { count, amount };

pub const ItemSlot = union(enum) {
    text: *[]const u8,
    number: struct { value: *?f64, kind: NumberKind },
};

pub fn itemSlot(item: *DraftItem, c: I) ItemSlot {
    return switch (c) {
        .description => .{ .text = &item.description },
        .unit => .{ .text = &item.unit },
        .period_start => .{ .text = &item.periodStart },
        .period_end => .{ .text = &item.periodEnd },
        .quantity => .{ .number = .{ .value = &item.quantity, .kind = .count } },
        .tax_rate => .{ .number = .{ .value = &item.taxRate, .kind = .count } },
        .unit_price => .{ .number = .{ .value = &item.unitPrice, .kind = .amount } },
    };
}

pub fn numberStyle(kind: NumberKind, lang: Lang) catalog.NumberStyle {
    const decimal_comma = switch (lang) {
        .de => true,
        .en => false,
    };
    return switch (kind) {
        .count => .{ .decimal_comma = decimal_comma, .min_decimals = 0 },
        .amount => .{ .decimal_comma = decimal_comma, .min_decimals = 2 },
    };
}

pub fn itemText(buf: *[32]u8, item: DraftItem, c: I, lang: Lang) []const u8 {
    var copy = item;
    return switch (itemSlot(&copy, c)) {
        .text => |t| t.*,
        .number => |n| formatNumber(buf, n.value.*, numberStyle(n.kind, lang)),
    };
}

fn formatNumber(buf: *[32]u8, v: ?f64, style: catalog.NumberStyle) []const u8 {
    const hundredths = catalog.toHundredths(v orelse return "") orelse return "";
    return catalog.formatHundredths(buf, hundredths, style);
}

pub fn setItemText(item: *DraftItem, c: I, text: []const u8) error{NotANumber}!void {
    switch (itemSlot(item, c)) {
        .text => |t| t.* = text,
        .number => |n| n.value.* = try parseNumber(text),
    }
}

pub const n_header = std.enums.values(H).len;
pub const n_party = std.enums.values(P).len;
pub const n_item = std.enums.values(I).len;

pub const PartyTexts = [n_party][]const u8;
pub const ItemTexts = [n_item][]const u8;

pub const FormTexts = struct {
    header: [n_header][]const u8,
    seller: PartyTexts,
    buyer: PartyTexts,
    items: []const ItemTexts,
};

const empty_item: ItemTexts = @splat("");

pub fn fromDraft(a: Allocator, d: Draft, lang: Lang) Allocator.Error!FormTexts {
    var copy = d;
    var header: [n_header][]const u8 = undefined;
    for (std.enums.values(H), &header) |h, *t| t.* = headerSlot(&copy, h).*;
    const items = try a.alloc(ItemTexts, @max(d.items.len, 1));
    items[0] = empty_item;
    for (d.items, items[0..d.items.len]) |item, *row| {
        for (std.enums.values(I), row) |c, *t| {
            var buf: [32]u8 = undefined;
            t.* = try a.dupe(u8, itemText(&buf, item, c, lang));
        }
    }
    return .{ .header = header, .seller = partyTexts(d.seller), .buyer = partyTexts(d.buyer), .items = items };
}

pub fn partyTexts(p: DraftParty) PartyTexts {
    var copy = p;
    var out: PartyTexts = undefined;
    for (std.enums.values(P), &out) |f, *t| t.* = partySlot(&copy, f).*;
    return out;
}

pub const NotANumber = struct { item: usize, column: I };

pub const Parsed = struct {
    draft: Draft,
    not_numbers: []const NotANumber,
};

pub fn toDraft(a: Allocator, t: FormTexts) Allocator.Error!Parsed {
    var not_numbers: std.ArrayList(NotANumber) = .empty;
    const items = try a.alloc(DraftItem, t.items.len);
    for (t.items, items, 0..) |row, *item, i| {
        item.* = .{};
        for (std.enums.values(I), row) |c, s| {
            setItemText(item, c, s) catch try not_numbers.append(a, .{ .item = i, .column = c });
        }
    }
    var d: Draft = .{ .seller = toParty(t.seller), .buyer = toParty(t.buyer), .items = items };
    for (std.enums.values(H), t.header) |h, s| headerSlot(&d, h).* = s;
    return .{ .draft = d, .not_numbers = not_numbers.items };
}

fn toParty(t: PartyTexts) DraftParty {
    var p: DraftParty = .{};
    for (std.enums.values(P), t) |f, s| partySlot(&p, f).* = s;
    return p;
}

pub fn parseNumber(s: []const u8) error{NotANumber}!?f64 {
    const t = std.mem.trim(u8, s, " \t");
    if (t.len == 0) return null;
    var buf: [64]u8 = undefined;
    if (t.len > buf.len) return error.NotANumber;
    for (t, buf[0..t.len]) |c, *o| o.* = if (c == ',') '.' else c;
    const v = std.fmt.parseFloat(f64, buf[0..t.len]) catch return error.NotANumber;
    if (!std.math.isFinite(v)) return error.NotANumber;
    return v;
}

test "header, party and item texts round-trip through the slots" {
    var d: Draft = .{
        .invoiceNumber = "RE-1",
        .orderReference = "PO-4711",
        .contractReference = "V-12",
        .billingPeriodStart = "01.03.2026",
        .billingPeriodEnd = "31.03.2026",
        .note = "n",
        .seller = .{ .name = "S", .vatId = "DE1" },
    };
    var copy: Draft = .{};
    for (std.enums.values(H)) |h| headerSlot(&copy, h).* = headerSlot(&d, h).*;
    for (std.enums.values(P)) |f| partySlot(&copy.seller, f).* = partySlot(&d.seller, f).*;
    try std.testing.expectEqualDeep(d, copy);

    const item: DraftItem = .{ .description = "Hosting", .quantity = 1.5, .unit = "MON", .unitPrice = 100.5, .taxRate = 19, .periodStart = "1.1.2026" };
    for ([_]Lang{ .de, .en }) |lang| {
        var back: DraftItem = .{};
        for (std.enums.values(I)) |c| {
            var buf: [32]u8 = undefined;
            try setItemText(&back, c, itemText(&buf, item, c, lang));
        }
        try std.testing.expectEqualDeep(item, back);
    }
}

test "a whole draft survives the way into the form texts and back" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const original = try zigferd.decodeJson(a, zigferd.example_json);
    for ([_]Lang{ .de, .en }) |lang| {
        const back = try toDraft(a, try fromDraft(a, original, lang));
        try std.testing.expectEqual(@as(usize, 0), back.not_numbers.len);
        try std.testing.expectEqualDeep(original.seller, back.draft.seller);
        try std.testing.expectEqualStrings(original.buyerReference, back.draft.buyerReference);
        try std.testing.expectEqualDeep(original.items[2], back.draft.items[2]);
        try std.testing.expectEqual(original.items.len, back.draft.items.len);
    }
}

test "a draft without items gets one empty row" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const t = try fromDraft(arena.allocator(), .{}, .de);
    try std.testing.expectEqual(@as(usize, 1), t.items.len);
    try std.testing.expectEqualStrings("", t.items[0][@backingInt(I.description)]);
}

test "text in a number field is reported with its row and column" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var row: ItemTexts = @splat("");
    row[@backingInt(I.quantity)] = "zehn";
    const parsed = try toDraft(a, .{ .header = @splat(""), .seller = @splat(""), .buyer = @splat(""), .items = &.{ empty_item, row } });
    try std.testing.expectEqualSlices(NotANumber, &.{.{ .item = 1, .column = .quantity }}, parsed.not_numbers);
    try std.testing.expectEqual(@as(?f64, null), parsed.draft.items[1].quantity);
}

test "leaving a field tidies dates, codes and numbers, and leaves other text alone" {
    var buf: [32]u8 = undefined;
    try std.testing.expectEqualStrings("01.06.2024", tidy(&buf, .issue_date, "1.6.24", .de).?);
    try std.testing.expectEqualStrings("2024-06-01", tidy(&buf, .item_period_end, "1.6.2024", .en).?);
    try std.testing.expectEqualStrings("HUR", tidy(&buf, .item_unit, "hur", .de).?);
    try std.testing.expectEqualStrings("100,50", tidy(&buf, .item_unit_price, "100.5", .de).?);
    try std.testing.expectEqual(@as(?[]const u8, null), tidy(&buf, .item_tax_rate, "19", .de));
    try std.testing.expectEqual(@as(?[]const u8, null), tidy(&buf, .issue_date, "soon", .de));
    try std.testing.expectEqual(@as(?[]const u8, null), tidy(&buf, .note, "anything", .de));
    try std.testing.expectEqual(@as(?[]const u8, null), tidy(&buf, .currency, "  ", .de));
}

test "numbers are shown in the form's language" {
    var buf: [32]u8 = undefined;
    const item: DraftItem = .{ .quantity = 1.5, .unitPrice = 100.5, .taxRate = 19 };
    try std.testing.expectEqualStrings("100,50", itemText(&buf, item, .unit_price, .de));
    try std.testing.expectEqualStrings("1.5", itemText(&buf, item, .quantity, .en));
    try std.testing.expectEqualStrings("19", itemText(&buf, item, .tax_rate, .de));
    try std.testing.expectEqualStrings("", itemText(&buf, .{}, .quantity, .de));
}

test "a number field accepts a decimal comma and rejects text" {
    try std.testing.expectEqual(@as(?f64, 100.5), try parseNumber(" 100,5 "));
    try std.testing.expectEqual(@as(?f64, null), try parseNumber(""));
    try std.testing.expectError(error.NotANumber, parseNumber("zehn"));
    try std.testing.expectError(error.NotANumber, parseNumber("inf"));
}
