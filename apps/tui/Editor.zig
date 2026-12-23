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
/// Fields the user has left once; only their problems are shown until
/// `show_all`.
header_visited: [header_fields.len]bool = @splat(false),
seller_visited: [party_len]bool = @splat(false),
buyer_visited: [party_len]bool = @splat(false),
/// Show the problems of untouched fields too: after a save attempt, F8 or
/// loading a draft.
show_all: bool = false,
items: std.ArrayList(*ItemRow) = .empty,
/// Deleted rows are kept until `destroy`: the focus handler may still hold
/// a widget pointing at them.
spare: std.ArrayList(*ItemRow) = .empty,
/// The last deleted line item, for Ctrl-Z.
undo: ?struct { row: *ItemRow, at: usize } = null,
focus: Pos = .{ .row = 0 },
list: vxfw.ListView = .{ .children = .{ .slice = &.{} }, .draw_cursor = false },
help_open: bool = false,
/// Changes that are not in a saved draft yet. Writing a PDF saves the draft
/// next to it; a PDF alone cannot be edited again.
dirty: bool = false,
/// Changes that are not in the recovery file yet.
unrecovered: bool = false,
/// Files are read and written relative to this directory.
dir: std.Io.Dir = .cwd(),
/// Where unsaved changes are autosaved; empty disables autosave.
recovery_path: std.ArrayList(u8) = .empty,
/// File path without extension that saves default to, e.g. `invoices/RE-1`.
stem: std.ArrayList(u8) = .empty,
prompt: ?PromptKind = null,
/// The save that waits for the answer to `.overwrite`.
pending_save: SaveKind = .json,
/// What to do once `.discard` is answered with yes.
after_discard: enum { new, open } = .new,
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
/// Inside a bracketed paste: Enter, Tab and Esc are text, not commands.
pasting: bool = false,
/// An Escape held back, and what followed it: libvaxis reports `ESC [200~`
/// split over two reads (WSL in Windows Terminal) as Escape plus typed keys.
esc: ?struct { len: u3 = 0, buf: [5]u8 = undefined } = null,
esc_timer: EscTimer = .{},
/// Ctrl-Space on the buyer name steps through the customers matching what
/// was typed before the first press.
customer_cycle: ?struct { pos: Pos, index: usize } = null,
customer_prefix: std.ArrayList(u8) = .empty,

pub const ItemRow = struct {
    fields: [item_fields.len]TextField,
    visited: [item_fields.len]bool = @splat(false),
};

pub const Pos = layout.Pos;

pub const PromptKind = enum { save_pdf, save_json, open, quit, overwrite, restore, discard };
pub const SaveKind = enum { pdf, json };

