//! Drawing the editor. Widgets live in the frame arena; libvaxis draws them
//! and keeps nothing.
const std = @import("std");
const vaxis = @import("vaxis");
const vxfw = vaxis.vxfw;
const zigferd = @import("zigferd");
const catalog = zigferd.catalog;
const text = @import("text.zig");
const Editor = @import("Editor.zig");
const Allocator = std.mem.Allocator;
const Pos = Editor.Pos;
const Check = Editor.Check;

const color = struct {
    const field_bg: vaxis.Color = .{ .index = 236 };
    const focus_bg: vaxis.Color = .{ .index = 24 };
    const hint: vaxis.Color = .{ .index = 244 };
    const red: vaxis.Color = .{ .index = 9 };
    const green: vaxis.Color = .{ .index = 10 };
    const heading: vaxis.Color = .{ .index = 14 };
};

const label_width = 20;
const net_width = 12;
const number_col = 5;
const item_widths = [_]u16{ 0, 8, 5, 11, 6 };
/// From this width on, the unit's name is shown next to its code.
const wide = 100;
const unit_name_width = 15;

pub fn draw(e: *Editor, ctx: vxfw.DrawContext) Allocator.Error!vxfw.Surface {
    const a = ctx.arena;
    const max = ctx.max.size();
    if (max.height < 8 or max.width < 40) {
        const small: vxfw.Text = .{ .text = switch (e.lang) {
            .en => "Terminal too small.",
            .de => "Terminal zu klein.",
        } };
        return small.draw(ctx);
    }
    const chk = try e.check(a);

    e.list.children = .{ .slice = try lines(e, a, chk, max.width) };
    e.list.item_count = null;

    var title: std.ArrayList(u8) = .empty;
    try title.print(a, " {s}", .{text.title.in(e.lang)});
    if (e.stem.items.len > 0) try title.print(a, " · {s}", .{e.stem.items});
    switch (e.draft_state) {
        .unsaved_changes => try title.appendSlice(a, " *"),
        .saved => {},
    }

    const bars: vaxis.Style = .{ .reverse = true };
    const form_body = e.list.widget();
    const body = switch (e.help) {
        .open => try help(e, a),
        .closed => if (e.pathPrompt()) |kind| switch (kind) {
            .open => try draftList(e, a, max.height - 4),
            .save_pdf, .save_json => form_body,
        } else form_body,
    };
    const rows = [_]struct { widget: vxfw.Widget, row: u16, height: u16 }{
        .{ .widget = try label(a, title.items, bars), .row = 0, .height = 1 },
        .{ .widget = body, .row = 1, .height = max.height - 4 },
        .{ .widget = try totals(e, a, chk), .row = max.height - 3, .height = 1 },
        .{ .widget = try status(e, a, chk), .row = max.height - 2, .height = 1 },
        .{ .widget = try label(a, try keyBar(e, a, max.width), bars), .row = max.height - 1, .height = 1 },
    };
    const children = try a.alloc(vxfw.SubSurface, rows.len);
    for (rows, children) |r, *child| {
        const size: vxfw.Size = .{ .width = max.width, .height = r.height };
        child.* = .{
            .origin = .{ .row = r.row, .col = 0 },
            .surface = try r.widget.draw(ctx.withConstraints(size, .fromSize(size))),
        };
    }
    return .{ .size = max, .widget = e.widget(), .buffer = &.{}, .children = children };
}

