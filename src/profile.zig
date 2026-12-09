//! Master data a front end keeps between invoices: the seller, known
//! customers and the last invoice number. Only the format and the rules
//! live here; storing it is up to the front end.
const std = @import("std");
const ziggy = @import("ziggy");
const model = @import("model.zig");
const Allocator = std.mem.Allocator;
const DraftParty = model.DraftParty;

/// Untrusted like a `Draft`: it is only used to prefill form fields.
pub const Profile = struct {
    seller: DraftParty = .{},
    currency: []const u8 = "",
    lastInvoiceNumber: []const u8 = "",
    customers: []const DraftParty = &.{},
};

/// Unknown fields are rejected: the profile is only written by us, so one
/// is a typo in a hand edit.
pub fn decodeProfile(a: Allocator, src: []const u8) model.ParseError!Profile {
    var meta: ziggy.Deserializer.Meta = .init;
    return ziggy.deserializeLeaky(Profile, a, try a.dupeSentinel(u8, src, 0), &meta, .{
        .copy_strings = .always,
    }) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidZiggy,
    };
}

pub fn encodeProfile(a: Allocator, p: Profile) Allocator.Error![]u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    // Allocating writers fail only when out of memory.
    ziggy.serialize(p, .{}, &out.writer) catch return error.OutOfMemory;
    out.writer.writeByte('\n') catch return error.OutOfMemory;
    return out.toOwnedSlice();
}

/// The customer list with `buyer` first: an existing entry with the same
/// name is replaced, so the list stays free of duplicates.
pub fn rememberCustomer(a: Allocator, customers: []const DraftParty, buyer: DraftParty) Allocator.Error![]const DraftParty {
    const name = trim(buyer.name);
    if (name.len == 0) return customers;
    var out: std.ArrayList(DraftParty) = try .initCapacity(a, customers.len + 1);
    out.appendAssumeCapacity(buyer);
    for (customers) |c| {
        if (!std.ascii.eqlIgnoreCase(trim(c.name), name)) out.appendAssumeCapacity(c);
    }
    return out.items;
}

/// Customers whose name starts with `prefix` (case-insensitive), in list order.
pub fn findCustomers(a: Allocator, customers: []const DraftParty, prefix: []const u8) Allocator.Error![]const DraftParty {
    var out: std.ArrayList(DraftParty) = .empty;
    const p = trim(prefix);
    for (customers) |c| {
        const n = trim(c.name);
        if (n.len >= p.len and std.ascii.eqlIgnoreCase(n[0..p.len], p)) try out.append(a, c);
    }
    return out.items;
}

/// The number after `last`, for consecutive numbering (§14 Abs. 4 Nr. 4
/// UStG): the last run of digits is incremented, keeping its width
/// (`RE-2026-0042` → `RE-2026-0043`). A four-digit year in `last` that is not
/// `year` starts the count again (`RE-2025-0042` → `RE-2026-0001`). Without a
/// last number, `RE-<year>-0001`.
pub fn nextInvoiceNumber(a: Allocator, last: []const u8, year: u16) Allocator.Error![]u8 {
    const t = trim(last);
    const counter = lastDigitRun(t) orelse {
        if (t.len == 0) return std.fmt.allocPrint(a, "RE-{d}-0001", .{year});
        return std.fmt.allocPrint(a, "{s}-1", .{t});
    };
    var out = try a.dupe(u8, t);

    if (yearRun(t[0..counter.start])) |y| {
        if (y.value != year) {
            _ = std.fmt.bufPrint(out[y.start..][0..4], "{d:0>4}", .{year}) catch unreachable;
            @memset(out[counter.start..counter.end], '0');
            out[counter.end - 1] = '1';
            return out;
        }
    }

    var i = counter.end;
    while (i > counter.start) {
        i -= 1;
        if (out[i] != '9') {
            out[i] += 1;
            return out;
        }
        out[i] = '0';
    }
    // All nines: one more digit, 999 → 1000.
    return std.mem.concat(a, u8, &.{ out[0..counter.start], "1", out[counter.start..] });
}

const Run = struct { start: usize, end: usize };

fn lastDigitRun(s: []const u8) ?Run {
    var end = s.len;
    while (end > 0 and !std.ascii.isDigit(s[end - 1])) end -= 1;
    if (end == 0) return null;
    var start = end;
    while (start > 0 and std.ascii.isDigit(s[start - 1])) start -= 1;
    return .{ .start = start, .end = end };
}

/// The last run of exactly four digits that looks like a year.
fn yearRun(s: []const u8) ?struct { start: usize, value: u16 } {
    var rest = s;
    while (lastDigitRun(rest)) |r| {
        if (r.end - r.start == 4) {
            const v = std.fmt.parseUnsigned(u16, rest[r.start..r.end], 10) catch unreachable;
            if (v >= 2000 and v <= 2099) return .{ .start = r.start, .value = v };
        }
        rest = rest[0..r.start];
    }
    return null;
}

fn trim(s: []const u8) []const u8 {
    return std.mem.trim(u8, s, " \t\r\n");
}

test "next invoice number" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_][2][]const u8{
        .{ "RE-2026-0042", "RE-2026-0043" },
        .{ "RE-2026-0099", "RE-2026-0100" },
        .{ "RE-2025-0042", "RE-2026-0001" },
        .{ "2026-17", "2026-18" },
        .{ "17", "18" },
        .{ "R9", "R10" },
        .{ "RE-999/A", "RE-1000/A" },
        .{ "", "RE-2026-0001" },
        .{ "  ", "RE-2026-0001" },
        .{ "Rechnung", "Rechnung-1" },
        .{ "2026", "2027" },
    };
    for (cases) |c| try std.testing.expectEqualStrings(c[1], try nextInvoiceNumber(a, c[0], 2026));
}

test "customers are remembered without duplicates and found by prefix" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var list: []const DraftParty = &.{};
    list = try rememberCustomer(a, list, .{ .name = "Kunde AG", .city = "Köln" });
    list = try rememberCustomer(a, list, .{ .name = "Beta GmbH" });
    list = try rememberCustomer(a, list, .{ .name = "kunde ag ", .city = "Bonn" });
    list = try rememberCustomer(a, list, .{ .name = " " });
    try std.testing.expectEqual(@as(usize, 2), list.len);
    try std.testing.expectEqualStrings("Bonn", list[0].city);
    const found = try findCustomers(a, list, "KU");
    try std.testing.expectEqual(@as(usize, 1), found.len);
    try std.testing.expectEqual(@as(usize, 2), (try findCustomers(a, list, "")).len);
}

test "profile round-trips through ziggy" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p: Profile = .{ .seller = .{ .name = "Muster GmbH" }, .currency = "EUR", .lastInvoiceNumber = "RE-1", .customers = &.{.{ .name = "K" }} };
    const again = try decodeProfile(a, try encodeProfile(a, p));
    try std.testing.expectEqualStrings("Muster GmbH", again.seller.name);
    try std.testing.expectEqualStrings("K", again.customers[0].name);
    try std.testing.expectEqualStrings("", (try decodeProfile(a, "")).seller.name);
    try std.testing.expectError(error.InvalidZiggy, decodeProfile(a, "[]"));
    try std.testing.expectError(error.InvalidZiggy, decodeProfile(a, ".currency = \"EUR\", .colour = \"red\","));
}