pub const Notice = struct {
    buf: [300]u8 = undefined,
    len: usize = 0,
    is_error: bool = false,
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

pub const header_fields = [_]catalog.Field{ .invoice_number, .issue_date, .due_date, .currency, .buyer_reference, .order_reference, .contract_reference, .period_start, .period_end, .note };
pub const H = enum { number, issue_date, due_date, currency, buyer_reference, order_reference, contract_reference, period_start, period_end, note };
pub const party_len = 7;
pub const seller_fields = [party_len]catalog.Field{ .seller_name, .seller_street, .seller_zip, .seller_city, .seller_country, .seller_vat_id, .seller_email };
pub const buyer_fields = [party_len]catalog.Field{ .buyer_name, .buyer_street, .buyer_zip, .buyer_city, .buyer_country, .buyer_vat_id, .buyer_email };
pub const P = enum { name, street, zip, city, country, vat_id, email };
pub const item_fields = [_]catalog.Field{ .item_description, .item_quantity, .item_unit, .item_unit_price, .item_tax_rate, .item_period_start, .item_period_end };
pub const I = enum { description, quantity, unit, unit_price, tax_rate, period_start, period_end };
pub const table_cols = @backingInt(I.period_start);

pub const seller_row = header_fields.len;
pub const buyer_row = seller_row + party_len;
pub const items_row = buyer_row + party_len;
pub const section_rows = [_]usize{ 0, seller_row, buyer_row, items_row };

pub fn create(gpa: Allocator) Allocator.Error!*Editor {
    const self = try gpa.create(Editor);
    self.* = .{
        .gpa = gpa,
        .header = undefined,
        .seller = undefined,
        .buyer = undefined,
        .prompt_field = .{ .buf = .init(gpa), .userdata = self, .onSubmit = onPromptSubmit },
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
    if (pos.row < seller_row) return header_fields[pos.row];
    if (pos.row < buyer_row) return seller_fields[pos.row - seller_row];
    if (pos.row < items_row) return buyer_fields[pos.row - buyer_row];
    return item_fields[pos.col];
}

pub fn field(self: *Editor, pos: Pos) *TextField {
    if (pos.row < seller_row) return &self.header[pos.row];
    if (pos.row < buyer_row) return &self.seller[pos.row - seller_row];
    if (pos.row < items_row) return &self.buyer[pos.row - buyer_row];
    return &self.items.items[pos.row - items_row].fields[pos.col];
}

fn visited(self: *Editor, pos: Pos) *bool {
    if (pos.row < seller_row) return &self.header_visited[pos.row];
    if (pos.row < buyer_row) return &self.seller_visited[pos.row - seller_row];
    if (pos.row < items_row) return &self.buyer_visited[pos.row - buyer_row];
    return &self.items.items[pos.row - items_row].visited[pos.col];
}

pub fn rowCount(self: *const Editor) usize {
    return items_row + self.items.items.len;
}

pub fn form(self: *const Editor, a: Allocator) Allocator.Error!layout.Form {
    const items = try a.alloc(layout.Item, self.items.items.len);
    for (self.items.items, items) |r, *out| {
        const start = &r.fields[@backingInt(I.period_start)];
        const end = &r.fields[@backingInt(I.period_end)];
        out.* = .{ .has_period = start.buf.realLength() > 0 or end.buf.realLength() > 0 };
    }
    return .{
        .seller_row = seller_row,
        .buyer_row = buyer_row,
        .items_row = items_row,
        .table_cols = table_cols,
        .item_cols = item_fields.len,
        .items = items,
    };
}

fn isDateField(f: catalog.Field) bool {
    return switch (f) {
        .issue_date, .due_date, .period_start, .period_end, .item_period_start, .item_period_end => true,
        else => false,
    };
}

/// How a number field is shown once the user leaves it.
pub fn numberStyle(self: *const Editor, f: catalog.Field) ?catalog.NumberStyle {
    const comma = self.lang == .de;
    return switch (f) {
        .item_quantity, .item_tax_rate => .{ .decimal_comma = comma, .min_decimals = 0 },
        .item_unit_price => .{ .decimal_comma = comma, .min_decimals = 2 },
        else => null,
    };
}

pub fn formatAmount(self: *const Editor, buf: *[32]u8, v: i64, min_decimals: u2) []const u8 {
    return catalog.formatHundredths(buf, v, .{ .decimal_comma = self.lang == .de, .min_decimals = min_decimals });
}

pub fn formatDate(self: *const Editor, buf: *[10]u8, d: Date) []const u8 {
    return switch (self.lang) {
        .de => d.ddmmyyyy(buf),
        .en => d.iso8601(buf),
    };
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

/// Fills the form from a draft. `stem` is the path saves default to.
pub fn load(self: *Editor, d: zigferd.Draft, stem: []const u8) Allocator.Error!void {
    self.stem.clearRetainingCapacity();
    try self.stem.appendSlice(self.gpa, stem);
    const header_values = [_][]const u8{ d.invoiceNumber, d.issueDate, d.dueDate, d.currency, d.buyerReference, d.orderReference, d.contractReference, d.billingPeriodStart, d.billingPeriodEnd, d.note };
    for (&self.header, header_values) |*f, v| try setText(f, v);
    try loadParty(&self.seller, d.seller);
    try loadParty(&self.buyer, d.buyer);

    while (self.items.items.len > 0) self.removeItem(self.items.items.len - 1);
    for (d.items) |item| {
        const r = try self.insertItem(self.items.items.len);
        var buf: [32]u8 = undefined;
        try setText(&r.fields[@backingInt(I.description)], item.description);
        try setText(&r.fields[@backingInt(I.unit)], item.unit);
        try setText(&r.fields[@backingInt(I.period_start)], item.periodStart);
        try setText(&r.fields[@backingInt(I.period_end)], item.periodEnd);
        const numbers = [_]struct { I, ?f64 }{ .{ .quantity, item.quantity }, .{ .unit_price, item.unitPrice }, .{ .tax_rate, item.taxRate } };
        for (numbers) |n| {
            const v = n[1] orelse continue;
            const style = self.numberStyle(item_fields[@backingInt(n[0])]).?;
            const s = if (catalog.toHundredths(v)) |h| catalog.formatHundredths(&buf, h, style) else "";
            try setText(&r.fields[@backingInt(n[0])], s);
        }
    }
    if (self.items.items.len == 0) _ = try self.insertItem(0);
    // A loaded draft was typed before: show everything that is still wrong.
    self.show_all = true;
}

pub fn loadParty(fields: *[party_len]TextField, p: zigferd.DraftParty) Allocator.Error!void {
    const values = [_][]const u8{ p.name, p.street, p.zip, p.city, p.country, p.vatId, p.email };
    for (fields, values) |*f, v| try setText(f, v);
}

/// Empties the form: one blank line item, no file.
pub fn clear(self: *Editor) Allocator.Error!void {
    for (&self.header) |*f| f.clearRetainingCapacity();
    for (&self.seller) |*f| f.clearRetainingCapacity();
    for (&self.buyer) |*f| f.clearRetainingCapacity();
    self.header_visited = @splat(false);
    self.seller_visited = @splat(false);
    self.buyer_visited = @splat(false);
    while (self.items.items.len > 0) self.removeItem(self.items.items.len - 1);
    if (self.undo) |u| try self.spare.append(self.gpa, u.row);
    self.undo = null;
    _ = try self.insertItem(0);
    self.stem.clearRetainingCapacity();
    self.show_all = false;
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
    self.dirty = false;
    self.unrecovered = false;
}

// ---------------------------------------------------------------- draft

/// Text as typed; the strings in the result are allocated in `a`.
pub fn draft(self: *const Editor, a: Allocator) error{ OutOfMemory, NotANumber }!zigferd.Draft {
    return self.draftWith(a, null);
}

/// Like `draft`, but a number field that is not a number becomes blank and
/// its position is added to `bad`.
pub fn draftWith(self: *const Editor, a: Allocator, bad: ?*std.ArrayList(Pos)) error{ OutOfMemory, NotANumber }!zigferd.Draft {
    const items = try a.alloc(zigferd.DraftItem, self.items.items.len);
    for (self.items.items, items, 0..) |r, *out, i| {
        const f = &r.fields;
        var nums: [3]?f64 = undefined;
        for ([_]I{ .quantity, .unit_price, .tax_rate }, &nums) |col, *n| {
            n.* = number(try value(a, &f[@backingInt(col)])) catch blk: {
                const list = bad orelse return error.NotANumber;
                try list.append(a, .{ .row = items_row + i, .col = @backingInt(col) });
                break :blk null;
            };
        }
        out.* = .{
            .description = try value(a, &f[@backingInt(I.description)]),
            .unit = try value(a, &f[@backingInt(I.unit)]),
            .quantity = nums[0],
            .unitPrice = nums[1],
            .taxRate = nums[2],
            .periodStart = try value(a, &f[@backingInt(I.period_start)]),
            .periodEnd = try value(a, &f[@backingInt(I.period_end)]),
        };
    }
    const h = &self.header;
    return .{
        .invoiceNumber = try value(a, &h[@backingInt(H.number)]),
        .issueDate = try value(a, &h[@backingInt(H.issue_date)]),
        .dueDate = try value(a, &h[@backingInt(H.due_date)]),
        .currency = try value(a, &h[@backingInt(H.currency)]),
        .buyerReference = try value(a, &h[@backingInt(H.buyer_reference)]),
        .orderReference = try value(a, &h[@backingInt(H.order_reference)]),
        .contractReference = try value(a, &h[@backingInt(H.contract_reference)]),
        .billingPeriodStart = try value(a, &h[@backingInt(H.period_start)]),
        .billingPeriodEnd = try value(a, &h[@backingInt(H.period_end)]),
        .note = try value(a, &h[@backingInt(H.note)]),
        .seller = try party(a, &self.seller),
        .buyer = try party(a, &self.buyer),
        .items = items,
    };
}

/// The draft even if number fields hold text, for the recovery file.
pub fn draftLenient(self: *const Editor, a: Allocator) Allocator.Error!zigferd.Draft {
    var ignored: std.ArrayList(Pos) = .empty;
    return self.draftWith(a, &ignored) catch |e| switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.NotANumber => unreachable,
    };
}

pub fn party(a: Allocator, f: *const [party_len]TextField) Allocator.Error!zigferd.DraftParty {
    return .{
        .name = try value(a, &f[@backingInt(P.name)]),
        .street = try value(a, &f[@backingInt(P.street)]),
        .zip = try value(a, &f[@backingInt(P.zip)]),
        .city = try value(a, &f[@backingInt(P.city)]),
        .country = try value(a, &f[@backingInt(P.country)]),
        .vatId = try value(a, &f[@backingInt(P.vat_id)]),
        .email = try value(a, &f[@backingInt(P.email)]),
    };
}

/// Accepts a decimal comma. Blank is null, like an absent JSON field.
fn number(s: []const u8) error{NotANumber}!?f64 {
    const t = trim(s);
    if (t.len == 0) return null;
    var buf: [64]u8 = undefined;
    if (t.len > buf.len) return error.NotANumber;
    for (t, buf[0..t.len]) |c, *o| o.* = if (c == ',') '.' else c;
    const v = std.fmt.parseFloat(f64, buf[0..t.len]) catch return error.NotANumber;
    if (!std.math.isFinite(v)) return error.NotANumber;
    return v;
}

pub const Problem = struct { at: ?Pos, msg: []const u8 };

pub const Check = struct {
    /// Set once there are no problems.
    invoice: ?zigferd.Invoice,
    /// In form order; problems not about one field come last.
    problems: []const Problem,
    /// Net amount of each line item whose quantity and unit price are valid.
    nets: []const ?zigferd.Cents,
    /// Over the lines whose amounts are known; the invoice's once complete.
    totals: zigferd.Totals,
    /// The currency as it will be on the invoice.
    currency: []const u8,
};

pub fn check(self: *const Editor, a: Allocator) Allocator.Error!Check {
    var bad: std.ArrayList(Pos) = .empty;
    const d = self.draftWith(a, &bad) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.NotANumber => unreachable,
    };
    var problems: std.ArrayList(Problem) = .empty;
    for (bad.items) |p| try problems.append(a, .{ .at = p, .msg = text.not_a_number.in(self.lang) });
    for (try zigferd.check(a, d)) |p| {
        const at = problemPos(p);
        // A field that is not a number is also reported as missing.
        if (at) |pos| if (containsPos(bad.items, pos)) continue;
        try problems.append(a, .{ .at = at, .msg = catalog.message(p.err, self.lang) });
    }
    std.mem.sort(Problem, problems.items, {}, problemBefore);

    const nets = try a.alloc(?zigferd.Cents, d.items.len);
    for (d.items, nets) |item, *n| {
        n.* = zigferd.itemNet(item) catch null;
    }
    const invoice: ?zigferd.Invoice = if (problems.items.len > 0) null else zigferd.parse(a, d, null) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => null,
    };
    const currency = trim(d.currency);
    return .{
        .invoice = invoice,
        .problems = problems.items,
        .nets = nets,
        .totals = if (invoice) |inv| inv.totals else try zigferd.itemTotals(a, d.items),
        .currency = if (currency.len == 0) "EUR" else try std.ascii.allocUpperString(a, currency),
    };
}

