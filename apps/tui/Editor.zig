//! The invoice form as a libvaxis `vxfw` widget. libvaxis owns the terminal,
//! the event loop, text editing (`TextField`), scrolling (`ListView`) and
//! layout; this file holds the form state and maps keys to form actions.
//! Field texts become a `zigferd.Draft`; all checks, labels, help texts and
//! code lists come from the library. Drawing is in `view.zig`, files in
//! `files.zig`.
const std = @import("std");
const vaxis = @import("vaxis");
const vxfw = vaxis.vxfw;
const zigferd = @import("zigferd");
const catalog = zigferd.catalog;
const text = @import("text.zig");
const view = @import("view.zig");
const files = @import("files.zig");
const layout = @import("layout.zig");
const date_step = @import("date_step.zig");
const keymap = @import("keymap.zig");
const item_ops = @import("items.zig");
const form_text = @import("form_text.zig");
const prompts = @import("prompt.zig");
const suggest = @import("suggest.zig");
const form_check = @import("form_check.zig");
const paths = @import("paths.zig");
const terminal_input = @import("input.zig");
const prompt_shell = @import("prompt_shell.zig");
const screen = @import("screen.zig");
const Allocator = std.mem.Allocator;
const Key = vaxis.Key;
const TextField = vxfw.TextField;
const Date = zigferd.Date;
const Lang = zigferd.Lang;

const Editor = @This();

gpa: Allocator,
lang: Lang = .en,
/// For prefilling and suggesting dates; the library has no clock.
today: ?Date = null,
header: [header_fields.len]TextField,
seller: [party_len]TextField,
buyer: [party_len]TextField,
header_visits: [header_fields.len]Visit = @splat(.untouched),
seller_visits: [party_len]Visit = @splat(.untouched),
buyer_visits: [party_len]Visit = @splat(.untouched),
problem_scope: ProblemScope = .left_fields,
items: std.ArrayList(*ItemRow) = .empty,
/// Deleted rows are kept until `destroy`: the focus handler may still hold
/// a widget pointing at them.
spare: std.ArrayList(*ItemRow) = .empty,
/// The last deleted line item, for Ctrl-Z.
undo: ?struct { row: *ItemRow, at: usize } = null,
focus: Pos = .{ .row = 0 },
list: vxfw.ListView = .{ .children = .{ .slice = &.{} }, .draw_cursor = false },
help: Help = .closed,
draft_state: DraftState = .saved,
recovery_state: RecoveryState = .written,
/// Files are read and written relative to this directory.
dir: std.Io.Dir = .cwd(),
/// Where unsaved changes are autosaved; empty disables autosave.
recovery_path: std.ArrayList(u8) = .empty,
/// File path without extension that saves default to, e.g. `invoices/RE-1`.
stem: std.ArrayList(u8) = .empty,
prompt: ?Prompt = null,
prompt_field: TextField,
notice: Notice = .{},
/// Master data from `profile_path`; strings live in `profile_arena`.
profile: zigferd.Profile = .{},
profile_arena: std.heap.ArenaAllocator,
profile_path: std.ArrayList(u8) = .empty,
/// `.json` files in `dir` while the open prompt is shown, newest first.
drafts: std.ArrayList([]u8) = .empty,
/// What the user typed in the open prompt; suggestions start with it.
draft_filter: std.ArrayList(u8) = .empty,
/// The suggestion put into the open prompt with ↑ / ↓ / Tab.
draft_pick: ?usize = null,
input: terminal_input.State = .{},
esc_timer: EscTimer = .{},
/// Ctrl-Space on the buyer name steps through the customers matching what
/// was typed before the first press.
customer_cycle: ?suggest.CustomerCycle = null,
customer_prefix: std.ArrayList(u8) = .empty,

pub const ItemRow = struct {
    fields: [item_fields.len]TextField,
    visits: [item_fields.len]Visit = @splat(.untouched),
};

pub const Pos = layout.Pos;

pub const Visit = form_check.Visit;
pub const ProblemScope = form_check.ProblemScope;
pub const Help = enum { closed, open };
pub const DraftState = enum { saved, unsaved_changes };
pub const RecoveryState = enum { written, changes_to_write };
pub const Paste = terminal_input.Paste;
pub const NoticeKind = enum { info, failure };
pub const Visibility = form_check.Visibility;

pub const Prompt = prompts.Prompt;
pub const SaveKind = prompts.SaveKind;

pub const Notice = struct {
    buf: [300]u8 = undefined,
    len: usize = 0,
    kind: NoticeKind = .info,
};

const autosave_ms = 3000;
/// How long an Escape waits for the rest of a paste marker.
const esc_ms = 60;

const EscTimer = struct {
    _: u8 = 0,
    fn widget(t: *EscTimer) vxfw.Widget {
        return .{ .userdata = t, .eventHandler = onTick, .drawFn = draw };
    }
    fn onTick(ptr: *anyopaque, ctx: *vxfw.EventContext, event: vxfw.Event) anyerror!void {
        if (event != .tick) return;
        const t: *EscTimer = @ptrCast(@alignCast(ptr));
        const self: *Editor = @alignCast(@fieldParentPtr("esc_timer", t));
        try self.flushEscape(ctx);
    }
    fn draw(ptr: *anyopaque, ctx: vxfw.DrawContext) Allocator.Error!vxfw.Surface {
        const t: *EscTimer = @ptrCast(@alignCast(ptr));
        return .init(ctx.arena, t.widget(), ctx.min);
    }
};

pub const H = form_text.H;
pub const P = form_text.P;
pub const I = form_text.I;
pub const header_fields = form_text.header_fields;
pub const party_len = form_text.n_party;
pub const seller_fields = form_text.seller_fields;
pub const buyer_fields = form_text.buyer_fields;
pub const item_fields = form_text.item_fields;
pub const table_cols = @backingInt(I.period_start);

pub const seller_row = header_fields.len;
pub const buyer_row = seller_row + party_len;
pub const items_row = buyer_row + party_len;
pub const section_rows = [_]usize{ 0, seller_row, buyer_row, items_row };
pub const sections: layout.Sections = .{ .seller_row = seller_row, .buyer_row = buyer_row, .items_row = items_row };