fn lines(e: *Editor, a: Allocator, chk: Check, width: u16) Allocator.Error![]const vxfw.Widget {
    const lang = e.lang;
    var out: std.ArrayList(vxfw.Widget) = .empty;
    const value_width: u16 = if (width >= wide) 40 else 34;
    const sections = [_]struct { title: text.Text, first: usize, count: usize }{
        .{ .title = text.section_invoice, .first = 0, .count = Editor.header_fields.len },
        .{ .title = text.section_seller, .first = Editor.seller_row, .count = Editor.party_len },
        .{ .title = text.section_buyer, .first = Editor.buyer_row, .count = Editor.party_len },
    };
    for (sections) |sec| {
        try out.append(a, try heading(a, sec.title.in(lang)));
        for (sec.first..sec.first + sec.count) |row| {
            const pos: Pos = .{ .row = row };
            const info = catalog.fieldInfo(Editor.fieldAt(pos));
            try out.append(a, try flexRow(a, &.{
                .init(try sized(a, try label(a, try std.fmt.allocPrint(a, "   {s}", .{info.label.in(lang)}), .{}), label_width), 0),
                .init(try sized(a, try cell(e, a, pos, chk, .form), value_width), 0),
                .init(try label(a, try std.fmt.allocPrint(a, " {s}", .{try aside(e, a, pos, chk)}), .{ .fg = color.hint }), 1),
            }));
        }
        try out.append(a, try label(a, " ", .{}));
    }

    try out.append(a, try heading(a, text.section_items.in(lang)));
    const show_unit_names = width >= wide;
    const dim: vaxis.Style = .{ .fg = color.hint };
    var header: std.ArrayList(vxfw.FlexItem) = .empty;
    try header.append(a, .init(try sized(a, try label(a, "   #", dim), number_col), 0));
    for (Editor.item_fields[0..Editor.table_cols], item_widths, 0..) |f, w, c| {
        const name = try label(a, catalog.fieldInfo(f).label.in(lang), dim);
        if (c == 0) {
            try header.append(a, .init(name, 1));
            continue;
        }
        const right = c != @backingInt(Editor.I.unit);
        try header.append(a, .init(try label(a, " ", .{}), 0));
        try header.append(a, .init(try sized(a, try aligned(a, catalog.fieldInfo(f).label.in(lang), dim, if (right) .right else .left), w), 0));
        if (c == @backingInt(Editor.I.unit) and show_unit_names) try header.append(a, .init(try sized(a, try label(a, "", dim), unit_name_width), 0));
    }
    try header.append(a, .init(try sized(a, try aligned(a, text.net.in(lang), dim, .right), net_width), 0));
    try out.append(a, try flexRow(a, header.items));

    var tmp: [32]u8 = undefined;
    const form = try e.form(a);
    for (e.items.items, 0..) |r, i| {
        const row = Editor.items_row + i;
        var cells: std.ArrayList(vxfw.FlexItem) = .empty;
        try cells.append(a, .init(try sized(a, try label(a, try std.fmt.allocPrint(a, "  {d:>2}", .{i + 1}), .{}), number_col), 0));
        for (item_widths, 0..) |w, c| {
            const cell_widget = try cell(e, a, .{ .row = row, .col = c }, chk, .table);
            if (c == 0) {
                try cells.append(a, .init(cell_widget, 1));
                continue;
            }
            try cells.append(a, .init(try label(a, " ", .{}), 0));
            try cells.append(a, .init(try sized(a, cell_widget, w), 0));
            if (c == @backingInt(Editor.I.unit) and show_unit_names) {
                const code = std.mem.trim(u8, try Editor.value(a, &r.fields[c]), " ");
                const name = catalog.unitName(if (code.len == 0) "C62" else code, lang) orelse "";
                try cells.append(a, .init(try sized(a, try label(a, try std.fmt.allocPrint(a, " {s}", .{name}), dim), unit_name_width), 0));
            }
        }
        const net: []const u8 = if (chk.nets[i]) |n| try a.dupe(u8, e.formatAmount(&tmp, n, 2)) else "";
        try cells.append(a, .init(try sized(a, try aligned(a, net, .{}, .right), net_width), 0));
        try out.append(a, try flexRow(a, cells.items));
        switch (form.periodRow(e.focus, row)) {
            .shown => try out.append(a, try periodRow(e, a, row, chk)),
            .hidden => {},
        }
    }
    if (e.items.items.len == 0) try out.append(a, try label(a, text.no_items.in(lang), dim));
    return out.items;
}

const period_label_width = number_col + 12;
const date_with_cursor_width = 11;

