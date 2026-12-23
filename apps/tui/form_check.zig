const std = @import("std");
const zigferd = @import("zigferd");
const catalog = zigferd.catalog;
const text = @import("text.zig");
const layout = @import("layout.zig");
const form_text = @import("form_text.zig");
const Allocator = std.mem.Allocator;
const Lang = zigferd.Lang;
const Pos = layout.Pos;
const Sections = layout.Sections;

pub const Visit = enum { untouched, left };
pub const ProblemScope = enum { left_fields, all_fields };
pub const Visibility = enum { hidden, shown };

pub const Problem = struct { at: ?Pos, msg: []const u8 };

pub const Check = struct {
    invoice: ?zigferd.Invoice,
    problems: []const Problem,
    nets: []const ?zigferd.Cents,
    totals: zigferd.Totals,
    currency: []const u8,
};

pub fn fieldAt(s: Sections, pos: Pos) catalog.Field {
    return switch (s.place(pos)) {
        .header => |i| form_text.header_fields[i],
        .seller => |i| form_text.seller_fields[i],
        .buyer => |i| form_text.buyer_fields[i],
        .item => |c| form_text.item_fields[c.column],
    };
}

pub fn check(a: Allocator, s: Sections, entered: form_text.Parsed, lang: Lang) Allocator.Error!Check {
    const d = entered.draft;
    const not_numbers = try a.alloc(Pos, entered.not_numbers.len);
    for (entered.not_numbers, not_numbers) |n, *pos| pos.* = s.posOf(.{ .item = .{ .index = n.item, .column = @backingInt(n.column) } });

    var problems: std.ArrayList(Problem) = .empty;
    for (not_numbers) |pos| try problems.append(a, .{ .at = pos, .msg = text.not_a_number.in(lang) });
    for (try zigferd.check(a, d)) |p| {
        const at = if (problemPlace(p)) |place| s.posOf(place) else null;
        if (at) |pos| if (contains(not_numbers, pos)) continue;
        try problems.append(a, .{ .at = at, .msg = catalog.message(p.err, lang) });
    }
    std.mem.sort(Problem, problems.items, {}, formOrder);

    const nets = try a.alloc(?zigferd.Cents, d.items.len);
    for (d.items, nets) |item, *n| n.* = zigferd.itemNet(item) catch null;
    const invoice: ?zigferd.Invoice = if (problems.items.len > 0) null else zigferd.parse(a, d, null) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => null,
    };
    const currency = std.mem.trim(u8, d.currency, " \t");
    return .{
        .invoice = invoice,
        .problems = problems.items,
        .nets = nets,
        .totals = if (invoice) |inv| inv.totals else try zigferd.itemTotals(a, d.items),
        .currency = if (currency.len == 0) "EUR" else try std.ascii.allocUpperString(a, currency),
    };
}

pub fn problemPlace(p: zigferd.Problem) ?layout.Place {
    const f = catalog.problemField(p.err) orelse return null;
    if (std.mem.indexOfScalar(catalog.Field, &form_text.header_fields, f)) |i| return .{ .header = i };
    if (std.mem.indexOfScalar(catalog.Field, &form_text.seller_fields, f)) |i| return .{ .seller = i };
    if (std.mem.indexOfScalar(catalog.Field, &form_text.buyer_fields, f)) |i| return .{ .buyer = i };
    const column = std.mem.indexOfScalar(catalog.Field, &form_text.item_fields, f).?;
    return .{ .item = .{ .index = p.item orelse 0, .column = column } };
}

fn contains(list: []const Pos, pos: Pos) bool {
    for (list) |p| if (std.meta.eql(p, pos)) return true;
    return false;
}

fn formOrder(_: void, x: Problem, y: Problem) bool {
    const p = x.at orelse return false;
    const q = y.at orelse return true;
    return before(p, q);
}

pub fn before(p: Pos, q: Pos) bool {
    return p.row < q.row or (p.row == q.row and p.col < q.col);
}

pub fn visibility(scope: ProblemScope, visit: ?Visit) Visibility {
    return switch (scope) {
        .all_fields => .shown,
        .left_fields => switch (visit orelse return .hidden) {
            .left => .shown,
            .untouched => .hidden,
        },
    };
}

pub fn nextProblem(problems: []const Problem, focus: Pos) ?Problem {
    if (problems.len == 0) return null;
    for (problems) |p| {
        const at = p.at orelse continue;
        if (before(focus, at)) return p;
    }
    return problems[0];
}