pub fn create(gpa: Allocator) Allocator.Error!*Editor {
    const self = try gpa.create(Editor);
    self.* = .{
        .gpa = gpa,
        .header = undefined,
        .seller = undefined,
        .buyer = undefined,
        .prompt_field = .{ .buf = .init(gpa), .userdata = self, .onSubmit = prompt_shell.onSubmit },
        .profile_arena = .init(gpa),
    };
    for (&self.header) |*f| f.* = self.newField();
    for (&self.seller) |*f| f.* = self.newField();
    for (&self.buyer) |*f| f.* = self.newField();
    errdefer self.destroy();
    _ = try self.insertItem(0);
    return self;
}

pub fn destroy(self: *Editor) void {
    const gpa = self.gpa;
    for (&self.header) |*f| f.deinit();
    for (&self.seller) |*f| f.deinit();
    for (&self.buyer) |*f| f.deinit();
    if (self.undo) |u| self.spare.append(gpa, u.row) catch {
        for (&u.row.fields) |*f| f.deinit();
        gpa.destroy(u.row);
    };
    for ([_][]*ItemRow{ self.items.items, self.spare.items }) |rows| for (rows) |r| {
        for (&r.fields) |*f| f.deinit();
        gpa.destroy(r);
    };
    self.items.deinit(gpa);
    self.spare.deinit(gpa);
    self.stem.deinit(gpa);
    self.recovery_path.deinit(gpa);
    self.profile_path.deinit(gpa);
    self.customer_prefix.deinit(gpa);
    for (self.drafts.items) |n| gpa.free(n);
    self.drafts.deinit(gpa);
    self.draft_filter.deinit(gpa);
    self.profile_arena.deinit();
    self.prompt_field.deinit();
    gpa.destroy(self);
}

fn newField(self: *Editor) TextField {
    return .{ .buf = .init(self.gpa), .userdata = self, .onChange = onChange };
}

// ---------------------------------------------------------------- fields

pub fn fieldAt(pos: Pos) catalog.Field {
    return form_check.fieldAt(sections, pos);
}

pub fn field(self: *Editor, pos: Pos) *TextField {
    return switch (sections.place(pos)) {
        .header => |i| &self.header[i],
        .seller => |i| &self.seller[i],
        .buyer => |i| &self.buyer[i],
        .item => |c| &self.items.items[c.index].fields[c.column],
    };
}

fn visit(self: *Editor, pos: Pos) *Visit {
    return switch (sections.place(pos)) {
        .header => |i| &self.header_visits[i],
        .seller => |i| &self.seller_visits[i],
        .buyer => |i| &self.buyer_visits[i],
        .item => |c| &self.items.items[c.index].visits[c.column],
    };
}

pub fn rowCount(self: *const Editor) usize {
    return items_row + self.items.items.len;
}

pub fn form(self: *const Editor, a: Allocator) Allocator.Error!layout.Form {
    const items = try a.alloc(layout.Item, self.items.items.len);
    for (self.items.items, items) |r, *out| {
        const start = &r.fields[@backingInt(I.period_start)];
        const end = &r.fields[@backingInt(I.period_end)];
        out.* = .{ .period = if (start.buf.realLength() > 0 or end.buf.realLength() > 0) .entered else .empty };
    }
    return .{
        .sections = sections,
        .table_cols = table_cols,
        .item_cols = item_fields.len,
        .items = items,
    };
}

pub fn numberStyle(self: *const Editor, f: catalog.Field) ?catalog.NumberStyle {
    return form_text.numberStyleOf(f, self.lang);
}

pub fn formatAmount(self: *const Editor, buf: *[32]u8, v: i64, min_decimals: u2) []const u8 {
    return catalog.formatHundredths(buf, v, .{ .decimal_comma = self.lang == .de, .min_decimals = min_decimals });
}

pub fn formatDate(self: *const Editor, buf: *[10]u8, d: Date) []const u8 {
    return date_step.format(buf, d, self.lang);
}

pub fn value(a: Allocator, f: *const TextField) Allocator.Error![]const u8 {
    return std.mem.concat(a, u8, &.{ f.buf.firstHalf(), f.buf.secondHalf() });
}

pub fn setText(f: *TextField, s: []const u8) Allocator.Error!void {
    f.clearRetainingCapacity();
    try f.insertSliceAtCursor(s);
}

fn trim(s: []const u8) []const u8 {
    return std.mem.trim(u8, s, " \t");
}

pub fn load(self: *Editor, d: zigferd.Draft, stem: []const u8) Allocator.Error!void {
    var arena = std.heap.ArenaAllocator.init(self.gpa);
    defer arena.deinit();
    try self.show(try form_text.fromDraft(arena.allocator(), d, self.lang));
    self.stem.clearRetainingCapacity();
    try self.stem.appendSlice(self.gpa, stem);
    self.problem_scope = .all_fields;
}

fn show(self: *Editor, t: form_text.FormTexts) Allocator.Error!void {
    try showAll(&self.header, &t.header);
    try showAll(&self.seller, &t.seller);
    try showAll(&self.buyer, &t.buyer);
    while (self.items.items.len > t.items.len) self.removeItem(self.items.items.len - 1);
    while (self.items.items.len < t.items.len) _ = try self.insertItem(self.items.items.len);
    for (self.items.items, t.items) |r, *row| try showAll(&r.fields, row);
}

fn showAll(fields: []TextField, strings: []const []const u8) Allocator.Error!void {
    for (fields, strings) |*f, s| try setText(f, s);
}

pub fn loadParty(fields: *[party_len]TextField, p: zigferd.DraftParty) Allocator.Error!void {
    try showAll(fields, &form_text.partyTexts(p));
}

fn texts(self: *const Editor, a: Allocator) Allocator.Error!form_text.FormTexts {
    const rows = try a.alloc(form_text.ItemTexts, self.items.items.len);
    for (self.items.items, rows) |r, *row| try readAll(a, row, &r.fields);
    var t: form_text.FormTexts = .{ .header = undefined, .seller = undefined, .buyer = undefined, .items = rows };
    try readAll(a, &t.header, &self.header);
    try readAll(a, &t.seller, &self.seller);
    try readAll(a, &t.buyer, &self.buyer);
    return t;
}