fn periodRow(e: *Editor, a: Allocator, row: usize, chk: Check) Allocator.Error!vxfw.Widget {
    const dim: vaxis.Style = .{ .fg = color.hint };
    const start: Pos = .{ .row = row, .col = @backingInt(Editor.I.period_start) };
    const end: Pos = .{ .row = row, .col = @backingInt(Editor.I.period_end) };
    return flexRow(a, &.{
        .init(try sized(a, try label(a, try std.fmt.allocPrint(a, "       {s}", .{text.period.in(e.lang)}), dim), period_label_width), 0),
        .init(try sized(a, try cell(e, a, start, chk, .table), date_with_cursor_width), 0),
        .init(try label(a, "– ", dim), 0),
        .init(try sized(a, try cell(e, a, end, chk, .table), date_with_cursor_width), 0),
    });
}

/// The field's `TextField` while it is focused or filled, else its hint.
/// Filled number fields are right-aligned text. Clicking focuses it.
const Placement = enum { form, table };

const ColumnSize = enum { wide, narrow };

fn columnSize(kind: catalog.Field) ColumnSize {
    return switch (kind) {
        .item_description => .wide,
        else => .narrow,
    };
}

fn emptyCellText(e: *Editor, kind: catalog.Field, placement: Placement) []const u8 {
    const info = catalog.fieldInfo(kind);
    const hint = info.hint.in(e.lang);
    if (hint.len > 0) return hint;
    return switch (placement) {
        .form => "",
        .table => switch (columnSize(kind)) {
            .narrow => text.missing_short.in(e.lang),
            .wide => requirementText(info.requirement).in(e.lang),
        },
    };
}

fn cell(e: *Editor, a: Allocator, pos: Pos, chk: Check, placement: Placement) Allocator.Error!vxfw.Widget {
    const f = e.field(pos);
    const kind = Editor.fieldAt(pos);
    const focused = e.prompt == null and e.help == .closed and std.meta.eql(pos, e.focus);
    const bad = e.shownProblemAt(chk, pos) != null;
    var style: vaxis.Style = .{ .bg = if (focused) color.focus_bg else color.field_bg };
    if (bad) style.fg = color.red;
    f.style = style;
    const w = if (focused)
        f.widget()
    else if (f.buf.realLength() > 0)
        if (e.numberStyle(kind) != null) try aligned(a, try Editor.value(a, f), style, .right) else f.widget()
    else blk: {
        const alignment: @FieldType(vxfw.Text, "text_align") = switch (placement) {
            .table => if (e.numberStyle(kind) != null) .right else .left,
            .form => .left,
        };
        break :blk try aligned(a, emptyCellText(e, kind, placement), .{ .bg = style.bg, .fg = if (bad) color.red else color.hint }, alignment);
    };
    const c = try a.create(Clickable);
    c.* = .{ .editor = e, .target = .{ .field = pos }, .child = w };
    return c.widget();
}

fn requirementText(r: catalog.Requirement) text.Text {
    return switch (r) {
        .required => text.required,
        .recommended => text.recommended,
        .optional => text.optional,
    };
}

/// What stands beside a form field: the resolved due date or weekday, the
/// number of saved customers, else whether the field is required.
fn aside(e: *Editor, a: Allocator, pos: Pos, chk: Check) Allocator.Error![]const u8 {
    const kind = Editor.fieldAt(pos);
    const info = catalog.fieldInfo(kind);
    const value = std.mem.trim(u8, try Editor.value(a, e.field(pos)), " ");
    const focused = std.meta.eql(pos, e.focus);
    if (e.shownProblemAt(chk, pos)) |p| if (!focused) return p.msg;
    switch (kind) {
        .issue_date => if (zigferd.Date.parseInput(value)) |d| return text.weekdays[d.weekday()].in(e.lang),
        .due_date => {
            if (zigferd.Date.parseInput(value)) |d| return text.weekdays[d.weekday()].in(e.lang);
            const issue = try Editor.value(a, &e.header[@backingInt(Editor.H.issue_date)]);
            if (zigferd.resolveDueDate(issue, value)) |d| {
                var buf: [10]u8 = undefined;
                return text.print(a, e.lang, text.due_in, .{ text.weekdays[d.weekday()].in(e.lang), e.formatDate(&buf, d) });
            }
        },
        .buyer_name => if (focused and e.profile.customers.len > 0) return text.print(a, e.lang, text.customers_known, .{e.profile.customers.len}),
        else => {},
    }
    if (value.len > 0) return "";
    const req = requirementText(info.requirement).in(e.lang);
    if (info.requirement == .optional) return if (focused) info.hint.in(e.lang) else "";
    return req;
}

