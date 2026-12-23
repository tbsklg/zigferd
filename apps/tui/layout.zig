const std = @import("std");

pub const Pos = struct { row: usize, col: usize = 0 };

pub const Move = enum { next, prev, up, down, page_up, page_down };

pub const Item = struct { period: enum { empty, entered } };

pub const PeriodRow = enum { hidden, shown };

pub const Line = enum { table_row, period_row };

pub const ItemCell = struct { index: usize, column: usize };

pub const Place = union(enum) {
    header: usize,
    seller: usize,
    buyer: usize,
    item: ItemCell,
};

pub const Sections = struct {
    seller_row: usize,
    buyer_row: usize,
    items_row: usize,

    pub fn place(s: Sections, pos: Pos) Place {
        if (pos.row < s.seller_row) return .{ .header = pos.row };
        if (pos.row < s.buyer_row) return .{ .seller = pos.row - s.seller_row };
        if (pos.row < s.items_row) return .{ .buyer = pos.row - s.buyer_row };
        return .{ .item = .{ .index = pos.row - s.items_row, .column = pos.col } };
    }

    pub fn posOf(s: Sections, p: Place) Pos {
        return switch (p) {
            .header => |i| .{ .row = i },
            .seller => |i| .{ .row = s.seller_row + i },
            .buyer => |i| .{ .row = s.buyer_row + i },
            .item => |c| .{ .row = s.items_row + c.index, .col = c.column },
        };
    }
};

pub const Form = struct {
    sections: Sections,
    table_cols: usize,
    item_cols: usize,
    items: []const Item,

    pub fn rowCount(f: Form) usize {
        return f.sections.items_row + f.items.len;
    }

    fn colCount(f: Form, row: usize) usize {
        return switch (f.sections.place(.{ .row = row })) {
            .item => f.item_cols,
            .header, .seller, .buyer => 1,
        };
    }

    pub fn lineFor(f: Form, pos: Pos) Line {
        return switch (f.sections.place(pos)) {
            .item => |c| if (c.column >= f.table_cols) .period_row else .table_row,
            .header, .seller, .buyer => .table_row,
        };
    }

    pub fn periodRow(f: Form, focus: Pos, item_row: usize) PeriodRow {
        if (focus.row == item_row) return .shown;
        return switch (f.items[item_row - f.sections.items_row].period) {
            .entered => .shown,
            .empty => .hidden,
        };
    }

    pub fn lineOf(f: Form, focus: Pos, pos: Pos) u32 {
        const place = f.sections.place(pos);
        const headings_before: usize = switch (place) {
            .header => 0,
            .seller => 1,
            .buyer => 2,
            .item => 3,
        };
        const item_lines_before: usize = switch (place) {
            .item => 1 + f.periodRowsBefore(focus, pos.row),
            .header, .seller, .buyer => 0,
        };
        const own_period_row: usize = switch (f.lineFor(pos)) {
            .period_row => 1,
            .table_row => 0,
        };
        return @intCast(pos.row + 1 + 2 * headings_before + item_lines_before + own_period_row);
    }

    fn periodRowsBefore(f: Form, focus: Pos, row: usize) usize {
        var n: usize = 0;
        for (f.sections.items_row..row) |r| n += switch (f.periodRow(focus, r)) {
            .shown => 1,
            .hidden => 0,
        };
        return n;
    }

    pub fn transition(f: Form, pos: Pos, move: Move) Pos {
        return switch (move) {
            .next => f.stepForward(pos),
            .prev => f.stepBack(pos),
            .up => f.moveRows(pos, -1),
            .down => f.moveRows(pos, 1),
            .page_up => f.moveRows(pos, -10),
            .page_down => f.moveRows(pos, 10),
        };
    }

    fn stepForward(f: Form, pos: Pos) Pos {
        if (pos.col + 1 < f.colCount(pos.row)) return .{ .row = pos.row, .col = pos.col + 1 };
        if (pos.row + 1 < f.rowCount()) return .{ .row = pos.row + 1 };
        return pos;
    }

    fn stepBack(f: Form, pos: Pos) Pos {
        if (pos.col > 0) return .{ .row = pos.row, .col = pos.col - 1 };
        if (pos.row == 0) return pos;
        return .{ .row = pos.row - 1, .col = f.colCount(pos.row - 1) - 1 };
    }

    fn moveRows(f: Form, pos: Pos, delta: isize) Pos {
        const last: isize = @intCast(f.rowCount() - 1);
        const row: usize = @intCast(std.math.clamp(@as(isize, @intCast(pos.row)) + delta, 0, last));
        const target: Pos = .{ .row = row };
        return switch (f.sections.place(pos)) {
            .item => switch (f.sections.place(target)) {
                .item => .{ .row = row, .col = pos.col },
                .header, .seller, .buyer => target,
            },
            .header, .seller, .buyer => target,
        };
    }
};