pub fn location(a: Allocator, s: Sections, at: ?Pos, lang: Lang) Allocator.Error![]const u8 {
    const pos = at orelse return "";
    const label = catalog.fieldInfo(fieldAt(s, pos)).label.in(lang);
    return switch (s.place(pos)) {
        .header => std.fmt.allocPrint(a, "{s}: ", .{label}),
        .seller => std.fmt.allocPrint(a, "{s} {s}: ", .{ text.section_seller.in(lang), label }),
        .buyer => std.fmt.allocPrint(a, "{s} {s}: ", .{ text.section_buyer.in(lang), label }),
        .item => |c| std.fmt.allocPrint(a, "{s}{s}: ", .{ try text.print(a, lang, text.item_n, .{c.index + 1}), label }),
    };
}

const test_sections: Sections = .{
    .seller_row = form_text.n_header,
    .buyer_row = form_text.n_header + form_text.n_party,
    .items_row = form_text.n_header + 2 * form_text.n_party,
};

fn parsedFrom(a: Allocator, json: []const u8) !form_text.Parsed {
    return .{ .draft = try zigferd.decodeJson(a, json), .not_numbers = &.{} };
}

test "problems point at their fields in form order, with the item row" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const chk = try check(a, test_sections, try parsedFrom(a,
        \\{ "issueDate": "x", "seller": {"name":"S"}, "buyer": {"name":"B"},
        \\  "items": [{"description":"a","quantity":1,"unitPrice":1,"taxRate":19}, {"description":"b","quantity":1,"unitPrice":1}] }
    ), .en);
    try std.testing.expect(chk.invoice == null);
    try std.testing.expectEqual(@as(usize, 3), chk.problems.len);
    try std.testing.expectEqual(Pos{ .row = @backingInt(form_text.H.number) }, chk.problems[0].at.?);
    try std.testing.expectEqual(Pos{ .row = @backingInt(form_text.H.issue_date) }, chk.problems[1].at.?);
    try std.testing.expectEqual(Pos{ .row = test_sections.items_row + 1, .col = @backingInt(form_text.I.tax_rate) }, chk.problems[2].at.?);
    try std.testing.expectEqual(@as(?zigferd.Cents, 100), chk.nets[1]);
}

test "text in a number field is reported once, as not a number" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var entered = try parsedFrom(a,
        \\{ "invoiceNumber": "1", "issueDate": "2024-01-01", "seller": {"name":"S"}, "buyer": {"name":"B"},
        \\  "items": [{"description":"a","unitPrice":1,"taxRate":19}] }
    );
    entered.not_numbers = &.{.{ .item = 0, .column = .quantity }};
    const chk = try check(a, test_sections, entered, .de);
    try std.testing.expectEqual(@as(usize, 1), chk.problems.len);
    try std.testing.expectEqualStrings(text.not_a_number.in(.de), chk.problems[0].msg);
}

test "a complete draft becomes an invoice with its totals and currency" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const chk = try check(a, test_sections, try parsedFrom(a, zigferd.example_json), .de);
    try std.testing.expect(chk.invoice != null);
    try std.testing.expectEqual(@as(zigferd.Cents, 180159), chk.totals.grand_total);
    try std.testing.expectEqualStrings("EUR", chk.currency);
}

test "untouched fields hide their problems until all are shown" {
    try std.testing.expectEqual(Visibility.hidden, visibility(.left_fields, .untouched));
    try std.testing.expectEqual(Visibility.shown, visibility(.left_fields, .left));
    try std.testing.expectEqual(Visibility.hidden, visibility(.left_fields, null));
    try std.testing.expectEqual(Visibility.shown, visibility(.all_fields, .untouched));
}

test "F8 goes to the next problem after the focus, then wraps" {
    const problems = [_]Problem{
        .{ .at = .{ .row = 2 }, .msg = "a" },
        .{ .at = .{ .row = 5, .col = 1 }, .msg = "b" },
        .{ .at = null, .msg = "c" },
    };
    try std.testing.expectEqualStrings("b", nextProblem(&problems, .{ .row = 3 }).?.msg);
    try std.testing.expectEqualStrings("a", nextProblem(&problems, .{ .row = 5, .col = 1 }).?.msg);
    try std.testing.expect(nextProblem(&.{}, .{ .row = 0 }) == null);
}

test "a problem's location names section, item and field" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("", try location(a, test_sections, null, .en));
    const unit = test_sections.posOf(.{ .item = .{ .index = 1, .column = @backingInt(form_text.I.unit) } });
    const loc = try location(a, test_sections, unit, .en);
    try std.testing.expect(std.mem.indexOf(u8, loc, "2") != null);
    try std.testing.expect(std.mem.endsWith(u8, loc, "Unit: "));
}