fn totals(e: *Editor, a: Allocator, chk: Check) Allocator.Error!vxfw.Widget {
    var b1: [32]u8 = undefined;
    var b2: [32]u8 = undefined;
    const t = chk.totals;
    const amounts = try text.print(a, e.lang, text.totals, .{ try a.dupe(u8, e.formatAmount(&b1, t.line_total, 2)), e.formatAmount(&b2, t.tax_total, 2) });
    const gross = try text.print(a, e.lang, text.gross, .{ e.formatAmount(&b1, t.grand_total, 2), chk.currency });
    if (chk.invoice == null) {
        // Provisional: dimmed, and no VAT breakdown, to leave room for the count.
        var shown: usize = 0;
        for (chk.problems) |p| shown += switch (e.visibility(p)) {
            .shown => 1,
            .hidden => 0,
        };
        const count = if (shown > 0)
            try text.print(a, e.lang, text.problems_shown, .{shown})
        else
            try text.print(a, e.lang, text.problems_hidden, .{chk.problems.len});
        return richText(a, &.{
            .{ .text = amounts, .style = .{ .fg = color.hint } },
            .{ .text = gross, .style = .{ .fg = color.hint, .bold = true } },
            .{ .text = count, .style = .{ .fg = if (shown > 0) color.red else color.hint } },
        });
    }
    var vat: std.ArrayList(u8) = .empty;
    for (t.groups, 0..) |g, i| {
        try vat.print(a, "{s}{s}%: {s}", .{ if (i == 0) " (" else ", ", e.formatAmount(&b1, g.rate, 0), e.formatAmount(&b2, g.tax, 2) });
    }
    if (t.groups.len > 0) try vat.append(a, ')');
    return richText(a, &.{
        .{ .text = amounts },
        .{ .text = vat.items, .style = .{ .fg = color.hint } },
        .{ .text = gross, .style = .{ .bold = true } },
    });
}

fn status(e: *Editor, a: Allocator, chk: Check) Allocator.Error!vxfw.Widget {
    const lang = e.lang;
    if (e.prompt) |p| {
        const bold: vaxis.Style = .{ .bold = true };
        const prompt_label = switch (p) {
            .question => |q| return label(a, switch (q) {
                .quit => text.prompt_quit.in(lang),
                .discard => text.prompt_discard.in(lang),
                .restore => text.prompt_restore.in(lang),
                .overwrite => try text.print(a, lang, text.prompt_overwrite, .{e.notice.buf[0..e.notice.len]}),
            }, bold),
            .path => |kind| switch (kind) {
                .save_pdf => text.prompt_save_pdf,
                .save_json => text.prompt_save_json,
                .open => text.prompt_open,
            },
        };
        e.prompt_field.style = .{ .bg = color.focus_bg };
        return flexRow(a, &.{
            .init(try label(a, prompt_label.in(lang), bold), 0),
            .init(e.prompt_field.widget(), 1),
        });
    }
    if (e.notice.len > 0) {
        const n = &e.notice;
        const mark: []const u8 = switch (n.kind) {
            .failure => "✗",
            .info => "✓",
        };
        const fg: vaxis.Color = switch (n.kind) {
            .failure => color.red,
            .info => color.green,
        };
        return label(a, try std.fmt.allocPrint(a, " {s} {s}", .{ mark, n.buf[0..n.len] }), .{ .fg = fg });
    }
    if (e.focus.row < e.rowCount()) {
        if (e.shownProblemAt(chk, e.focus)) |p| return label(a, try std.fmt.allocPrint(a, " ✗ {s}", .{p.msg}), .{ .fg = color.red });
    }
    const info = catalog.fieldInfo(Editor.fieldAt(e.focus));
    var extra: []const u8 = "";
    if (Editor.fieldAt(e.focus) == .item_unit) {
        const code = std.mem.trim(u8, try Editor.value(a, e.field(e.focus)), " ");
        if (catalog.unitName(if (code.len == 0) "C62" else code, lang)) |n| extra = try std.fmt.allocPrint(a, "{s} = {s}. ", .{ if (code.len == 0) "C62" else code, n });
    }
    return richText(a, &.{
        .{ .text = try std.fmt.allocPrint(a, " {s} ({s}): ", .{ info.label.in(lang), info.term }), .style = .{ .bold = true } },
        .{ .text = try std.fmt.allocPrint(a, "{s}{s}", .{ extra, info.help.in(lang) }) },
    });
}