fn containsPos(list: []const Pos, pos: Pos) bool {
    for (list) |p| if (std.meta.eql(p, pos)) return true;
    return false;
}

fn problemBefore(_: void, x: Problem, y: Problem) bool {
    const p = x.at orelse return false;
    const q = y.at orelse return true;
    return posBefore(p, q);
}

fn posBefore(p: Pos, q: Pos) bool {
    return p.row < q.row or (p.row == q.row and p.col < q.col);
}

fn problemPos(p: zigferd.Problem) ?Pos {
    const f = catalog.problemField(p.err) orelse return null;
    if (std.mem.indexOfScalar(catalog.Field, &header_fields, f)) |i| return .{ .row = i };
    if (std.mem.indexOfScalar(catalog.Field, &seller_fields, f)) |i| return .{ .row = seller_row + i };
    if (std.mem.indexOfScalar(catalog.Field, &buyer_fields, f)) |i| return .{ .row = buyer_row + i };
    const col = std.mem.indexOfScalar(catalog.Field, &item_fields, f).?;
    return .{ .row = items_row + (p.item orelse 0), .col = col };
}

/// Problems of untouched fields stay hidden until the first save attempt.
pub fn isShown(self: *Editor, p: Problem) bool {
    if (self.show_all) return true;
    const at = p.at orelse return false;
    return self.visited(at).*;
}