fn readAll(a: Allocator, out: [][]const u8, fields: []const TextField) Allocator.Error!void {
    for (out, fields) |*s, *f| s.* = try value(a, f);
}

/// Empties the form: one blank line item, no file.
pub fn clear(self: *Editor) Allocator.Error!void {
    for (&self.header) |*f| f.clearRetainingCapacity();
    for (&self.seller) |*f| f.clearRetainingCapacity();
    for (&self.buyer) |*f| f.clearRetainingCapacity();
    self.header_visits = @splat(.untouched);
    self.seller_visits = @splat(.untouched);
    self.buyer_visits = @splat(.untouched);
    while (self.items.items.len > 0) self.removeItem(self.items.items.len - 1);
    if (self.undo) |u| try self.spare.append(self.gpa, u.row);
    self.undo = null;
    _ = try self.insertItem(0);
    self.stem.clearRetainingCapacity();
    self.problem_scope = .left_fields;
    self.focus = .{ .row = 0 };
    self.list.scroll = .{};
}

/// Starts a new invoice from the profile: seller, currency, today's date
/// and the next invoice number. Prefilled values are not changes.
pub fn prefill(self: *Editor) Allocator.Error!void {
    var arena = std.heap.ArenaAllocator.init(self.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const p = self.profile;
    try loadParty(&self.seller, p.seller);
    const country = &self.seller[@backingInt(P.country)];
    if (country.buf.realLength() == 0) try setText(country, "DE");
    try setText(&self.buyer[@backingInt(P.country)], try value(a, country));
    try setText(&self.header[@backingInt(H.currency)], if (trim(p.currency).len > 0) p.currency else "EUR");
    if (self.today) |d| {
        var buf: [10]u8 = undefined;
        try setText(&self.header[@backingInt(H.issue_date)], self.formatDate(&buf, d));
        try setText(&self.header[@backingInt(H.number)], try zigferd.nextInvoiceNumber(a, p.lastInvoiceNumber, d.year));
    }
    self.draft_state = .saved;
    self.recovery_state = .written;
}

// ---------------------------------------------------------------- draft

pub fn parsed(self: *const Editor, a: Allocator) Allocator.Error!form_text.Parsed {
    return form_text.toDraft(a, try self.texts(a));
}

pub fn draft(self: *const Editor, a: Allocator) error{ OutOfMemory, NotANumber }!zigferd.Draft {
    const p = try self.parsed(a);
    if (p.not_numbers.len > 0) return error.NotANumber;
    return p.draft;
}

pub fn draftLenient(self: *const Editor, a: Allocator) Allocator.Error!zigferd.Draft {
    return (try self.parsed(a)).draft;
}

pub const Problem = form_check.Problem;
pub const Check = form_check.Check;

pub fn check(self: *const Editor, a: Allocator) Allocator.Error!Check {
    return form_check.check(a, sections, try self.parsed(a), self.lang);
}

pub fn visibility(self: *Editor, p: Problem) Visibility {
    return form_check.visibility(self.problem_scope, if (p.at) |at| self.visit(at).* else null);
}

pub fn shownProblemAt(self: *Editor, chk: Check, pos: Pos) ?Problem {
    for (chk.problems) |p| {
        const at = p.at orelse continue;
        if (!std.meta.eql(at, pos)) continue;
        switch (self.visibility(p)) {
            .shown => return p,
            .hidden => {},
        }
    }
    return null;
}

// ---------------------------------------------------------------- events

pub fn widget(self: *Editor) vxfw.Widget {
    return .{
        .userdata = self,
        .captureHandler = typeErasedCapture,
        .eventHandler = typeErasedHandleEvent,
        .drawFn = typeErasedDraw,
    };
}

fn typeErasedDraw(ptr: *anyopaque, ctx: vxfw.DrawContext) Allocator.Error!vxfw.Surface {
    const self: *Editor = @ptrCast(@alignCast(ptr));
    return view.draw(self, ctx);
}

fn typeErasedHandleEvent(ptr: *anyopaque, ctx: *vxfw.EventContext, event: vxfw.Event) anyerror!void {
    const self: *Editor = @ptrCast(@alignCast(ptr));
    switch (event) {
        .init => {
            try self.setFocus(ctx, self.focus);
            try ctx.tick(autosave_ms, self.widget());
        },
        .focus_in => try self.setFocus(ctx, self.focus),
        .tick => {
            files.autosave(self, ctx.io);
            try ctx.tick(autosave_ms, self.widget());
        },
        else => {},
    }
}

fn typeErasedCapture(ptr: *anyopaque, ctx: *vxfw.EventContext, event: vxfw.Event) anyerror!void {
    const self: *Editor = @ptrCast(@alignCast(ptr));
    switch (event) {
        .key_press => |key| try self.receiveKey(ctx, key),
        .paste_start => {
            try self.flushEscape(ctx);
            self.input.paste = .in_progress;
            ctx.consume_event = true;
        },
        .paste_end => {
            self.input.paste = .none;
            ctx.consume_event = true;
        },
        else => {},
    }
}

pub fn receiveKey(self: *Editor, ctx: *vxfw.EventContext, key: Key) anyerror!void {
    const r = terminal_input.receive(self.input, key);
    self.input = r.state;
    switch (r.action) {
        .swallow => ctx.consume_event = true,
        .wait_for_rest => {
            ctx.consume_event = true;
            try ctx.tick(esc_ms, self.esc_timer.widget());
        },
        .deliver => |d| {
            if (d.replay) |held| try self.replay(ctx, held);
            try self.captureKey(ctx, d.key);
        },
    }
}

pub fn flushEscape(self: *Editor, ctx: *vxfw.EventContext) anyerror!void {
    const f = terminal_input.flush(self.input);
    self.input = f.state;
    const held = f.replay orelse return;
    try self.replay(ctx, held);
    ctx.redraw = true;
}

fn replay(self: *Editor, ctx: *vxfw.EventContext, held: terminal_input.Held) anyerror!void {
    const keys = terminal_input.replayKeys(held);
    for (keys.slice()) |k| try self.captureKey(ctx, k);
}

/// Form-level keys; all other keys go on to the focused `TextField`.
pub fn captureKey(self: *Editor, ctx: *vxfw.EventContext, key: Key) anyerror!void {
    switch (self.help) {
        .open => {
            self.help = .closed;
            return ctx.consumeAndRedraw();
        },
        .closed => {},
    }
    switch (self.input.paste) {
        .in_progress => {
            const target = if (self.prompt != null) &self.prompt_field else self.field(self.focus);
            if (key.matches(Key.enter, .{}) or key.matches(Key.tab, .{}) or key.matches(Key.escape, .{}))
                return ctx.consumeAndRedraw();
            return forwardKey(ctx, target, key);
        },
        .none => {},
    }
    if (self.prompt) |current| return prompt_shell.captureKey(self, ctx, current, key);
    self.notice.len = 0;
    const cmd = keymap.command(key) orelse {
        self.customer_cycle = null;
        return forwardKey(ctx, self.field(self.focus), key);
    };
    switch (cmd) {
        .suggest => {},
        else => self.customer_cycle = null,
    }
    switch (cmd) {
        .help => self.help = .open,
        .move => |m| try self.move(ctx, m),
        .item => |op| try self.editItems(ctx, op),
        .jump_to => |s| try self.setFocus(ctx, .{ .row = @min(section_rows[@backingInt(s)], self.rowCount() - 1) }),
        .next_problem => try self.nextProblem(ctx),
        .suggest => try self.choose(),
        .step_date => |days| {
            var arena = std.heap.ArenaAllocator.init(self.gpa);
            defer arena.deinit();
            const a = arena.allocator();
            const f = self.field(self.focus);
            switch (try date_step.step(a, fieldAt(self.focus), try value(a, f), days, self.lang)) {
                .not_a_date => return forwardKey(ctx, f, key),
                .at_limit => {},
                .becomes => |t| {
                    try setText(f, t);
                    self.markChanged();
                },
            }
        },
        .save_draft => try prompt_shell.openPath(self, ctx, .save_json),
        .save_pdf => try self.startPdfSave(ctx),
        .open_draft => try prompt_shell.confirmDiscard(self, ctx, .open),
        .new_invoice => try prompt_shell.confirmDiscard(self, ctx, .new),
        .save_seller_profile => files.saveSellerProfile(self, ctx.io),
        .quit => switch (self.draft_state) {
            .unsaved_changes => self.prompt = .{ .question = .quit },
            .saved => ctx.quit = true,
        },
    }
    ctx.consumeAndRedraw();
}

pub fn forwardKey(ctx: *vxfw.EventContext, f: *TextField, key: Key) anyerror!void {
    try f.handleEvent(ctx, .{ .key_press = key });
    ctx.consumeAndRedraw();
}

pub fn click(self: *Editor, ctx: *vxfw.EventContext, pos: Pos) Allocator.Error!void {
    if (self.prompt != null or self.help == .open or pos.row >= self.rowCount()) return;
    self.notice.len = 0;
    self.customer_cycle = null;
    try self.setFocus(ctx, pos);
    ctx.consumeAndRedraw();
}

fn onChange(ptr: ?*anyopaque, _: *vxfw.EventContext, _: []const u8) anyerror!void {
    const self: *Editor = @ptrCast(@alignCast(ptr.?));
    self.markChanged();
}

pub fn markChanged(self: *Editor) void {
    self.draft_state = .unsaved_changes;
    self.recovery_state = .changes_to_write;
}

fn startPdfSave(self: *Editor, ctx: *vxfw.EventContext) Allocator.Error!void {
    var arena = std.heap.ArenaAllocator.init(self.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const chk = try self.check(a);
    if (chk.problems.len == 0) return prompt_shell.openPath(self, ctx, .save_pdf);
    self.problem_scope = .all_fields;
    const first = chk.problems[0];
    self.setNotice(.failure, text.not_saved_because, .{ try form_check.location(a, sections, first.at, self.lang), first.msg });
    if (first.at) |at| try self.setFocus(ctx, at);
}

pub const stripExtension = paths.stripExtension;

pub fn setNotice(self: *Editor, kind: NoticeKind, comptime t: text.Text, args: anytype) void {
    const s = text.bufPrint(&self.notice.buf, self.lang, t, args);
    self.notice.len = s.len;
    self.notice.kind = kind;
}

pub fn setNoticeText(self: *Editor, kind: NoticeKind, s: []const u8) void {
    const n = @min(s.len, self.notice.buf.len);
    @memcpy(self.notice.buf[0..n], s[0..n]);
    self.notice.len = n;
    self.notice.kind = kind;
}

// ---------------------------------------------------------------- focus

/// Leaving a field marks it visited and tidies its text.
pub fn setFocus(self: *Editor, ctx: *vxfw.EventContext, pos: Pos) Allocator.Error!void {
    if (!std.meta.eql(pos, self.focus) and self.focus.row < self.rowCount()) try self.leave(self.focus);
    self.focus = pos;
    try ctx.requestFocus(self.field(pos).widget());
    var arena = std.heap.ArenaAllocator.init(self.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const f = try self.form(a);
    const line = screen.lineOf(try screen.lines(a, f, pos), f, pos);
    self.list.cursor = line;
    const line_above = line -| 1;
    if (line_above < self.list.scroll.top) {
        self.list.scroll.top = line_above;
        self.list.scroll.offset = 0;
    } else self.list.ensureScroll();
}

fn leave(self: *Editor, pos: Pos) Allocator.Error!void {
    self.visit(pos).* = .left;
    var arena = std.heap.ArenaAllocator.init(self.gpa);
    defer arena.deinit();
    const f = self.field(pos);
    var buf: [32]u8 = undefined;
    if (form_text.tidy(&buf, fieldAt(pos), try value(arena.allocator(), f), self.lang)) |tidied| try setText(f, tidied);
}

fn move(self: *Editor, ctx: *vxfw.EventContext, m: layout.Move) Allocator.Error!void {
    var arena = std.heap.ArenaAllocator.init(self.gpa);
    defer arena.deinit();
    const next = (try self.form(arena.allocator())).transition(self.focus, m);
    if (!std.meta.eql(next, self.focus)) try self.setFocus(ctx, next);
}

/// Shows all problems and focuses the next one after the focused field.
fn nextProblem(self: *Editor, ctx: *vxfw.EventContext) Allocator.Error!void {
    var arena = std.heap.ArenaAllocator.init(self.gpa);
    defer arena.deinit();
    const chk = try self.check(arena.allocator());
    self.problem_scope = .all_fields;
    const target = form_check.nextProblem(chk.problems, self.focus) orelse return self.setNotice(.info, text.no_problems, .{});
    if (target.at) |at| try self.setFocus(ctx, at) else self.setNoticeText(.failure, target.msg);
}

// ---------------------------------------------------------------- suggestions

fn choose(self: *Editor) Allocator.Error!void {
    var arena = std.heap.ArenaAllocator.init(self.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const f = self.field(self.focus);
    const current = trim(try value(a, f));
    const context: suggest.Context = .{
        .lang = self.lang,
        .today = self.today,
        .last_invoice_number = self.profile.lastInvoiceNumber,
        .issue_date = try value(a, &self.header[@backingInt(H.issue_date)]),
        .due_date = try value(a, &self.header[@backingInt(H.due_date)]),
    };
    switch (try suggest.suggest(a, fieldAt(self.focus), current, context)) {
        .text => |choice| {
            if (std.mem.eql(u8, choice, current)) return;
            try setText(f, choice);
            self.markChanged();
        },
        .customer => try self.chooseCustomer(current),
        .today_unknown => {},
        .no_choices => self.setNotice(.info, text.no_choices, .{}),
    }
}

fn chooseCustomer(self: *Editor, current: []const u8) Allocator.Error!void {
    const step = suggest.customerStep(self.customer_cycle, self.focus);
    switch (step.prefix) {
        .take_current => {
            self.customer_prefix.clearRetainingCapacity();
            try self.customer_prefix.appendSlice(self.gpa, current);
        },
        .keep => {},
    }
    var arena = std.heap.ArenaAllocator.init(self.gpa);
    defer arena.deinit();
    const matches = try zigferd.findCustomers(arena.allocator(), self.profile.customers, self.customer_prefix.items);
    if (matches.len == 0) return self.setNotice(.info, text.no_customers, .{});
    try loadParty(&self.buyer, matches[step.index % matches.len]);
    self.customer_cycle = .{ .pos = self.focus, .index = step.index };
    self.markChanged();
}

// ---------------------------------------------------------------- items

pub fn insertItem(self: *Editor, at: usize) Allocator.Error!*ItemRow {
    const r = self.spare.pop() orelse blk: {
        const r = try self.gpa.create(ItemRow);
        r.* = .{ .fields = undefined };
        for (&r.fields) |*f| f.* = self.newField();
        break :blk r;
    };
    errdefer self.spare.append(self.gpa, r) catch {};
    for (&r.fields) |*f| f.clearRetainingCapacity();
    r.visits = @splat(.untouched);
    try self.items.insert(self.gpa, at, r);
    return r;
}

fn removeItem(self: *Editor, i: usize) void {
    const r = self.items.orderedRemove(i);
    self.spare.append(self.gpa, r) catch {
        for (&r.fields) |*f| f.deinit();
        self.gpa.destroy(r);
    };
}

fn editItems(self: *Editor, ctx: *vxfw.EventContext, op: item_ops.Op) Allocator.Error!void {
    const p = item_ops.plan(.{
        .sections = sections,
        .count = self.items.items.len,
        .deleted_at = if (self.undo) |u| u.at else null,
    }, self.focus, op);
    var arena = std.heap.ArenaAllocator.init(self.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    switch (p.change) {
        .none => return,
        .insert_blank => |c| {
            const r = try self.insertItem(c.at);
            if (c.tax_rate_from) |from| {
                const rate = @backingInt(I.tax_rate);
                try setText(&r.fields[rate], try value(a, &self.items.items[from].fields[rate]));
            }
        },
        .insert_copy => |c| {
            const r = try self.insertItem(c.at);
            for (&r.fields, &self.items.items[c.of].fields) |*to, *from| try setText(to, try value(a, from));
        },
        .remove => |at| {
            if (self.undo) |u| try self.spare.append(self.gpa, u.row);
            self.undo = .{ .row = self.items.orderedRemove(at), .at = at };
            self.setNotice(.info, text.deleted_item, .{at + 1});
            self.focus = p.focus;
        },
        .restore => |at| {
            try self.items.insert(self.gpa, at, self.undo.?.row);
            self.undo = null;
            self.focus = p.focus;
        },
        .swap => |s| {
            try self.leave(self.focus);
            std.mem.swap(*ItemRow, &self.items.items[s.from], &self.items.items[s.to]);
            self.focus = p.focus;
        },
    }
    self.markChanged();
    try self.setFocus(ctx, p.focus);
}

// ---------------------------------------------------------------- tests

const Harness = struct {
    editor: *Editor,
    ctx: vxfw.EventContext,

    fn init() !Harness {
        return .{
            .editor = try Editor.create(std.testing.allocator),
            .ctx = .{ .io = std.testing.io, .alloc = std.testing.allocator, .cmds = .empty },
        };
    }

    fn deinit(h: *Harness) void {
        h.ctx.cmds.deinit(std.testing.allocator);
        h.editor.destroy();
    }

    /// Like the vxfw App: the editor captures first, then the focused field.
    fn press(h: *Harness, key: Key) !void {
        h.ctx.consume_event = false;
        try h.editor.captureKey(&h.ctx, key);
        if (h.ctx.consume_event or h.ctx.quit) return;
        const target = if (h.editor.prompt != null) &h.editor.prompt_field else h.editor.field(h.editor.focus);
        try target.handleEvent(&h.ctx, .{ .key_press = key });
    }

    fn typeText(h: *Harness, s: []const u8) !void {
        var it = (try std.unicode.Utf8View.init(s)).iterator();
        while (it.nextCodepointSlice()) |cp| {
            try h.press(.{ .codepoint = try std.unicode.utf8Decode(cp), .text = cp });
        }
    }

    fn fieldText(h: *Harness, a: Allocator, pos: Pos) ![]const u8 {
        return value(a, h.editor.field(pos));
    }
};

fn ctrl(c: u21) Key {
    return .{ .codepoint = c, .mods = .{ .ctrl = true } };
}

fn alt(c: u21) Key {
    return .{ .codepoint = c, .mods = .{ .alt = true } };
}

fn char(comptime c: u8) Key {
    return .{ .codepoint = c, .text = &.{c} };
}

const enter: Key = .{ .codepoint = Key.enter };
const ctrl_space: Key = .{ .codepoint = '@', .mods = .{ .ctrl = true } };

const valid_json =
    \\{ "invoiceNumber": "RE 1/2", "issueDate": "2024-01-01", "seller": {"name":"S"}, "buyer": {"name":"B"},
    \\  "items": [{"description":"a","quantity":1,"unitPrice":1,"taxRate":19}, {"description":"b","quantity":2,"unitPrice":1,"taxRate":19}] }
;

fn loadValid(h: *Harness, a: Allocator) !void {
    try h.editor.load(try zigferd.decodeJson(a, valid_json), "");
}

test "typing a complete invoice makes it valid" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var h = try Harness.init();
    defer h.deinit();

    try std.testing.expect((try h.editor.check(a)).invoice == null);
    try h.typeText("RE-1");
    try h.press(.{ .codepoint = Key.tab });
    try h.typeText("1.6.2024");
    try h.editor.setFocus(&h.ctx, .{ .row = seller_row });
    try h.typeText("Müller GmbH");
    try h.editor.setFocus(&h.ctx, .{ .row = buyer_row });
    try h.typeText("Kunde AG");
    try h.editor.setFocus(&h.ctx, .{ .row = items_row });
    for ([_][]const u8{ "Beratung", "10", "hur", "100,5", "19" }) |v| {
        try h.typeText(v);
        try h.press(enter);
    }

    const chk = try h.editor.check(a);
    try std.testing.expectEqual(@as(zigferd.Cents, 119595), chk.invoice.?.totals.grand_total);
    try std.testing.expectEqualStrings("Müller GmbH", chk.invoice.?.seller.name);
    try std.testing.expectEqual(DraftState.unsaved_changes, h.editor.draft_state);
    // Leaving a field tidies it.
    try std.testing.expectEqualStrings("2024-06-01", try h.fieldText(a, .{ .row = @backingInt(H.issue_date) }));
    try std.testing.expectEqualStrings("HUR", try h.fieldText(a, .{ .row = items_row, .col = @backingInt(I.unit) }));
    try std.testing.expectEqualStrings("100.50", try h.fieldText(a, .{ .row = items_row, .col = @backingInt(I.unit_price) }));
}

test "problems of untouched fields stay hidden until saving" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var h = try Harness.init();
    defer h.deinit();

    var chk = try h.editor.check(a);
    try std.testing.expect(chk.problems.len >= 6);
    for (chk.problems) |p| try std.testing.expectEqual(Visibility.hidden, h.editor.visibility(p));

    // Leaving the empty invoice number shows its problem, only that one.
    try h.press(enter);
    chk = try h.editor.check(a);
    var shown: usize = 0;
    for (chk.problems) |p| shown += switch (h.editor.visibility(p)) {
        .shown => 1,
        .hidden => 0,
    };
    try std.testing.expectEqual(@as(usize, 1), shown);
    try std.testing.expect(h.editor.shownProblemAt(chk, .{ .row = @backingInt(H.number) }) != null);

    try h.press(ctrl('p'));
    try std.testing.expect(h.editor.prompt == null);
    try std.testing.expectEqual(Pos{ .row = @backingInt(H.number) }, h.editor.focus);
    try std.testing.expectEqual(NoticeKind.failure, h.editor.notice.kind);
    for (chk.problems) |p| try std.testing.expectEqual(Visibility.shown, h.editor.visibility(p));
}

test "every problem points at its field" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var h = try Harness.init();
    defer h.deinit();
    h.editor.lang = .de;

    try h.editor.load(try zigferd.decodeJson(a,
        \\{ "invoiceNumber": "1", "issueDate": "2024-01-01", "seller": {"name":"S", "country":"Deutschland"}, "buyer": {"name":"B"},
        \\  "items": [{"description":"a","quantity":1,"unitPrice":1}, {"description":"b","quantity":1,"unit":"piece","unitPrice":1,"taxRate":0}] }
    ), "x");
    try h.editor.setFocus(&h.ctx, .{ .row = items_row, .col = @backingInt(I.quantity) });
    try h.typeText("x");
    const chk = try h.editor.check(a);
    const expected = [_]struct { Pos, []const u8 }{
        .{ .{ .row = seller_row + @backingInt(P.country) }, catalog.message(error.InvalidSellerCountry, .de) },
        .{ .{ .row = items_row, .col = @backingInt(I.quantity) }, "Keine Zahl." },
        .{ .{ .row = items_row, .col = @backingInt(I.tax_rate) }, catalog.message(error.MissingTaxRate, .de) },
        .{ .{ .row = items_row + 1, .col = @backingInt(I.unit) }, catalog.message(error.InvalidUnit, .de) },
    };
    try std.testing.expectEqual(expected.len, chk.problems.len);
    for (expected, chk.problems) |e, p| {
        try std.testing.expectEqual(e[0], p.at.?);
        try std.testing.expectEqualStrings(e[1], p.msg);
    }
    // Quantity is not a number, so the first line has no net yet.
    try std.testing.expectEqual(@as(?zigferd.Cents, null), chk.nets[0]);

    try h.editor.setFocus(&h.ctx, .{ .row = 0 });
    try h.press(.{ .codepoint = Key.f8 });
    try std.testing.expectEqual(expected[0][0], h.editor.focus);
    try h.press(.{ .codepoint = Key.f8 });
    try std.testing.expectEqual(expected[1][0], h.editor.focus);
}

test "line nets are known before the invoice is complete" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var h = try Harness.init();
    defer h.deinit();
    try loadValid(&h, a);
    h.editor.buyer[0].clearRetainingCapacity();
    // Neither a description nor a VAT rate is needed for a line's net.
    try setText(&h.editor.items.items[1].fields[@backingInt(I.description)], "");
    try setText(&h.editor.items.items[1].fields[@backingInt(I.tax_rate)], "");
    const chk = try h.editor.check(a);
    try std.testing.expect(chk.invoice == null);
    try std.testing.expectEqual(@as(?zigferd.Cents, 200), chk.nets[1]);
    // The line without a VAT rate counts with its net only.
    try std.testing.expectEqual(@as(zigferd.Cents, 300), chk.totals.line_total);
    try std.testing.expectEqual(@as(zigferd.Cents, 319), chk.totals.grand_total);
}

test "items can be added, deleted, restored, moved and duplicated" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var h = try Harness.init();
    defer h.deinit();
    try loadValid(&h, a);
    try h.editor.setFocus(&h.ctx, .{ .row = items_row });

    try h.press(ctrl('n'));
    try std.testing.expectEqual(@as(usize, 3), h.editor.items.items.len);
    try std.testing.expectEqual(items_row + 1, h.editor.focus.row);
    try std.testing.expectEqualStrings("19", try h.fieldText(a, .{ .row = items_row + 1, .col = @backingInt(I.tax_rate) }));
    try h.press(ctrl('d'));
    try std.testing.expectEqual(@as(usize, 2), h.editor.items.items.len);

    try h.editor.setFocus(&h.ctx, .{ .row = items_row });
    try h.press(ctrl('d'));
    try std.testing.expectEqualStrings("b", try h.fieldText(a, .{ .row = items_row }));
    try h.press(ctrl('z'));
    try std.testing.expectEqualStrings("a", try h.fieldText(a, .{ .row = items_row }));
    try std.testing.expectEqual(Pos{ .row = items_row }, h.editor.focus);

    try h.press(.{ .codepoint = Key.down, .mods = .{ .alt = true } });
    try std.testing.expectEqualStrings("b", try h.fieldText(a, .{ .row = items_row }));
    try std.testing.expectEqualStrings("a", try h.fieldText(a, .{ .row = items_row + 1 }));
    try std.testing.expectEqual(Pos{ .row = items_row + 1 }, h.editor.focus);

    try h.press(alt('c'));
    try std.testing.expectEqual(@as(usize, 3), h.editor.items.items.len);
    try std.testing.expectEqualStrings("a", try h.fieldText(a, .{ .row = items_row + 2 }));
    try std.testing.expectEqual(items_row + 2, h.editor.focus.row);
}