/// The keys that matter for the focused field first, as many as fit.
fn keyBar(e: *Editor, a: Allocator, width: u16) Allocator.Error![]const u8 {
    var entries: std.ArrayList(text.Text) = .empty;
    try entries.appendSlice(a, &.{ text.bar_help, text.bar_quit, text.bar_save, text.bar_pdf });
    const kind = Editor.fieldAt(e.focus);
    switch (kind) {
        .issue_date, .due_date => try entries.appendSlice(a, &.{ text.bar_choose, text.bar_step }),
        .invoice_number, .currency, .seller_country, .buyer_country, .note, .buyer_name, .item_unit, .item_tax_rate => try entries.append(a, text.bar_choose),
        else => {},
    }
    switch (Editor.sections.place(e.focus)) {
        .item => try entries.appendSlice(a, &.{ text.bar_add, text.bar_delete }),
        .header, .seller, .buyer => {},
    }
    try entries.appendSlice(a, &.{ text.bar_next, text.bar_open });

    var out: std.ArrayList(u8) = .empty;
    var used: usize = 0;
    for (entries.items) |t| {
        const s = t.in(e.lang);
        const n = (std.unicode.utf8CountCodepoints(s) catch s.len) + 3;
        if (used + n > width) continue;
        try out.print(a, "{s}{s}", .{ if (used == 0) " " else " · ", s });
        used += n;
    }
    return out.items;
}

fn help(e: *Editor, a: Allocator) Allocator.Error!vxfw.Widget {
    var items: std.ArrayList(vxfw.FlexItem) = .empty;
    try items.append(a, .init(try heading(a, text.help_title.in(e.lang)), 0));
    for (text.key_help) |k| {
        try items.append(a, .init(try flexRow(a, &.{
            .init(try sized(a, try label(a, try std.fmt.allocPrint(a, "   {s}", .{k.key.in(e.lang)}), .{ .bold = true }), 26), 0),
            .init(try label(a, k.what.in(e.lang), .{}), 1),
        }), 0));
    }
    const col = try a.create(vxfw.FlexColumn);
    col.* = .{ .children = items.items };
    return col.widget();
}

/// The open prompt's suggestions, scrolled so the picked one is visible.
fn draftList(e: *Editor, a: Allocator, height: u16) Allocator.Error!vxfw.Widget {
    var items: std.ArrayList(vxfw.FlexItem) = .empty;
    const matches = try e.draftMatches(a);
    const title = if (e.drafts.items.len == 0) text.drafts_none else if (matches.len == 0) text.drafts_no_match else text.drafts_title;
    try items.append(a, .init(try heading(a, title.in(e.lang)), 0));
    const rows: usize = height -| 1;
    const pick = e.draft_pick orelse 0;
    const first = if (pick >= rows) pick + 1 - rows else 0;
    for (matches[first..@min(matches.len, first + rows)], first..) |name, i| {
        const picked = e.draft_pick == i;
        const style: vaxis.Style = if (picked) .{ .bg = color.focus_bg, .bold = true } else .{};
        const c = try a.create(Clickable);
        c.* = .{ .editor = e, .target = .{ .draft = name }, .child = try label(a, try std.fmt.allocPrint(a, "   {s}", .{name}), style) };
        try items.append(a, .init(c.widget(), 0));
    }
    const col = try a.create(vxfw.FlexColumn);
    col.* = .{ .children = items.items };
    return col.widget();
}