const test_items = [_]Item{ .{ .period = .empty }, .{ .period = .entered }, .{ .period = .empty } };

const test_sections: Sections = .{ .seller_row = 2, .buyer_row = 4, .items_row = 6 };

const test_form: Form = .{
    .sections = test_sections,
    .table_cols = 5,
    .item_cols = 7,
    .items = &test_items,
};

test "a position names its section and index, and back" {
    const s = test_sections;
    const cases = [_]struct { Pos, Place }{
        .{ .{ .row = 1 }, .{ .header = 1 } },
        .{ .{ .row = 2 }, .{ .seller = 0 } },
        .{ .{ .row = 5 }, .{ .buyer = 1 } },
        .{ .{ .row = 7, .col = 3 }, .{ .item = .{ .index = 1, .column = 3 } } },
    };
    for (cases) |c| {
        try std.testing.expectEqual(c[1], s.place(c[0]));
        try std.testing.expectEqual(c[0], s.posOf(c[1]));
    }
}

test "tab walks every column of an item, including its period, then the next row" {
    const f = test_form;
    try std.testing.expectEqual(Pos{ .row = 1 }, f.transition(.{ .row = 0 }, .next));
    try std.testing.expectEqual(Pos{ .row = 6 }, f.transition(.{ .row = 5 }, .next));
    try std.testing.expectEqual(Pos{ .row = 6, .col = 5 }, f.transition(.{ .row = 6, .col = 4 }, .next));
    try std.testing.expectEqual(Pos{ .row = 6, .col = 6 }, f.transition(.{ .row = 6, .col = 5 }, .next));
    try std.testing.expectEqual(Pos{ .row = 7 }, f.transition(.{ .row = 6, .col = 6 }, .next));
    try std.testing.expectEqual(Pos{ .row = 8, .col = 6 }, f.transition(.{ .row = 8, .col = 6 }, .next));
}

test "shift-tab goes back to the last column of the previous row" {
    const f = test_form;
    try std.testing.expectEqual(Pos{ .row = 6, .col = 6 }, f.transition(.{ .row = 7 }, .prev));
    try std.testing.expectEqual(Pos{ .row = 5 }, f.transition(.{ .row = 6 }, .prev));
    try std.testing.expectEqual(Pos{ .row = 0 }, f.transition(.{ .row = 0 }, .prev));
}

test "up and down keep the column between items only" {
    const f = test_form;
    try std.testing.expectEqual(Pos{ .row = 7, .col = 5 }, f.transition(.{ .row = 6, .col = 5 }, .down));
    try std.testing.expectEqual(Pos{ .row = 5 }, f.transition(.{ .row = 6, .col = 3 }, .up));
    try std.testing.expectEqual(Pos{ .row = 8, .col = 2 }, f.transition(.{ .row = 8, .col = 2 }, .down));
    try std.testing.expectEqual(Pos{ .row = 0 }, f.transition(.{ .row = 3 }, .page_up));
    try std.testing.expectEqual(Pos{ .row = 8 }, f.transition(.{ .row = 3 }, .page_down));
}

test "an item shows its period row while focused or when it has a period" {
    const f = test_form;
    const elsewhere: Pos = .{ .row = 0 };
    try std.testing.expectEqual(PeriodRow.hidden, f.periodRow(elsewhere, 6));
    try std.testing.expectEqual(PeriodRow.shown, f.periodRow(elsewhere, 7));
    try std.testing.expectEqual(PeriodRow.shown, f.periodRow(.{ .row = 6, .col = 2 }, 6));
    try std.testing.expectEqual(Line.period_row, f.lineFor(.{ .row = 6, .col = 5 }));
    try std.testing.expectEqual(Line.table_row, f.lineFor(.{ .row = 6, .col = 4 }));
}

test "screen lines count headings, blank lines, the column header and shown period rows" {
    const f = test_form;
    const elsewhere: Pos = .{ .row = 0 };
    try std.testing.expectEqual(@as(u32, 1), f.lineOf(elsewhere, .{ .row = 0 }));
    try std.testing.expectEqual(@as(u32, 5), f.lineOf(elsewhere, .{ .row = 2 }));
    try std.testing.expectEqual(@as(u32, 14), f.lineOf(elsewhere, .{ .row = 6 }));
    try std.testing.expectEqual(@as(u32, 15), f.lineOf(elsewhere, .{ .row = 7 }));
    try std.testing.expectEqual(@as(u32, 16), f.lineOf(elsewhere, .{ .row = 7, .col = 5 }));
    try std.testing.expectEqual(@as(u32, 17), f.lineOf(elsewhere, .{ .row = 8 }));

    const on_first_item: Pos = .{ .row = 6 };
    try std.testing.expectEqual(@as(u32, 15), f.lineOf(on_first_item, .{ .row = 6, .col = 6 }));
    try std.testing.expectEqual(@as(u32, 16), f.lineOf(on_first_item, .{ .row = 7 }));
}
