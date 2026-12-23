const std = @import("std");
const layout = @import("layout.zig");
const form_text = @import("form_text.zig");
const Allocator = std.mem.Allocator;
const Pos = layout.Pos;
const Form = layout.Form;
pub const Section = layout.Section;
const I = form_text.I;

pub const Line = union(enum) {
    heading: Section,
    field: usize,
    blank,
    column_header,
    item: usize,
    period: usize,
    no_items,
};

pub fn lines(a: Allocator, form: Form, focus: Pos) Allocator.Error![]const Line {
    const s = form.sections;
    var out: std.ArrayList(Line) = .empty;
    const field_sections = [_]struct { Section, usize, usize }{
        .{ .invoice, 0, s.seller_row },
        .{ .seller, s.seller_row, s.buyer_row },
        .{ .buyer, s.buyer_row, s.items_row },
    };
    for (field_sections) |sec| {
        try out.append(a, .{ .heading = sec[0] });
        for (sec[1]..sec[2]) |row| try out.append(a, .{ .field = row });
        try out.append(a, .blank);
    }
    try out.append(a, .{ .heading = .items });
    try out.append(a, .column_header);
    for (form.items, 0..) |_, i| {
        try out.append(a, .{ .item = i });
        switch (form.periodRow(focus, s.items_row + i)) {
            .shown => try out.append(a, .{ .period = i }),
            .hidden => {},
        }
    }
    if (form.items.len == 0) try out.append(a, .no_items);
    return out.items;
}

pub fn lineOf(ls: []const Line, form: Form, pos: Pos) u32 {
    const target: Line = switch (form.sections.place(pos)) {
        .item => |c| if (c.column >= form.table_cols) .{ .period = c.index } else .{ .item = c.index },
        .header, .seller, .buyer => .{ .field = pos.row },
    };
    if (indexOf(ls, target)) |i| return i;
    return switch (target) {
        .period => |i| indexOf(ls, .{ .item = i }) orelse 0,
        else => 0,
    };
}

fn indexOf(ls: []const Line, target: Line) ?u32 {
    for (ls, 0..) |l, i| if (std.meta.eql(l, target)) return @intCast(i);
    return null;
}

pub const Content = union(enum) {
    position,
    field: I,
    unit_name,
    net,
};

pub const Width = union(enum) { fill, fixed: u16 };

pub const Alignment = enum { left, right };

pub const Column = struct {
    content: Content,
    width: Width,
    alignment: Alignment,
    gap: u16 = 1,
};

pub const wide_screen = 100;

const narrow_columns = [_]Column{
    .{ .content = .position, .width = .{ .fixed = 5 }, .alignment = .left, .gap = 0 },
    .{ .content = .{ .field = .description }, .width = .fill, .alignment = .left, .gap = 0 },
    .{ .content = .{ .field = .quantity }, .width = .{ .fixed = 8 }, .alignment = .right },
    .{ .content = .{ .field = .unit }, .width = .{ .fixed = 5 }, .alignment = .left },
    .{ .content = .{ .field = .unit_price }, .width = .{ .fixed = 11 }, .alignment = .right },
    .{ .content = .{ .field = .tax_rate }, .width = .{ .fixed = 6 }, .alignment = .right },
    .{ .content = .net, .width = .{ .fixed = 12 }, .alignment = .right, .gap = 0 },
};

const wide_columns = narrow_columns[0..4].* ++ [_]Column{
    .{ .content = .unit_name, .width = .{ .fixed = 15 }, .alignment = .left, .gap = 0 },
} ++ narrow_columns[4..].*;

pub fn columns(screen_width: u16) []const Column {
    return if (screen_width >= wide_screen) &wide_columns else &narrow_columns;
}

pub fn fieldValueWidth(screen_width: u16) u16 {
    return if (screen_width >= wide_screen) 40 else 34;
}

const test_items = [_]layout.Item{ .{ .period = .empty }, .{ .period = .entered }, .{ .period = .empty } };

const test_form: Form = .{
    .sections = .{ .seller_row = 2, .buyer_row = 4, .items_row = 6 },
    .table_cols = 5,
    .item_cols = 7,
    .items = &test_items,
};

test "the screen lists headings, fields, blank lines, the table and shown period rows in order" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const ls = try lines(arena.allocator(), test_form, .{ .row = 0 });
    const expected = [_]Line{
        .{ .heading = .invoice }, .{ .field = 0 }, .{ .field = 1 }, .blank,
        .{ .heading = .seller },  .{ .field = 2 }, .{ .field = 3 }, .blank,
        .{ .heading = .buyer },   .{ .field = 4 }, .{ .field = 5 }, .blank,
        .{ .heading = .items },   .column_header,  .{ .item = 0 },  .{ .item = 1 },
        .{ .period = 1 },         .{ .item = 2 },
    };
    try std.testing.expectEqualSlices(Line, &expected, ls);
}

test "a focused item shows its period row" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const ls = try lines(arena.allocator(), test_form, .{ .row = 6, .col = 2 });
    try std.testing.expectEqual(Line{ .period = 0 }, ls[15]);
}

test "a position's line is found in the same list that is drawn" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const elsewhere = try lines(a, test_form, .{ .row = 0 });
    try std.testing.expectEqual(@as(u32, 1), lineOf(elsewhere, test_form, .{ .row = 0 }));
    try std.testing.expectEqual(@as(u32, 5), lineOf(elsewhere, test_form, .{ .row = 2 }));
    try std.testing.expectEqual(@as(u32, 14), lineOf(elsewhere, test_form, .{ .row = 6 }));
    try std.testing.expectEqual(@as(u32, 16), lineOf(elsewhere, test_form, .{ .row = 7, .col = 5 }));
    try std.testing.expectEqual(@as(u32, 17), lineOf(elsewhere, test_form, .{ .row = 8 }));
    try std.testing.expectEqual(@as(u32, 14), lineOf(elsewhere, test_form, .{ .row = 6, .col = 6 }));

    const on_first_item: Pos = .{ .row = 6, .col = 6 };
    const focused = try lines(a, test_form, on_first_item);
    try std.testing.expectEqual(@as(u32, 15), lineOf(focused, test_form, on_first_item));
}

test "the unit's name gets its own column only on wide screens" {
    try std.testing.expectEqual(@as(usize, 7), columns(80).len);
    const wide = columns(120);
    try std.testing.expectEqual(@as(usize, 8), wide.len);
    try std.testing.expectEqual(Content.unit_name, wide[4].content);
    try std.testing.expectEqual(Width.fill, columns(80)[1].width);
}