test "Ctrl-Space suggests values" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var h = try Harness.init();
    defer h.deinit();
    h.editor.lang = .de;
    h.editor.today = .{ .year = 2026, .month = 12, .day = 5 };
    h.editor.profile = .{
        .lastInvoiceNumber = "RE-2026-0041",
        .customers = &.{ .{ .name = "Kunde AG", .city = "Köln" }, .{ .name = "Beta GmbH" }, .{ .name = "Kiosk", .city = "Bonn" } },
    };

    try h.press(ctrl_space);
    try std.testing.expectEqualStrings("RE-2026-0042", try h.fieldText(a, .{ .row = @backingInt(H.number) }));

    try h.editor.setFocus(&h.ctx, .{ .row = @backingInt(H.issue_date) });
    try h.press(ctrl_space);
    try std.testing.expectEqualStrings("05.12.2026", try h.fieldText(a, .{ .row = @backingInt(H.issue_date) }));
    try h.press(char('+'));
    try std.testing.expectEqualStrings("06.12.2026", try h.fieldText(a, .{ .row = @backingInt(H.issue_date) }));

    try h.editor.setFocus(&h.ctx, .{ .row = @backingInt(H.due_date) });
    try h.press(ctrl_space);
    try std.testing.expectEqualStrings("+14", try h.fieldText(a, .{ .row = @backingInt(H.due_date) }));
    try h.press(char('-'));
    try std.testing.expectEqualStrings("+13", try h.fieldText(a, .{ .row = @backingInt(H.due_date) }));
    try h.editor.setFocus(&h.ctx, .{ .row = @backingInt(H.note) });
    try h.press(ctrl_space);
    try std.testing.expectEqualStrings("Zahlbar innerhalb von 13 Tagen ohne Abzug.", try h.fieldText(a, .{ .row = @backingInt(H.note) }));
    try h.press(ctrl_space);
    try std.testing.expectEqualStrings("Zahlbar bis 19.12.2026 ohne Abzug.", try h.fieldText(a, .{ .row = @backingInt(H.note) }));

    try h.editor.setFocus(&h.ctx, .{ .row = buyer_row });
    try h.typeText("K");
    try h.press(ctrl_space);
    try std.testing.expectEqualStrings("Kunde AG", try h.fieldText(a, .{ .row = buyer_row }));
    try std.testing.expectEqualStrings("Köln", try h.fieldText(a, .{ .row = buyer_row + @backingInt(P.city) }));
    try h.press(ctrl_space);
    try std.testing.expectEqualStrings("Kiosk", try h.fieldText(a, .{ .row = buyer_row }));
    try std.testing.expectEqualStrings("Bonn", try h.fieldText(a, .{ .row = buyer_row + @backingInt(P.city) }));

    try h.editor.setFocus(&h.ctx, .{ .row = items_row, .col = @backingInt(I.tax_rate) });
    for ([_][]const u8{ "19", "7", "0", "19" }) |rate| {
        try h.press(ctrl_space);
        try std.testing.expectEqualStrings(rate, try h.fieldText(a, h.editor.focus));
    }
    try h.editor.setFocus(&h.ctx, .{ .row = items_row, .col = @backingInt(I.unit) });
    try h.press(ctrl_space);
    try h.press(ctrl_space);
    try std.testing.expectEqualStrings("HUR", try h.fieldText(a, h.editor.focus));
}

