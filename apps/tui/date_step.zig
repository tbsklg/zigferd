const std = @import("std");
const zigferd = @import("zigferd");
const catalog = zigferd.catalog;
const Date = zigferd.Date;
const Lang = zigferd.Lang;
const Allocator = std.mem.Allocator;

pub const DateInput = enum { calendar_date, calendar_date_or_days_after_issue };

pub fn dateInput(f: catalog.Field) ?DateInput {
    return switch (f) {
        .due_date => .calendar_date_or_days_after_issue,
        .issue_date, .period_start, .period_end, .item_period_start, .item_period_end => .calendar_date,
        else => null,
    };
}

pub const DateStep = union(enum) {
    not_a_date,
    at_limit,
    becomes: []const u8,
};

pub fn format(buf: *[10]u8, d: Date, lang: Lang) []const u8 {
    return switch (lang) {
        .de => d.ddmmyyyy(buf),
        .en => d.iso8601(buf),
    };
}

pub fn step(a: Allocator, f: catalog.Field, text: []const u8, days: i32, lang: Lang) Allocator.Error!DateStep {
    const input = dateInput(f) orelse return .not_a_date;
    const t = std.mem.trim(u8, text, " \t");
    if (input == .calendar_date_or_days_after_issue and t.len > 1 and t[0] == '+') {
        const after = std.fmt.parseUnsigned(u16, t[1..], 10) catch return .not_a_date;
        return .{ .becomes = try std.fmt.allocPrint(a, "+{d}", .{@max(0, @as(i32, after) + days)}) };
    }
    const d = Date.parseInput(t) orelse return .not_a_date;
    const moved = d.addDays(days) orelse return .at_limit;
    var buf: [10]u8 = undefined;
    return .{ .becomes = try a.dupe(u8, format(&buf, moved, lang)) };
}

test "plus and minus move a date by a day in the field's language" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("01.01.2025", (try step(a, .issue_date, "31.12.2024", 1, .de)).becomes);
    try std.testing.expectEqualStrings("2024-12-30", (try step(a, .item_period_end, "31.12.2024", -1, .en)).becomes);
}

test "a due date in days after issue counts days, never below zero" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("+15", (try step(a, .due_date, "+14", 1, .de)).becomes);
    try std.testing.expectEqualStrings("+0", (try step(a, .due_date, "+0", -1, .de)).becomes);
    try std.testing.expectEqual(DateStep.not_a_date, try step(a, .period_start, "+14", 1, .de));
}

test "text that is no date, and fields that take no date, type the key instead" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqual(DateStep.not_a_date, try step(a, .issue_date, "soon", 1, .de));
    try std.testing.expectEqual(DateStep.not_a_date, try step(a, .note, "31.12.2024", 1, .de));
    try std.testing.expectEqual(DateStep.not_a_date, try step(a, .due_date, "+x", 1, .de));
}

test "the last representable day stays put" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectEqual(DateStep.at_limit, try step(arena.allocator(), .issue_date, "31.12.9999", 1, .de));
}
