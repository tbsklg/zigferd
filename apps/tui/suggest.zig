const std = @import("std");
const zigferd = @import("zigferd");
const catalog = zigferd.catalog;
const text = @import("text.zig");
const date_step = @import("date_step.zig");
const layout = @import("layout.zig");
const Allocator = std.mem.Allocator;
const Date = zigferd.Date;
const Lang = zigferd.Lang;

pub const Context = struct {
    lang: Lang,
    today: ?Date,
    last_invoice_number: []const u8,
    issue_date: []const u8,
    due_date: []const u8,
};

pub const Suggestion = union(enum) {
    text: []const u8,
    customer,
    today_unknown,
    no_choices,
};

pub fn suggest(a: Allocator, field: catalog.Field, current: []const u8, ctx: Context) Allocator.Error!Suggestion {
    return switch (field) {
        .invoice_number => .{ .text = try zigferd.nextInvoiceNumber(a, ctx.last_invoice_number, if (ctx.today) |d| d.year else 2000) },
        .issue_date => {
            const today = ctx.today orelse return .today_unknown;
            var buf: [10]u8 = undefined;
            return .{ .text = try a.dupe(u8, date_step.format(&buf, today, ctx.lang)) };
        },
        .due_date => .{ .text = cycle(current, &.{ "+14", "+30", "+7", "" }) },
        .currency => .{ .text = "EUR" },
        .seller_country, .buyer_country => .{ .text = "DE" },
        .note => .{ .text = cycle(current, try paymentTexts(a, ctx)) },
        .item_unit => .{ .text = cycle(current, &unit_codes) },
        .item_tax_rate => .{ .text = cycle(current, &catalog.vat_rates) },
        .buyer_name => .customer,
        else => .no_choices,
    };
}

const unit_codes = blk: {
    var codes: [catalog.units.len][]const u8 = undefined;
    for (catalog.units, &codes) |u, *c| c.* = u.code;
    break :blk codes;
};

pub fn cycle(current: []const u8, choices: []const []const u8) []const u8 {
    for (choices, 0..) |c, i| {
        if (std.ascii.eqlIgnoreCase(c, current)) return choices[(i + 1) % choices.len];
    }
    return choices[0];
}

pub fn paymentTexts(a: Allocator, ctx: Context) Allocator.Error![]const []const u8 {
    const due = std.mem.trim(u8, ctx.due_date, " \t");
    var out: std.ArrayList([]const u8) = .empty;
    if (due.len > 1 and due[0] == '+') {
        if (std.fmt.parseUnsigned(u16, due[1..], 10)) |days| {
            try out.append(a, try text.print(a, ctx.lang, text.payment_within, .{days}));
        } else |_| {}
    }
    if (zigferd.resolveDueDate(ctx.issue_date, due)) |d| {
        var buf: [10]u8 = undefined;
        try out.append(a, try text.print(a, ctx.lang, text.payment_until, .{date_step.format(&buf, d, ctx.lang)}));
    }
    for ([_]u16{ 14, 30 }) |days| try out.append(a, try text.print(a, ctx.lang, text.payment_within, .{days}));
    return out.items;
}

pub const CustomerCycle = struct { pos: layout.Pos, index: usize };

pub const Prefix = enum { take_current, keep };

pub const CustomerStep = struct { index: usize, prefix: Prefix };

pub fn customerStep(previous: ?CustomerCycle, pos: layout.Pos) CustomerStep {
    if (previous) |c| if (std.meta.eql(c.pos, pos)) return .{ .index = c.index + 1, .prefix = .keep };
    return .{ .index = 0, .prefix = .take_current };
}

const test_ctx: Context = .{
    .lang = .de,
    .today = .{ .year = 2026, .month = 12, .day = 5 },
    .last_invoice_number = "RE-2026-0041",
    .issue_date = "05.12.2026",
    .due_date = "+30",
};

test "each field suggests its own values" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("05.12.2026", (try suggest(a, .issue_date, "", test_ctx)).text);
    try std.testing.expectEqualStrings("+30", (try suggest(a, .due_date, "+14", test_ctx)).text);
    try std.testing.expectEqualStrings("EUR", (try suggest(a, .currency, "", test_ctx)).text);
    try std.testing.expectEqualStrings("7", (try suggest(a, .item_tax_rate, "19", test_ctx)).text);
    try std.testing.expectEqual(Suggestion.customer, try suggest(a, .buyer_name, "Ku", test_ctx));
    try std.testing.expectEqual(Suggestion.no_choices, try suggest(a, .seller_street, "", test_ctx));
    var no_clock = test_ctx;
    no_clock.today = null;
    try std.testing.expectEqual(Suggestion.today_unknown, try suggest(a, .issue_date, "", no_clock));
}

test "cycling goes round and starts at the first entry for unknown text" {
    const choices = [_][]const u8{ "a", "b", "c" };
    try std.testing.expectEqualStrings("b", cycle("A", &choices));
    try std.testing.expectEqualStrings("a", cycle("c", &choices));
    try std.testing.expectEqualStrings("a", cycle("x", &choices));
}

test "payment texts follow the due date" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const texts = try paymentTexts(arena.allocator(), test_ctx);
    try std.testing.expectEqualStrings("Zahlbar innerhalb von 30 Tagen ohne Abzug.", texts[0]);
    try std.testing.expectEqualStrings("Zahlbar bis 04.01.2027 ohne Abzug.", texts[1]);
    try std.testing.expectEqual(@as(usize, 4), texts.len);
}

test "repeated Ctrl-Space on the same field steps to the next customer" {
    const here: layout.Pos = .{ .row = 17 };
    try std.testing.expectEqual(CustomerStep{ .index = 0, .prefix = .take_current }, customerStep(null, here));
    try std.testing.expectEqual(CustomerStep{ .index = 3, .prefix = .keep }, customerStep(.{ .pos = here, .index = 2 }, here));
    try std.testing.expectEqual(CustomerStep{ .index = 0, .prefix = .take_current }, customerStep(.{ .pos = .{ .row = 3 }, .index = 2 }, here));
}