test "a new invoice starts from the profile" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var h = try Harness.init();
    defer h.deinit();
    h.editor.today = .{ .year = 2027, .month = 1, .day = 2 };
    h.editor.profile = .{ .seller = .{ .name = "Muster GmbH", .country = "AT" }, .lastInvoiceNumber = "RE-2026-0041" };
    try h.editor.prefill();
    try std.testing.expectEqualStrings("RE-2027-0001", try h.fieldText(a, .{ .row = @backingInt(H.number) }));
    try std.testing.expectEqualStrings("2027-01-02", try h.fieldText(a, .{ .row = @backingInt(H.issue_date) }));
    try std.testing.expectEqualStrings("EUR", try h.fieldText(a, .{ .row = @backingInt(H.currency) }));
    try std.testing.expectEqualStrings("Muster GmbH", try h.fieldText(a, .{ .row = seller_row }));
    try std.testing.expectEqualStrings("AT", try h.fieldText(a, .{ .row = buyer_row + @backingInt(P.country) }));
    try std.testing.expectEqual(DraftState.saved, h.editor.draft_state);
}

test "the save prompt proposes a path from the invoice number" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var h = try Harness.init();
    defer h.deinit();
    try loadValid(&h, arena.allocator());
    try h.press(ctrl('p'));
    try std.testing.expectEqual(Prompt{ .path = .save_pdf }, h.editor.prompt.?);
    try std.testing.expectEqualStrings("RE_1_2.pdf", try value(arena.allocator(), &h.editor.prompt_field));
    try h.press(.{ .codepoint = Key.escape });
    try std.testing.expect(h.editor.prompt == null);
}