pub fn shownProblemAt(self: *Editor, chk: Check, pos: Pos) ?Problem {
    for (chk.problems) |p| {
        if (p.at) |at| if (std.meta.eql(at, pos) and self.isShown(p)) return p;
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
            self.pasting = true;
            ctx.consume_event = true;
        },
        .paste_end => {
            self.pasting = false;
            ctx.consume_event = true;
        },
        else => {},
    }
}

const paste_start = "[200~";
const paste_end = "[201~";

/// Keys as libvaxis reports them: holds an Escape back until it is clear
/// whether it starts a paste marker.
pub fn receiveKey(self: *Editor, ctx: *vxfw.EventContext, key: Key) anyerror!void {
    if (self.esc) |*e| {
        const c = typedChar(key);
        const want_start = c == paste_start[e.len] and std.mem.eql(u8, e.buf[0..e.len], paste_start[0..e.len]);
        const want_end = c == paste_end[e.len] and std.mem.eql(u8, e.buf[0..e.len], paste_end[0..e.len]);
        if (want_start or want_end) {
            e.buf[e.len] = c.?;
            e.len += 1;
            if (e.len == paste_start.len) {
                self.esc = null;
                self.pasting = want_start;
            }
            ctx.consume_event = true;
            return;
        }
        try self.flushEscape(ctx);
        return self.captureKey(ctx, key);
    }
    if (key.matches(Key.escape, .{})) {
        self.esc = .{};
        ctx.consume_event = true;
        return ctx.tick(esc_ms, self.esc_timer.widget());
    }
    return self.captureKey(ctx, key);
}

/// Applies a held-back Escape and the keys that followed it.
pub fn flushEscape(self: *Editor, ctx: *vxfw.EventContext) anyerror!void {
    const e = self.esc orelse return;
    self.esc = null;
    try self.captureKey(ctx, .{ .codepoint = Key.escape });
    for (0..e.len) |i| {
        const s = paste_start[i .. i + 1]; // same bytes as e.buf[i]
        try self.captureKey(ctx, .{ .codepoint = s[0], .text = s });
    }
    ctx.redraw = true;
}

fn isCtrlSpace(key: Key) bool {
    // Terminals without the kitty keyboard protocol send NUL, i.e. Ctrl-@.
    return key.matches(Key.space, .{ .ctrl = true }) or key.matches('@', .{ .ctrl = true });
}

/// The character typed without Ctrl or Alt, if it is one byte.
fn typedChar(key: Key) ?u8 {
    if (key.mods.ctrl or key.mods.alt) return null;
    const t = key.text orelse return null;
    return if (t.len == 1) t[0] else null;
}

/// Form-level keys; all other keys go on to the focused `TextField`.
pub fn captureKey(self: *Editor, ctx: *vxfw.EventContext, key: Key) anyerror!void {
    if (self.help_open) {
        self.help_open = false;
        return ctx.consumeAndRedraw();
    }
    if (self.pasting) {
        const target = if (self.prompt != null) &self.prompt_field else self.field(self.focus);
        if (key.matches(Key.enter, .{}) or key.matches(Key.tab, .{}) or key.matches(Key.escape, .{}))
            return ctx.consumeAndRedraw();
        return self.forwardKey(ctx, target, key);
    }
    if (self.prompt) |kind| return self.capturePromptKey(ctx, kind, key);
    self.notice.len = 0;
    if (!isCtrlSpace(key)) self.customer_cycle = null;

    if (key.matches(Key.f1, .{})) {
        self.help_open = true;
    } else if (key.matches(Key.tab, .{}) or key.matches(Key.enter, .{})) {
        try self.move(ctx, .next);
    } else if (key.matches(Key.tab, .{ .shift = true })) {
        try self.move(ctx, .prev);
    } else if (key.matches(Key.up, .{ .alt = true })) {
        try self.moveItem(ctx, -1);
    } else if (key.matches(Key.down, .{ .alt = true })) {
        try self.moveItem(ctx, 1);
    } else if (key.matches(Key.up, .{})) {
        try self.move(ctx, .up);
    } else if (key.matches(Key.down, .{})) {
        try self.move(ctx, .down);
    } else if (key.matches(Key.page_up, .{})) {
        try self.move(ctx, .page_up);
    } else if (key.matches(Key.page_down, .{})) {
        try self.move(ctx, .page_down);
    } else if (sectionKey(key)) |s| {
        try self.setFocus(ctx, .{ .row = @min(section_rows[s], self.rowCount() - 1) });
    } else if (key.matches(Key.f8, .{})) {
        try self.nextProblem(ctx);
    } else if (isCtrlSpace(key)) {
        try self.choose(ctx);
    } else if (typedChar(key) == '+' and try self.stepDate(1)) {
        //
    } else if (typedChar(key) == '-' and try self.stepDate(-1)) {
        //
    } else if (key.matches('n', .{ .ctrl = true })) {
        try self.addItem(ctx);
    } else if (key.matches('d', .{ .ctrl = true })) {
        try self.deleteItem(ctx);
    } else if (key.matches('z', .{ .ctrl = true })) {
        try self.undoDelete(ctx);
    } else if (key.matches('c', .{ .alt = true })) {
        try self.duplicateItem(ctx);
    } else if (key.matches('s', .{ .ctrl = true })) {
        try self.openPrompt(ctx, .save_json);
    } else if (key.matches('p', .{ .ctrl = true })) {
        try self.startPdfSave(ctx);
    } else if (key.matches('o', .{ .ctrl = true })) {
        try self.confirmDiscard(ctx, .open);
    } else if (key.matches('n', .{ .alt = true })) {
        try self.confirmDiscard(ctx, .new);
    } else if (key.matches('p', .{ .alt = true })) {
        files.saveSellerProfile(self, ctx.io);
    } else if (isQuit(key)) {
        if (self.dirty) try self.openPrompt(ctx, .quit) else ctx.quit = true;
    } else return self.forwardKey(ctx, self.field(self.focus), key);
    ctx.consumeAndRedraw();
}

