const std = @import("std");
const layout = @import("layout.zig");
const Pos = layout.Pos;
const Sections = layout.Sections;

pub const Op = enum { add, delete, undo_delete, move_up, move_down, duplicate };

pub const Change = union(enum) {
    none,
    insert_blank: struct { at: usize, tax_rate_from: ?usize },
    remove: usize,
    restore: usize,
    swap: struct { from: usize, to: usize },
    insert_copy: struct { at: usize, of: usize },
};

pub const Plan = struct { change: Change, focus: Pos };

pub const List = struct {
    sections: Sections,
    count: usize,
    deleted_at: ?usize,
};

pub fn plan(list: List, focus: Pos, op: Op) Plan {
    const s = list.sections;
    const unchanged: Plan = .{ .change = .none, .focus = focus };
    const cell: ?layout.ItemCell = switch (s.place(focus)) {
        .item => |c| c,
        .header, .seller, .buyer => null,
    };
    const column = if (cell) |c| c.column else 0;
    return switch (op) {
        .add => {
            const at = if (cell) |c| c.index + 1 else list.count;
            return .{
                .change = .{ .insert_blank = .{ .at = at, .tax_rate_from = if (at > 0) at - 1 else null } },
                .focus = s.posOf(.{ .item = .{ .index = at, .column = 0 } }),
            };
        },
        .delete => {
            const c = cell orelse return unchanged;
            const left = list.count - 1;
            const next: Pos = if (left == 0)
                .{ .row = s.items_row - 1 }
            else
                s.posOf(.{ .item = .{ .index = @min(c.index, left - 1), .column = c.column } });
            return .{ .change = .{ .remove = c.index }, .focus = next };
        },
        .undo_delete => {
            const at = @min(list.deleted_at orelse return unchanged, list.count);
            return .{ .change = .{ .restore = at }, .focus = s.posOf(.{ .item = .{ .index = at, .column = column } }) };
        },
        .move_up, .move_down => {
            const c = cell orelse return unchanged;
            const to = switch (op) {
                .move_up => if (c.index == 0) return unchanged else c.index - 1,
                else => if (c.index + 1 >= list.count) return unchanged else c.index + 1,
            };
            return .{
                .change = .{ .swap = .{ .from = c.index, .to = to } },
                .focus = s.posOf(.{ .item = .{ .index = to, .column = c.column } }),
            };
        },
        .duplicate => {
            const c = cell orelse return unchanged;
            return .{
                .change = .{ .insert_copy = .{ .at = c.index + 1, .of = c.index } },
                .focus = s.posOf(.{ .item = .{ .index = c.index + 1, .column = c.column } }),
            };
        },
    };
}

const test_sections: Sections = .{ .seller_row = 2, .buyer_row = 4, .items_row = 6 };

fn listOf(count: usize, deleted_at: ?usize) List {
    return .{ .sections = test_sections, .count = count, .deleted_at = deleted_at };
}

test "adding inserts a blank line after the focused item, else at the end, with the VAT rate of the line above" {
    try std.testing.expectEqual(Plan{
        .change = .{ .insert_blank = .{ .at = 2, .tax_rate_from = 1 } },
        .focus = .{ .row = 8 },
    }, plan(listOf(3, null), .{ .row = 7, .col = 3 }, .add));
    try std.testing.expectEqual(Plan{
        .change = .{ .insert_blank = .{ .at = 3, .tax_rate_from = 2 } },
        .focus = .{ .row = 9 },
    }, plan(listOf(3, null), .{ .row = 0 }, .add));
    try std.testing.expectEqual(Plan{
        .change = .{ .insert_blank = .{ .at = 0, .tax_rate_from = null } },
        .focus = .{ .row = 6 },
    }, plan(listOf(0, null), .{ .row = 0 }, .add));
}

test "deleting keeps the column and lands on the item now in its place" {
    try std.testing.expectEqual(Plan{ .change = .{ .remove = 1 }, .focus = .{ .row = 7, .col = 2 } }, plan(listOf(3, null), .{ .row = 7, .col = 2 }, .delete));
    try std.testing.expectEqual(Plan{ .change = .{ .remove = 2 }, .focus = .{ .row = 7, .col = 2 } }, plan(listOf(3, null), .{ .row = 8, .col = 2 }, .delete));
    try std.testing.expectEqual(Plan{ .change = .{ .remove = 0 }, .focus = .{ .row = 5 } }, plan(listOf(1, null), .{ .row = 6, .col = 2 }, .delete));
    try std.testing.expectEqual(Plan{ .change = .none, .focus = .{ .row = 3 } }, plan(listOf(3, null), .{ .row = 3 }, .delete));
}

test "undo puts the deleted item back where it was, at most at the end" {
    try std.testing.expectEqual(Plan{ .change = .{ .restore = 1 }, .focus = .{ .row = 7, .col = 4 } }, plan(listOf(2, 1), .{ .row = 6, .col = 4 }, .undo_delete));
    try std.testing.expectEqual(Plan{ .change = .{ .restore = 1 }, .focus = .{ .row = 7 } }, plan(listOf(1, 5), .{ .row = 0 }, .undo_delete));
    try std.testing.expectEqual(Plan{ .change = .none, .focus = .{ .row = 0 } }, plan(listOf(1, null), .{ .row = 0 }, .undo_delete));
}

test "moving swaps with the neighbour and stops at either end" {
    try std.testing.expectEqual(Plan{ .change = .{ .swap = .{ .from = 1, .to = 0 } }, .focus = .{ .row = 6, .col = 1 } }, plan(listOf(3, null), .{ .row = 7, .col = 1 }, .move_up));
    try std.testing.expectEqual(Plan{ .change = .{ .swap = .{ .from = 1, .to = 2 } }, .focus = .{ .row = 8, .col = 1 } }, plan(listOf(3, null), .{ .row = 7, .col = 1 }, .move_down));
    try std.testing.expectEqual(Plan{ .change = .none, .focus = .{ .row = 6 } }, plan(listOf(3, null), .{ .row = 6 }, .move_up));
    try std.testing.expectEqual(Plan{ .change = .none, .focus = .{ .row = 8 } }, plan(listOf(3, null), .{ .row = 8 }, .move_down));
}

test "duplicating inserts a copy below and follows it" {
    try std.testing.expectEqual(Plan{ .change = .{ .insert_copy = .{ .at = 2, .of = 1 } }, .focus = .{ .row = 8, .col = 3 } }, plan(listOf(3, null), .{ .row = 7, .col = 3 }, .duplicate));
    try std.testing.expectEqual(Plan{ .change = .none, .focus = .{ .row = 1 } }, plan(listOf(3, null), .{ .row = 1 }, .duplicate));
}