test "the path prompt takes Ctrl keys and pasted text" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var h = try Harness.init();
    defer h.deinit();
    try h.press(ctrl('s'));
    try h.press(ctrl('u'));
    // What a terminal with the kitty keyboard protocol sends around a paste.
    try h.press(.{ .codepoint = Key.left_control, .mods = .{ .ctrl = true } });
    try h.press(.{ .codepoint = 'v', .mods = .{ .ctrl = true, .shift = true } });
    try h.typeText("out/draft.json");
    try std.testing.expectEqual(Prompt{ .path = .save_json }, h.editor.prompt.?);
    try std.testing.expectEqualStrings("out/draft.json", try value(arena.allocator(), &h.editor.prompt_field));
    try h.press(.{ .codepoint = Key.escape });
    try std.testing.expect(h.editor.prompt == null);
    try h.press(ctrl('o'));
    try h.press(ctrl('c'));
    try std.testing.expect(h.editor.prompt == null and !h.ctx.quit);
}

test "a paste marker split after ESC goes into the prompt" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var h = try Harness.init();
    defer h.deinit();
    try h.press(ctrl('o'));
    // ESC and "[200~" from separate reads, then the text with a newline.
    for ("\x1b[200~RE-1.json\r\x1b[201~") |c| {
        const s: []const u8 = &.{c};
        const key: Key = switch (c) {
            0x1b => .{ .codepoint = Key.escape },
            '\r' => .{ .codepoint = Key.enter },
            else => .{ .codepoint = c, .text = s },
        };
        h.ctx.consume_event = false;
        try h.editor.receiveKey(&h.ctx, key);
        if (!h.ctx.consume_event) {
            try (if (h.editor.prompt != null) &h.editor.prompt_field else h.editor.field(h.editor.focus)).handleEvent(&h.ctx, .{ .key_press = key });
        }
    }
    try std.testing.expectEqual(Paste.none, h.editor.input.paste);
    try std.testing.expect(h.editor.input.held == null);
    try std.testing.expectEqual(Prompt{ .path = .open }, h.editor.prompt.?);
    try std.testing.expectEqualStrings("RE-1.json", try value(arena.allocator(), &h.editor.prompt_field));

    // A real Escape still closes the prompt, once the wait is over.
    try h.editor.receiveKey(&h.ctx, .{ .codepoint = Key.escape });
    try std.testing.expect(h.editor.prompt != null);
    try h.editor.flushEscape(&h.ctx);
    try std.testing.expect(h.editor.prompt == null);

    // Escape followed by something else: both apply.
    try h.press(ctrl('o'));
    try h.editor.receiveKey(&h.ctx, .{ .codepoint = Key.escape });
    try h.editor.receiveKey(&h.ctx, .{ .codepoint = '[', .text = "[" });
    try h.editor.receiveKey(&h.ctx, char('x'));
    try std.testing.expect(h.editor.prompt == null and h.editor.input.held == null);
}