/// Hands a key to the field the form has focused. vxfw moves its own focus
/// only after all queued events, so keys typed right after Tab would
/// otherwise still reach the previous field.
fn forwardKey(self: *Editor, ctx: *vxfw.EventContext, f: *TextField, key: Key) anyerror!void {
    _ = self;
    try f.handleEvent(ctx, .{ .key_press = key });
    ctx.consumeAndRedraw();
}

fn sectionKey(key: Key) ?usize {
    for ("1234", 0..) |c, i| {
        if (key.matches(c, .{ .alt = true })) return i;
    }
    return null;
}

/// Ctrl-C works where Ctrl-Q is taken, e.g. in the VS Code terminal.
fn isQuit(key: Key) bool {
    return key.matches('c', .{ .ctrl = true }) or key.matches('q', .{ .ctrl = true });
}

fn isYes(key: Key) bool {
    return key.matchesAny(&.{ 'y', 'Y', 'j', 'J' }, .{}) or key.matchesAny(&.{ 'y', 'j' }, .{ .shift = true });
}

fn capturePromptKey(self: *Editor, ctx: *vxfw.EventContext, kind: PromptKind, key: Key) anyerror!void {
    switch (kind) {
        .quit => {
            if (isYes(key) or isQuit(key)) {
                files.deleteRecovery(self, ctx.io);
                ctx.quit = true;
            } else try self.closePrompt(ctx);
            ctx.consumeAndRedraw();
        },
        .overwrite => {
            try self.closePrompt(ctx);
            if (isYes(key)) files.save(self, ctx.io, self.pending_save) else self.setNotice(false, text.not_saved, .{});
            ctx.consumeAndRedraw();
        },
        .restore => {
            try self.closePrompt(ctx);
            if (isYes(key)) try files.restoreRecovery(self, ctx.io) else files.deleteRecovery(self, ctx.io);
            ctx.consumeAndRedraw();
        },
        .discard => {
            try self.closePrompt(ctx);
            if (isYes(key)) {
                files.deleteRecovery(self, ctx.io);
                try self.afterDiscard(ctx);
            }
            ctx.consumeAndRedraw();
        },
        // Enter reaches the prompt field, whose `onSubmit` acts. Other Ctrl
        // keys must reach it too: pasting sends Ctrl-V or a bare Ctrl press.
        .save_pdf, .save_json, .open => if (key.matches(Key.escape, .{}) or isQuit(key)) {
            try self.closePrompt(ctx);
            ctx.consumeAndRedraw();
        } else if (kind == .open and (key.matches(Key.down, .{}) or key.matches(Key.tab, .{}))) {
            try self.pickDraft(1);
            ctx.consumeAndRedraw();
        } else if (kind == .open and (key.matches(Key.up, .{}) or key.matches(Key.tab, .{ .shift = true }))) {
            try self.pickDraft(-1);
            ctx.consumeAndRedraw();
        } else {
            try self.forwardKey(ctx, &self.prompt_field, key);
            if (kind == .open and self.prompt == .open) {
                // Typing narrows the suggestions to what was typed.
                const typed = try value(self.gpa, &self.prompt_field);
                defer self.gpa.free(typed);
                self.draft_filter.clearRetainingCapacity();
                try self.draft_filter.appendSlice(self.gpa, typed);
                self.draft_pick = null;
            }
        },
    }
}

/// Focuses a field the user clicked.
pub fn click(self: *Editor, ctx: *vxfw.EventContext, pos: Pos) Allocator.Error!void {
    if (self.prompt != null or self.help_open or pos.row >= self.rowCount()) return;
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
    self.dirty = true;
    self.unrecovered = true;
}

fn onPromptSubmit(ptr: ?*anyopaque, ctx: *vxfw.EventContext, input: []const u8) anyerror!void {
    const self: *Editor = @ptrCast(@alignCast(ptr.?));
    const path = trim(input);
    if (path.len == 0) return;
    const kind = self.prompt.?;
    try self.closePrompt(ctx);
    const save_kind: SaveKind = switch (kind) {
        .save_pdf => .pdf,
        .save_json => .json,
        .open => return files.open(self, ctx.io, path),
        else => unreachable,
    };
    self.stem.clearRetainingCapacity();
    try self.stem.appendSlice(self.gpa, stripExtension(path));
    var arena = std.heap.ArenaAllocator.init(self.gpa);
    defer arena.deinit();
    if (try files.targetExists(self, arena.allocator(), ctx.io, save_kind)) |existing| {
        self.pending_save = save_kind;
        self.prompt = .overwrite;
        self.setNoticeText(false, existing);
    } else files.save(self, ctx.io, save_kind);
}

