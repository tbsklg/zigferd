const std = @import("std");
const Allocator = std.mem.Allocator;

pub fn fileName(a: Allocator, invoice_number: []const u8) Allocator.Error![]const u8 {
    const t = std.mem.trim(u8, invoice_number, " \t");
    if (t.len == 0) return "invoice";
    const out = try a.dupe(u8, t);
    for (out) |*c| c.* = switch (c.*) {
        'a'...'z', 'A'...'Z', '0'...'9', '-', '_', '.' => c.*,
        else => '_',
    };
    return out;
}

pub fn stripExtension(path: []const u8) []const u8 {
    for ([_][]const u8{ ".pdf", ".json" }) |ext| {
        if (std.mem.endsWith(u8, path, ext)) return path[0 .. path.len - ext.len];
    }
    return path;
}

pub fn draftMatches(a: Allocator, names: []const []const u8, typed: []const u8) Allocator.Error![]const []const u8 {
    const prefix = std.mem.trim(u8, typed, " \t");
    var out: std.ArrayList([]const u8) = .empty;
    for (names) |name| {
        if (name.len >= prefix.len and std.ascii.eqlIgnoreCase(name[0..prefix.len], prefix)) try out.append(a, name);
    }
    return out.items;
}

test "an invoice number becomes a safe file name" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("RE_1_2", try fileName(a, " RE 1/2 "));
    try std.testing.expectEqualStrings("RE-2026.0001", try fileName(a, "RE-2026.0001"));
    try std.testing.expectEqualStrings("invoice", try fileName(a, "  "));
}

test "the extension of a draft or PDF is dropped, other paths stay" {
    try std.testing.expectEqualStrings("out/RE-1", stripExtension("out/RE-1.pdf"));
    try std.testing.expectEqualStrings("RE-1", stripExtension("RE-1.json"));
    try std.testing.expectEqualStrings("RE-1.txt", stripExtension("RE-1.txt"));
}

test "suggested drafts start with what was typed, ignoring case" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const names = [_][]const u8{ "RE-1.json", "re-2.json", "Angebot.json" };
    try std.testing.expectEqual(@as(usize, 2), (try draftMatches(arena.allocator(), &names, "re")).len);
    try std.testing.expectEqual(@as(usize, 3), (try draftMatches(arena.allocator(), &names, "")).len);
}