test "quitting with unsaved changes asks first" {
    var h = try Harness.init();
    defer h.deinit();
    try h.typeText("x");
    try h.press(ctrl('q'));
    try std.testing.expect(!h.ctx.quit);
    try h.press(char('n'));
    try std.testing.expect(!h.ctx.quit and h.editor.prompt == null);
    try h.press(ctrl('q'));
    try h.press(char('j'));
    try std.testing.expect(h.ctx.quit);
}

test "Ctrl-C quits, twice also with unsaved changes" {
    var clean = try Harness.init();
    defer clean.deinit();
    try clean.press(ctrl('c'));
    try std.testing.expect(clean.ctx.quit);

    var h = try Harness.init();
    defer h.deinit();
    try h.typeText("x");
    try h.press(ctrl('c'));
    try std.testing.expect(!h.ctx.quit);
    try std.testing.expectEqual(Prompt{ .question = .quit }, h.editor.prompt.?);
    try h.press(ctrl('c'));
    try std.testing.expect(h.ctx.quit);
}

test "a new invoice asks before discarding changes" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var h = try Harness.init();
    defer h.deinit();
    try h.typeText("x");
    try h.press(alt('n'));
    try std.testing.expectEqual(Prompt{ .question = .{ .discard = .new } }, h.editor.prompt.?);
    try h.press(char('n'));
    try std.testing.expectEqualStrings("x", try h.fieldText(arena.allocator(), .{ .row = 0 }));
    try h.press(alt('n'));
    try h.press(char('y'));
    try std.testing.expectEqualStrings("", try h.fieldText(arena.allocator(), .{ .row = 0 }));
    try std.testing.expectEqual(DraftState.saved, h.editor.draft_state);
}

test {
    _ = files;
    _ = view;
}

test "tab from the VAT rate leads into the item's period, which reaches the draft" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var h = try Harness.init();
    defer h.deinit();
    try loadValid(&h, a);

    try h.editor.setFocus(&h.ctx, .{ .row = items_row, .col = @backingInt(I.tax_rate) });
    try h.press(enter);
    try h.typeText("1.1.2024");
    try h.press(enter);
    try h.typeText("31.1.2024");
    try h.press(enter);
    try std.testing.expectEqual(Pos{ .row = items_row + 1 }, h.editor.focus);

    const d = try h.editor.draft(a);
    try std.testing.expectEqualStrings("2024-01-01", d.items[0].periodStart);
    try std.testing.expectEqualStrings("2024-01-31", d.items[0].periodEnd);
    const line = (try h.editor.check(a)).invoice.?.lines[0];
    try std.testing.expectEqual(zigferd.Date{ .year = 2024, .month = 1, .day = 31 }, line.period.?.end().?);
}