/// Acts on a left click: focuses a field (libvaxis' `TextField` ignores the
/// mouse) or opens a suggested draft.
const Clickable = struct {
    editor: *Editor,
    target: union(enum) { field: Pos, draft: []const u8 },
    child: vxfw.Widget,

    fn widget(self: *Clickable) vxfw.Widget {
        return .{ .userdata = self, .eventHandler = handleEvent, .drawFn = drawFn };
    }

    fn handleEvent(ptr: *anyopaque, ctx: *vxfw.EventContext, event: vxfw.Event) anyerror!void {
        const self: *Clickable = @ptrCast(@alignCast(ptr));
        switch (event) {
            .mouse => |m| if (m.type == .press and m.button == .left) switch (self.target) {
                .field => |pos| try self.editor.click(ctx, pos),
                .draft => |name| try self.editor.clickDraft(ctx, name),
            },
            else => {},
        }
    }

    fn drawFn(ptr: *anyopaque, ctx: vxfw.DrawContext) Allocator.Error!vxfw.Surface {
        const self: *Clickable = @ptrCast(@alignCast(ptr));
        const inner = try self.child.draw(ctx);
        const children = try ctx.arena.alloc(vxfw.SubSurface, 1);
        children[0] = .{ .origin = .{ .row = 0, .col = 0 }, .surface = inner };
        return .{ .size = inner.size, .widget = self.widget(), .buffer = &.{}, .children = children };
    }
};

fn label(a: Allocator, s: []const u8, style: vaxis.Style) Allocator.Error!vxfw.Widget {
    return aligned(a, s, style, .left);
}

fn aligned(a: Allocator, s: []const u8, style: vaxis.Style, alignment: @FieldType(vxfw.Text, "text_align")) Allocator.Error!vxfw.Widget {
    const t = try a.create(vxfw.Text);
    t.* = .{ .text = s, .style = style, .softwrap = false, .text_align = alignment };
    return t.widget();
}

fn heading(a: Allocator, title: []const u8) Allocator.Error!vxfw.Widget {
    return label(a, try std.fmt.allocPrint(a, " {s}", .{title}), .{ .fg = color.heading, .bold = true });
}

fn richText(a: Allocator, spans: []const vxfw.RichText.TextSpan) Allocator.Error!vxfw.Widget {
    const t = try a.create(vxfw.RichText);
    t.* = .{ .text = try a.dupe(vxfw.RichText.TextSpan, spans), .softwrap = false };
    return t.widget();
}

fn sized(a: Allocator, child: vxfw.Widget, width: u16) Allocator.Error!vxfw.Widget {
    const b = try a.create(vxfw.SizedBox);
    b.* = .{ .child = child, .size = .{ .width = width, .height = 1 } };
    return b.widget();
}

/// One line high: `ListView` lets its children choose their height.
fn flexRow(a: Allocator, children: []const vxfw.FlexItem) Allocator.Error!vxfw.Widget {
    const r = try a.create(vxfw.FlexRow);
    r.* = .{ .children = try a.dupe(vxfw.FlexItem, children) };
    return sized(a, r.widget(), 0);
}

// ---------------------------------------------------------------- tests