/// Opens the PDF save prompt only for a complete invoice; otherwise shows
/// all problems and focuses the first.
fn startPdfSave(self: *Editor, ctx: *vxfw.EventContext) Allocator.Error!void {
    var arena = std.heap.ArenaAllocator.init(self.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const chk = try self.check(a);
    if (chk.problems.len == 0) return self.openPrompt(ctx, .save_pdf);
    self.show_all = true;
    const first = chk.problems[0];
    self.setNotice(true, text.not_saved_because, .{ try self.location(a, first.at), first.msg });
    if (first.at) |at| try self.setFocus(ctx, at);
}

/// "Buyer Name: " or "Item 2 Unit price: ", for messages about a field.
pub fn location(self: *const Editor, a: Allocator, at: ?Pos) Allocator.Error![]const u8 {
    const pos = at orelse return "";
    const label = catalog.fieldInfo(fieldAt(pos)).label.in(self.lang);
    if (pos.row < seller_row) return std.fmt.allocPrint(a, "{s}: ", .{label});
    if (pos.row < items_row) {
        const section = if (pos.row < buyer_row) text.section_seller else text.section_buyer;
        return std.fmt.allocPrint(a, "{s} {s}: ", .{ section.in(self.lang), label });
    }
    return std.fmt.allocPrint(a, "{s}{s}: ", .{ try text.print(a, self.lang, text.item_n, .{pos.row - items_row + 1}), label });
}

pub fn openPrompt(self: *Editor, ctx: *vxfw.EventContext, kind: PromptKind) Allocator.Error!void {
    self.prompt = kind;
    if (kind == .open) {
        try files.listDrafts(self, ctx.io);
        self.draft_filter.clearRetainingCapacity();
        self.draft_pick = null;
        self.prompt_field.clearRetainingCapacity();
        return ctx.requestFocus(self.prompt_field.widget());
    }
    const ext = switch (kind) {
        .save_pdf => ".pdf",
        .save_json, .open => ".json",
        else => return,
    };
    self.prompt_field.clearRetainingCapacity();
    if (self.stem.items.len > 0) {
        try self.prompt_field.insertSliceAtCursor(self.stem.items);
        try self.prompt_field.insertSliceAtCursor(ext);
    } else if (kind != .open) {
        var arena = std.heap.ArenaAllocator.init(self.gpa);
        defer arena.deinit();
        const number_text = try value(arena.allocator(), &self.header[@backingInt(H.number)]);
        try self.prompt_field.insertSliceAtCursor(try fileName(arena.allocator(), number_text));
        try self.prompt_field.insertSliceAtCursor(ext);
    }
    try ctx.requestFocus(self.prompt_field.widget());
}

/// The suggested drafts whose name starts with what was typed.
pub fn draftMatches(self: *const Editor, a: Allocator) Allocator.Error![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    const prefix = trim(self.draft_filter.items);
    for (self.drafts.items) |name| {
        if (name.len >= prefix.len and std.ascii.eqlIgnoreCase(name[0..prefix.len], prefix)) try out.append(a, name);
    }
    return out.items;
}

/// Puts the next (`delta` 1) or previous (-1) suggestion into the prompt.
fn pickDraft(self: *Editor, delta: isize) Allocator.Error!void {
    var arena = std.heap.ArenaAllocator.init(self.gpa);
    defer arena.deinit();
    const matches = try self.draftMatches(arena.allocator());
    if (matches.len == 0) return;
    const n: isize = @intCast(matches.len);
    const next: isize = if (self.draft_pick) |p| @mod(@as(isize, @intCast(p)) + delta, n) else if (delta > 0) 0 else n - 1;
    self.draft_pick = @intCast(next);
    try setText(&self.prompt_field, matches[self.draft_pick.?]);
}

/// Opens a suggested draft the user clicked.
pub fn clickDraft(self: *Editor, ctx: *vxfw.EventContext, name: []const u8) anyerror!void {
    if (self.prompt != .open) return;
    try setText(&self.prompt_field, name);
    try onPromptSubmit(self, ctx, name);
    ctx.consumeAndRedraw();
}

fn closePrompt(self: *Editor, ctx: *vxfw.EventContext) Allocator.Error!void {
    self.prompt = null;
    try self.setFocus(ctx, self.focus);
}

fn confirmDiscard(self: *Editor, ctx: *vxfw.EventContext, then: @FieldType(Editor, "after_discard")) Allocator.Error!void {
    self.after_discard = then;
    if (self.dirty) {
        self.prompt = .discard;
    } else try self.afterDiscard(ctx);
}

fn afterDiscard(self: *Editor, ctx: *vxfw.EventContext) Allocator.Error!void {
    switch (self.after_discard) {
        .open => try self.openPrompt(ctx, .open),
        .new => {
            try self.clear();
            try self.prefill();
            self.setNotice(false, text.new_invoice, .{});
            try self.setFocus(ctx, .{ .row = 0 });
        },
    }
}

fn fileName(a: Allocator, number_text: []const u8) Allocator.Error![]const u8 {
    const t = trim(number_text);
    if (t.len == 0) return "invoice";
    const out = try a.dupe(u8, t);
    for (out) |*c| {
        if (!(std.ascii.isAlphanumeric(c.*) or c.* == '-' or c.* == '_' or c.* == '.')) c.* = '_';
    }
    return out;
}

pub fn stripExtension(path: []const u8) []const u8 {
    for ([_][]const u8{ ".pdf", ".json" }) |ext| {
        if (std.mem.endsWith(u8, path, ext)) return path[0 .. path.len - ext.len];
    }
    return path;
}

pub fn setNotice(self: *Editor, is_error: bool, comptime t: text.Text, args: anytype) void {
    const s = text.bufPrint(&self.notice.buf, self.lang, t, args);
    self.notice.len = s.len;
    self.notice.is_error = is_error;
}

fn setNoticeText(self: *Editor, is_error: bool, s: []const u8) void {
    const n = @min(s.len, self.notice.buf.len);
    @memcpy(self.notice.buf[0..n], s[0..n]);
    self.notice.len = n;
    self.notice.is_error = is_error;
}

// ---------------------------------------------------------------- focus

/// Leaving a field marks it visited and tidies its text.
pub fn setFocus(self: *Editor, ctx: *vxfw.EventContext, pos: Pos) Allocator.Error!void {
    if (!std.meta.eql(pos, self.focus) and self.focus.row < self.rowCount()) try self.leave(self.focus);
    self.focus = pos;
    try ctx.requestFocus(self.field(pos).widget());
    var arena = std.heap.ArenaAllocator.init(self.gpa);
    defer arena.deinit();
    const line = (try self.form(arena.allocator())).lineOf(pos, pos);
    self.list.cursor = line;
    const line_above = line -| 1;
    if (line_above < self.list.scroll.top) {
        self.list.scroll.top = line_above;
        self.list.scroll.offset = 0;
    } else self.list.ensureScroll();
}

fn leave(self: *Editor, pos: Pos) Allocator.Error!void {
    self.visited(pos).* = true;
    var arena = std.heap.ArenaAllocator.init(self.gpa);
    defer arena.deinit();
    const f = self.field(pos);
    const t = trim(try value(arena.allocator(), f));
    if (t.len == 0) return;
    var buf: [32]u8 = undefined;
    const kind = fieldAt(pos);
    const tidy: ?[]const u8 = switch (kind) {
        .issue_date, .due_date, .period_start, .period_end, .item_period_start, .item_period_end => if (Date.parseInput(t)) |d| self.formatDate(buf[0..10], d) else null,
        .currency, .seller_country, .buyer_country, .item_unit => if (t.len <= buf.len) std.ascii.upperString(&buf, t) else null,
        .item_quantity, .item_unit_price, .item_tax_rate => blk: {
            const v = (number(t) catch null) orelse break :blk null;
            const h = catalog.toHundredths(v) orelse break :blk null;
            break :blk catalog.formatHundredths(&buf, h, self.numberStyle(kind).?);
        },
        else => null,
    };
    if (tidy) |s| if (!std.mem.eql(u8, s, t)) try setText(f, s);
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
    self.show_all = true;
    if (chk.problems.len == 0) return self.setNotice(false, text.no_problems, .{});
    var target = chk.problems[0];
    for (chk.problems) |p| {
        const at = p.at orelse continue;
        if (posBefore(self.focus, at)) {
            target = p;
            break;
        }
    }
    if (target.at) |at| try self.setFocus(ctx, at) else self.setNoticeText(true, target.msg);
}

// ---------------------------------------------------------------- suggestions

/// Ctrl-Space: put the next suggestion for the focused field into it.
fn choose(self: *Editor, ctx: *vxfw.EventContext) Allocator.Error!void {
    var arena = std.heap.ArenaAllocator.init(self.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const pos = self.focus;
    const f = self.field(pos);
    const current = trim(try value(a, f));
    var buf: [10]u8 = undefined;
    const choice: []const u8 = switch (fieldAt(pos)) {
        .invoice_number => try zigferd.nextInvoiceNumber(a, self.profile.lastInvoiceNumber, if (self.today) |d| d.year else 2000),
        .issue_date => self.formatDate(&buf, self.today orelse return),
        .due_date => cycle(current, &.{ "+14", "+30", "+7", "" }),
        .currency => "EUR",
        .seller_country, .buyer_country => "DE",
        .note => cycle(current, try self.paymentTexts(a)),
        .item_unit => blk: {
            var codes: [catalog.units.len][]const u8 = undefined;
            for (catalog.units, &codes) |u, *c| c.* = u.code;
            break :blk cycle(current, &codes);
        },
        .item_tax_rate => cycle(current, &catalog.vat_rates),
        .buyer_name => return self.chooseCustomer(ctx, current),
        else => return self.setNotice(false, text.no_choices, .{}),
    };
    if (std.mem.eql(u8, choice, current)) return;
    try setText(f, choice);
    self.markChanged();
}

/// The entry after `current` in `choices`, or the first.
fn cycle(current: []const u8, choices: []const []const u8) []const u8 {
    for (choices, 0..) |c, i| {
        if (std.ascii.eqlIgnoreCase(c, current)) return choices[(i + 1) % choices.len];
    }
    return choices[0];
}

/// Payment terms for the note, from the due date.
fn paymentTexts(self: *Editor, a: Allocator) Allocator.Error![]const []const u8 {
    const issue = try value(a, &self.header[@backingInt(H.issue_date)]);
    const due = trim(try value(a, &self.header[@backingInt(H.due_date)]));
    var out: std.ArrayList([]const u8) = .empty;
    if (due.len > 1 and due[0] == '+') {
        if (std.fmt.parseUnsigned(u16, due[1..], 10)) |days| {
            try out.append(a, try text.print(a, self.lang, text.payment_within, .{days}));
        } else |_| {}
    }
    if (zigferd.resolveDueDate(issue, due)) |d| {
        var buf: [10]u8 = undefined;
        try out.append(a, try text.print(a, self.lang, text.payment_until, .{self.formatDate(&buf, d)}));
    }
    for ([_]u16{ 14, 30 }) |days| try out.append(a, try text.print(a, self.lang, text.payment_within, .{days}));
    return out.items;
}

fn chooseCustomer(self: *Editor, ctx: *vxfw.EventContext, current: []const u8) Allocator.Error!void {
    _ = ctx;
    var index: usize = 0;
    if (self.customer_cycle) |c| if (std.meta.eql(c.pos, self.focus)) {
        index = c.index + 1;
    };
    if (index == 0) {
        self.customer_prefix.clearRetainingCapacity();
        try self.customer_prefix.appendSlice(self.gpa, current);
    }
    var arena = std.heap.ArenaAllocator.init(self.gpa);
    defer arena.deinit();
    const matches = try zigferd.findCustomers(arena.allocator(), self.profile.customers, self.customer_prefix.items);
    if (matches.len == 0) return self.setNotice(false, text.no_customers, .{});
    try loadParty(&self.buyer, matches[index % matches.len]);
    self.customer_cycle = .{ .pos = self.focus, .index = index };
    self.markChanged();
}

/// `+` / `-` in a date field: one day later / earlier. False if the field
/// holds no date, so the key is typed instead.
fn stepDate(self: *Editor, delta: i32) Allocator.Error!bool {
    const kind = fieldAt(self.focus);
    if (!isDateField(kind)) return false;
    var arena = std.heap.ArenaAllocator.init(self.gpa);
    defer arena.deinit();
    const f = self.field(self.focus);
    const t = trim(try value(arena.allocator(), f));
    var buf: [10]u8 = undefined;
    const next: []const u8 = if (kind == .due_date and t.len > 1 and t[0] == '+') blk: {
        const days = std.fmt.parseUnsigned(u16, t[1..], 10) catch return false;
        const n: i32 = @max(0, @as(i32, days) + delta);
        break :blk try std.fmt.allocPrint(arena.allocator(), "+{d}", .{n});
    } else blk: {
        const d = Date.parseInput(t) orelse return false;
        break :blk self.formatDate(&buf, d.addDays(delta) orelse return true);
    };
    try setText(f, next);
    self.markChanged();
    return true;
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
    r.visited = @splat(false);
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

fn addItem(self: *Editor, ctx: *vxfw.EventContext) Allocator.Error!void {
    const at = if (self.focus.row >= items_row) self.focus.row - items_row + 1 else self.items.items.len;
    const r = try self.insertItem(at);
    // New lines usually share the VAT rate of the line above.
    if (at > 0) {
        var arena = std.heap.ArenaAllocator.init(self.gpa);
        defer arena.deinit();
        const above = &self.items.items[at - 1].fields[@backingInt(I.tax_rate)];
        try setText(&r.fields[@backingInt(I.tax_rate)], try value(arena.allocator(), above));
    }
    self.markChanged();
    try self.setFocus(ctx, .{ .row = items_row + at });
}

fn deleteItem(self: *Editor, ctx: *vxfw.EventContext) Allocator.Error!void {
    if (self.focus.row < items_row) return;
    const at = self.focus.row - items_row;
    if (self.undo) |u| try self.spare.append(self.gpa, u.row);
    self.undo = .{ .row = self.items.orderedRemove(at), .at = at };
    self.markChanged();
    self.setNotice(false, text.deleted_item, .{at + 1});
    // The focused row is gone: do not tidy whatever moved into its place.
    self.focus = .{ .row = @min(self.focus.row, self.rowCount() - 1), .col = self.focus.col };
    if (self.focus.row < items_row) self.focus.col = 0;
    try self.setFocus(ctx, self.focus);
}

fn undoDelete(self: *Editor, ctx: *vxfw.EventContext) Allocator.Error!void {
    const u = self.undo orelse return;
    const at = @min(u.at, self.items.items.len);
    try self.items.insert(self.gpa, at, u.row);
    self.undo = null;
    self.markChanged();
    self.focus = .{ .row = items_row + at, .col = if (self.focus.row >= items_row) self.focus.col else 0 };
    try self.setFocus(ctx, self.focus);
}

fn moveItem(self: *Editor, ctx: *vxfw.EventContext, delta: isize) Allocator.Error!void {
    if (self.focus.row < items_row) return;
    const i = self.focus.row - items_row;
    const j = @as(isize, @intCast(i)) + delta;
    if (j < 0 or j >= self.items.items.len) return;
    const ju: usize = @intCast(j);
    try self.leave(self.focus);
    std.mem.swap(*ItemRow, &self.items.items[i], &self.items.items[ju]);
    self.markChanged();
    self.focus = .{ .row = items_row + ju, .col = self.focus.col };
    try self.setFocus(ctx, self.focus);
}

fn duplicateItem(self: *Editor, ctx: *vxfw.EventContext) Allocator.Error!void {
    if (self.focus.row < items_row) return;
    const i = self.focus.row - items_row;
    var arena = std.heap.ArenaAllocator.init(self.gpa);
    defer arena.deinit();
    const r = try self.insertItem(i + 1);
    for (&r.fields, &self.items.items[i].fields) |*to, *from| try setText(to, try value(arena.allocator(), from));
    self.markChanged();
    try self.setFocus(ctx, .{ .row = self.focus.row + 1, .col = self.focus.col });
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
    try std.testing.expect(h.editor.dirty);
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
    for (chk.problems) |p| try std.testing.expect(!h.editor.isShown(p));

    // Leaving the empty invoice number shows its problem, only that one.
    try h.press(enter);
    chk = try h.editor.check(a);
    var shown: usize = 0;
    for (chk.problems) |p| shown += @intFromBool(h.editor.isShown(p));
    try std.testing.expectEqual(@as(usize, 1), shown);
    try std.testing.expect(h.editor.shownProblemAt(chk, .{ .row = @backingInt(H.number) }) != null);

    try h.press(ctrl('p'));
    try std.testing.expect(h.editor.prompt == null);
    try std.testing.expectEqual(Pos{ .row = @backingInt(H.number) }, h.editor.focus);
    try std.testing.expect(h.editor.notice.is_error);
    for (chk.problems) |p| try std.testing.expect(h.editor.isShown(p));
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
    try std.testing.expect(!h.editor.dirty);
}

test "the save prompt proposes a path from the invoice number" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var h = try Harness.init();
    defer h.deinit();
    try loadValid(&h, arena.allocator());
    try h.press(ctrl('p'));
    try std.testing.expectEqual(PromptKind.save_pdf, h.editor.prompt.?);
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
    try std.testing.expectEqual(PromptKind.save_json, h.editor.prompt.?);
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
    try std.testing.expect(!h.editor.pasting and h.editor.esc == null);
    try std.testing.expectEqual(PromptKind.open, h.editor.prompt.?);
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
    try std.testing.expect(h.editor.prompt == null and h.editor.esc == null);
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
    try std.testing.expectEqual(PromptKind.quit, h.editor.prompt.?);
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
    try std.testing.expectEqual(PromptKind.discard, h.editor.prompt.?);
    try h.press(char('n'));
    try std.testing.expectEqualStrings("x", try h.fieldText(arena.allocator(), .{ .row = 0 }));
    try h.press(alt('n'));
    try h.press(char('y'));
    try std.testing.expectEqualStrings("", try h.fieldText(arena.allocator(), .{ .row = 0 }));
    try std.testing.expect(!h.editor.dirty);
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