/// The screen as text, one string per row.
fn render(e: *Editor, a: Allocator, width: u16, height: u16) ![]const []const u8 {
    vxfw.DrawContext.init(.unicode);
    const surface = try draw(e, .{
        .arena = a,
        .min = .{},
        .max = .{ .width = width, .height = height },
        .cell_size = .{ .width = 10, .height = 20 },
    });
    const screen = try a.alloc(vaxis.Cell, @as(usize, width) * height);
    @memset(screen, .{});
    blit(screen, width, height, surface, 0, 0);
    const rows = try a.alloc([]const u8, height);
    for (rows, 0..) |*r, y| {
        var line: std.ArrayList(u8) = .empty;
        for (screen[y * width ..][0..width]) |c| try line.appendSlice(a, if (c.char.grapheme.len > 0) c.char.grapheme else " ");
        r.* = line.items;
    }
    return rows;
}

fn blit(screen: []vaxis.Cell, width: u16, height: u16, s: vxfw.Surface, x: i32, y: i32) void {
    for (0..s.size.height) |row| for (0..s.size.width) |col| {
        if (s.buffer.len == 0) break;
        const sx = x + @as(i32, @intCast(col));
        const sy = y + @as(i32, @intCast(row));
        if (sx < 0 or sy < 0 or sx >= width or sy >= height) continue;
        const c = s.buffer[row * s.size.width + col];
        if (c.char.grapheme.len > 0 and !std.mem.eql(u8, c.char.grapheme, " ") or c.style.bg != .default)
            screen[@as(usize, @intCast(sy)) * width + @as(usize, @intCast(sx))] = c;
    };
    for (s.children) |child| blit(screen, width, height, child.surface, x + child.origin.col, y + child.origin.row);
}

fn screenHas(rows: []const []const u8, needle: []const u8) bool {
    for (rows) |r| if (std.mem.indexOf(u8, r, needle) != null) return true;
    return false;
}

test "draws in 80 columns, with hints, totals and a key bar that fits" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const e = try Editor.create(std.testing.allocator);
    defer e.destroy();
    e.lang = .de;
    try e.load(try zigferd.decodeJson(a, zigferd.example_json), "example");
    try Editor.setText(&e.header[@backingInt(Editor.H.due_date)], "+30");
    e.focus = .{ .row = Editor.items_row, .col = @backingInt(Editor.I.unit) };

    const rows = try render(e, a, 80, 60);
    try std.testing.expect(screenHas(rows, "Rechnungsnummer"));
    try std.testing.expect(screenHas(rows, "→ Mo 01.07.2024"));
    try std.testing.expect(screenHas(rows, "1000,00"));
    try std.testing.expect(screenHas(rows, "Brutto 1801,59 EUR"));
    try std.testing.expect(screenHas(rows, "HUR = Stunde"));
    try std.testing.expect(screenHas(rows, "F1 Hilfe"));
    try std.testing.expect(screenHas(rows, "^C Ende"));

    // An empty line item shows what its cells need.
    try e.clear();
    const empty = try render(e, a, 80, 60);
    try std.testing.expect(screenHas(empty, "Pflichtfeld"));
}

test "the help screen lists the keys" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const e = try Editor.create(std.testing.allocator);
    defer e.destroy();
    e.help = .open;
    const rows = try render(e, a, 80, 24);
    try std.testing.expect(screenHas(rows, "Ctrl-Space"));
}

test "an item's period row appears under it in 80 columns" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const e = try Editor.create(std.testing.allocator);
    defer e.destroy();
    e.lang = .de;
    var draft = try zigferd.decodeJson(a, zigferd.example_json);
    const items = try a.dupe(zigferd.DraftItem, draft.items);
    items[1].periodStart = "01.01.2026";
    items[1].periodEnd = "31.03.2026";
    draft.items = items;
    try e.load(draft, "example");

    const rows = try render(e, a, 80, 60);
    errdefer for (rows) |r| std.debug.print("|{s}|\n", .{r});
    try std.testing.expect(screenHas(rows, "Zeitraum  01.01.2026 – 31.03.2026"));
    var lizenz_row: ?usize = null;
    for (rows, 0..) |r, i| if (std.mem.indexOf(u8, r, "Lizenz") != null) {
        lizenz_row = i;
    };
    try std.testing.expect(std.mem.indexOf(u8, rows[lizenz_row.? + 1], "Zeitraum") != null);
}
