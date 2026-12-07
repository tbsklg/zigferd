//! The invoice form as a libvaxis `vxfw` widget. libvaxis owns the terminal,
//! the event loop, text editing (`TextField`), scrolling (`ListView`) and
//! layout; this file only arranges the fields, maps keys to form actions and
//! turns the field texts into a `zigferd.Draft`. All checks are done by
//! `zigferd.parse`.
const std = @import("std");
const vaxis = @import("vaxis");
const vxfw = vaxis.vxfw;
const zigferd = @import("zigferd");
const Allocator = std.mem.Allocator;
const Key = vaxis.Key;
const TextField = vxfw.TextField;

const Editor = @This();

gpa: Allocator,
header: [header_specs.len]TextField,
seller: [party_specs.len]TextField,
buyer: [party_specs.len]TextField,
items: std.ArrayList(*ItemRow) = .empty,
/// Deleted rows are kept until `destroy`: the focus handler may still hold
/// a widget pointing at them.
spare: std.ArrayList(*ItemRow) = .empty,
focus: Pos = .{ .row = 0 },
list: vxfw.ListView = .{ .children = .{ .slice = &.{} }, .draw_cursor = false },
/// Changes that are not in a saved draft yet. Writing a PDF saves the draft
/// next to it; a PDF alone cannot be edited again.
dirty: bool = false,
/// Changes that are not in the recovery file yet.
unrecovered: bool = false,
/// Files are read and written relative to this directory.
dir: std.Io.Dir = .cwd(),
/// Where unsaved changes are autosaved; null disables autosave.
recovery_path: std.ArrayList(u8) = .empty,
/// File path without extension that saves default to, e.g. `invoices/RE-1`.
stem: std.ArrayList(u8) = .empty,
prompt: ?PromptKind = null,
/// The save that waits for the answer to `.overwrite`.
pending_save: SaveKind = .json,
prompt_field: TextField,
notice: Notice = .{},
/// The last deleted line item, for Ctrl-Z.
undo: ?struct { row: *ItemRow, at: usize } = null,

const ItemRow = struct { fields: [item_specs.len]TextField };

pub const Pos = struct { row: usize, col: usize = 0 };

const PromptKind = enum { save_pdf, save_json, quit, overwrite, restore };
const SaveKind = enum { pdf, json };

const autosave_ms = 3000;

const Notice = struct {
    buf: [200]u8 = undefined,
    len: usize = 0,
    is_error: bool = false,
};

const Spec = struct { label: []const u8, hint: []const u8 = "", width: u16 = 0 };

const header_specs = [_]Spec{
    .{ .label = "Invoice number", .hint = "required" },
    .{ .label = "Issue date", .hint = "YYYY-MM-DD" },
    .{ .label = "Due date", .hint = "YYYY-MM-DD, optional" },
    .{ .label = "Currency", .hint = "EUR" },
    .{ .label = "Buyer reference", .hint = "optional" },
    .{ .label = "Note", .hint = "optional" },
};
const H = enum { number, issue_date, due_date, currency, buyer_reference, note };

const party_specs = [_]Spec{
    .{ .label = "Name", .hint = "required" },
    .{ .label = "Street", .hint = "optional" },
    .{ .label = "ZIP", .hint = "optional" },
    .{ .label = "City", .hint = "optional" },
    .{ .label = "Country", .hint = "DE, optional" },
    .{ .label = "VAT ID", .hint = "optional" },
    .{ .label = "Email", .hint = "optional" },
};
const P = enum { name, street, zip, city, country, vat_id, email };

const item_specs = [_]Spec{
    .{ .label = "Description", .hint = "required" },
    .{ .label = "Qty", .hint = "required", .width = 8 },
    .{ .label = "Unit", .hint = "C62", .width = 5 },
    .{ .label = "Unit price", .hint = "required", .width = 11 },
    .{ .label = "VAT %", .hint = "e.g. 19", .width = 6 },
};
const I = enum { description, quantity, unit, unit_price, tax_rate };

const seller_row = header_specs.len;
const buyer_row = seller_row + party_specs.len;
const items_row = buyer_row + party_specs.len;

const label_width = 20;
const value_width = 40;
const net_width = 13;

const color = struct {
    const field_bg: vaxis.Color = .{ .index = 236 };
    const focus_bg: vaxis.Color = .{ .index = 24 };
    const hint: vaxis.Color = .{ .index = 244 };
    const red: vaxis.Color = .{ .index = 9 };
    const green: vaxis.Color = .{ .index = 10 };
    const heading: vaxis.Color = .{ .index = 14 };
};

pub fn create(gpa: Allocator) Allocator.Error!*Editor {
    const self = try gpa.create(Editor);
    self.* = .{
        .gpa = gpa,
        .header = undefined,
        .seller = undefined,
        .buyer = undefined,
        .prompt_field = .{ .buf = .init(gpa), .userdata = self, .onSubmit = onPromptSubmit },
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
    self.prompt_field.deinit();
    gpa.destroy(self);
}

fn newField(self: *Editor) TextField {
    return .{ .buf = .init(self.gpa), .userdata = self, .onChange = onChange };
}

/// Fills the form from a draft. `stem` is the path saves default to.
pub fn load(self: *Editor, d: zigferd.Draft, stem: []const u8) Allocator.Error!void {
    self.stem.clearRetainingCapacity();
    try self.stem.appendSlice(self.gpa, stem);
    const header_values = [_][]const u8{ d.invoiceNumber, d.issueDate, d.dueDate, d.currency, d.buyerReference, d.note };
    for (&self.header, header_values) |*f, v| try f.insertSliceAtCursor(v);
    try loadParty(&self.seller, d.seller);
    try loadParty(&self.buyer, d.buyer);

    if (d.items.len > 0) self.removeItem(0);
    for (d.items) |item| {
        const r = try self.insertItem(self.items.items.len);
        var buf: [64]u8 = undefined;
        try r.fields[@backingInt(I.description)].insertSliceAtCursor(item.description);
        try r.fields[@backingInt(I.unit)].insertSliceAtCursor(item.unit);
        try r.fields[@backingInt(I.quantity)].insertSliceAtCursor(fmtNumber(&buf, item.quantity));
        try r.fields[@backingInt(I.unit_price)].insertSliceAtCursor(fmtNumber(&buf, item.unitPrice));
        try r.fields[@backingInt(I.tax_rate)].insertSliceAtCursor(fmtNumber(&buf, item.taxRate));
    }
}

fn loadParty(fields: *[party_specs.len]TextField, p: zigferd.DraftParty) Allocator.Error!void {
    const values = [_][]const u8{ p.name, p.street, p.zip, p.city, p.country, p.vatId, p.email };
    for (fields, values) |*f, v| try f.insertSliceAtCursor(v);
}

fn fmtNumber(buf: []u8, v: ?f64) []const u8 {
    return std.fmt.bufPrint(buf, "{d}", .{v orelse return ""}) catch "";
}

// ---------------------------------------------------------------- draft

/// Text as typed; the strings in the result are allocated in `a`.
pub fn draft(self: *const Editor, a: Allocator) error{ OutOfMemory, NotANumber }!zigferd.Draft {
    return self.draftWith(a, false);
}

/// Like `draft`, but a number field that is not a number becomes blank: for
/// the recovery file, which must be written whatever was typed.
fn draftLenient(self: *const Editor, a: Allocator) Allocator.Error!zigferd.Draft {
    return self.draftWith(a, true) catch |e| switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.NotANumber => unreachable,
    };
}

fn draftWith(self: *const Editor, a: Allocator, lenient: bool) error{ OutOfMemory, NotANumber }!zigferd.Draft {
    const items = try a.alloc(zigferd.DraftItem, self.items.items.len);
    for (self.items.items, items) |r, *out| {
        const f = &r.fields;
        out.* = .{
            .description = try value(a, &f[@backingInt(I.description)]),
            .unit = try value(a, &f[@backingInt(I.unit)]),
            .quantity = try numberOr(try value(a, &f[@backingInt(I.quantity)]), lenient),
            .unitPrice = try numberOr(try value(a, &f[@backingInt(I.unit_price)]), lenient),
            .taxRate = try numberOr(try value(a, &f[@backingInt(I.tax_rate)]), lenient),
        };
    }
    const h = &self.header;
    return .{
        .invoiceNumber = try value(a, &h[@backingInt(H.number)]),
        .issueDate = try value(a, &h[@backingInt(H.issue_date)]),
        .dueDate = try value(a, &h[@backingInt(H.due_date)]),
        .currency = try value(a, &h[@backingInt(H.currency)]),
        .buyerReference = try value(a, &h[@backingInt(H.buyer_reference)]),
        .note = try value(a, &h[@backingInt(H.note)]),
        .seller = try party(a, &self.seller),
        .buyer = try party(a, &self.buyer),
        .items = items,
    };
}

fn party(a: Allocator, f: *const [party_specs.len]TextField) Allocator.Error!zigferd.DraftParty {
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

fn value(a: Allocator, f: *const TextField) Allocator.Error![]const u8 {
    return std.mem.concat(a, u8, &.{ f.buf.firstHalf(), f.buf.secondHalf() });
}

fn numberOr(s: []const u8, lenient: bool) error{NotANumber}!?f64 {
    return number(s) catch |e| if (lenient) null else e;
}

/// Accepts a decimal comma. Blank is null, like an absent JSON field.
fn number(s: []const u8) error{NotANumber}!?f64 {
    const t = std.mem.trim(u8, s, " ");
    if (t.len == 0) return null;
    var buf: [64]u8 = undefined;
    if (t.len > buf.len) return error.NotANumber;
    for (t, buf[0..t.len]) |c, *o| o.* = if (c == ',') '.' else c;
    const v = std.fmt.parseFloat(f64, buf[0..t.len]) catch return error.NotANumber;
    if (!std.math.isFinite(v)) return error.NotANumber;
    return v;
}

pub const Check = union(enum) {
    valid: zigferd.Invoice,
    invalid: struct { at: ?Pos, msg: []const u8 },
};

pub fn check(self: *const Editor, a: Allocator) Allocator.Error!Check {
    const d = self.draft(a) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.NotANumber => return .{ .invalid = .{ .at = try self.firstNonNumber(a), .msg = "Not a number." } },
    };
    var diag: zigferd.Diagnostic = .{};
    const inv = zigferd.parse(a, d, &diag) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => |pe| return .{ .invalid = .{ .at = errorPos(pe, diag), .msg = zigferd.message(pe) } },
    };
    return .{ .valid = inv };
}

fn firstNonNumber(self: *const Editor, a: Allocator) Allocator.Error!?Pos {
    for (self.items.items, 0..) |r, i| {
        for ([_]I{ .quantity, .unit_price, .tax_rate }) |f| {
            _ = number(try value(a, &r.fields[@backingInt(f)])) catch
                return .{ .row = items_row + i, .col = @backingInt(f) };
        }
    }
    return null;
}

fn errorPos(e: zigferd.ParseError, diag: zigferd.Diagnostic) ?Pos {
    const item_row = items_row + (diag.item orelse 0);
    return switch (e) {
        error.MissingInvoiceNumber => .{ .row = @backingInt(H.number) },
        error.MissingIssueDate, error.InvalidIssueDate => .{ .row = @backingInt(H.issue_date) },
        error.InvalidDueDate => .{ .row = @backingInt(H.due_date) },
        error.InvalidCurrency => .{ .row = @backingInt(H.currency) },
        error.MissingSellerName => .{ .row = seller_row + @backingInt(P.name) },
        error.InvalidSellerCountry => .{ .row = seller_row + @backingInt(P.country) },
        error.MissingBuyerName => .{ .row = buyer_row + @backingInt(P.name) },
        error.InvalidBuyerCountry => .{ .row = buyer_row + @backingInt(P.country) },
        error.MissingItemDescription => .{ .row = item_row, .col = @backingInt(I.description) },
        error.InvalidUnit => .{ .row = item_row, .col = @backingInt(I.unit) },
        error.MissingQuantity, error.InvalidQuantity, error.AmountTooLarge => .{ .row = item_row, .col = @backingInt(I.quantity) },
        error.MissingUnitPrice, error.InvalidUnitPrice => .{ .row = item_row, .col = @backingInt(I.unit_price) },
        error.MissingTaxRate, error.InvalidTaxRate => .{ .row = item_row, .col = @backingInt(I.tax_rate) },
        error.NoItems, error.TooManyItems, error.InvalidJson, error.OutOfMemory => null,
    };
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

fn typeErasedHandleEvent(ptr: *anyopaque, ctx: *vxfw.EventContext, event: vxfw.Event) anyerror!void {
    const self: *Editor = @ptrCast(@alignCast(ptr));
    switch (event) {
        .init => {
            try self.setFocus(ctx, self.focus);
            try ctx.tick(autosave_ms, self.widget());
        },
        .focus_in => try self.setFocus(ctx, self.focus),
        .tick => {
            self.autosave(ctx.io);
            try ctx.tick(autosave_ms, self.widget());
        },
        else => {},
    }
}

fn typeErasedCapture(ptr: *anyopaque, ctx: *vxfw.EventContext, event: vxfw.Event) anyerror!void {
    const self: *Editor = @ptrCast(@alignCast(ptr));
    switch (event) {
        .key_press => |key| try self.captureKey(ctx, key),
        else => {},
    }
}

/// Form-level keys; all other keys go on to the focused `TextField`.
pub fn captureKey(self: *Editor, ctx: *vxfw.EventContext, key: Key) Allocator.Error!void {
    if (self.prompt) |kind| return self.capturePromptKey(ctx, kind, key);
    self.notice.len = 0;
    if (key.matches(Key.tab, .{}) or key.matches(Key.enter, .{})) {
        try self.step(ctx, true);
    } else if (key.matches(Key.tab, .{ .shift = true })) {
        try self.step(ctx, false);
    } else if (key.matches(Key.up, .{})) {
        try self.moveRow(ctx, -1);
    } else if (key.matches(Key.down, .{})) {
        try self.moveRow(ctx, 1);
    } else if (key.matches(Key.page_up, .{})) {
        try self.moveRow(ctx, -10);
    } else if (key.matches(Key.page_down, .{})) {
        try self.moveRow(ctx, 10);
    } else if (key.matches('n', .{ .ctrl = true })) {
        try self.addItem(ctx);
    } else if (key.matches('d', .{ .ctrl = true })) {
        try self.deleteItem(ctx);
    } else if (key.matches('z', .{ .ctrl = true })) {
        try self.undoDelete(ctx);
    } else if (key.matches('s', .{ .ctrl = true })) {
        try self.startPdfSave(ctx);
    } else if (key.matches('o', .{ .ctrl = true })) {
        try self.openPrompt(ctx, .save_json);
    } else if (key.matches('q', .{ .ctrl = true }) or key.matches('c', .{ .ctrl = true })) {
        if (self.dirty) try self.openPrompt(ctx, .quit) else ctx.quit = true;
    } else return;
    ctx.consumeAndRedraw();
}

fn isYes(key: Key) bool {
    return key.matchesAny(&.{ 'y', 'Y', 'j', 'J' }, .{}) or key.matchesAny(&.{ 'y', 'j' }, .{ .shift = true });
}

fn capturePromptKey(self: *Editor, ctx: *vxfw.EventContext, kind: PromptKind, key: Key) Allocator.Error!void {
    switch (kind) {
        .quit => {
            if (isYes(key)) {
                self.deleteRecovery(ctx.io);
                ctx.quit = true;
            } else try self.closePrompt(ctx);
            ctx.consumeAndRedraw();
        },
        .overwrite => {
            try self.closePrompt(ctx);
            if (isYes(key)) self.save(ctx.io, self.pending_save) else self.setNotice(false, "Not saved.", .{});
            ctx.consumeAndRedraw();
        },
        .restore => {
            try self.closePrompt(ctx);
            if (isYes(key)) try self.restoreRecovery(ctx.io) else self.deleteRecovery(ctx.io);
            ctx.consumeAndRedraw();
        },
        // Enter reaches the prompt field, whose `onSubmit` saves.
        .save_pdf, .save_json => if (key.matches(Key.escape, .{}) or key.mods.ctrl) {
            try self.closePrompt(ctx);
            ctx.consumeAndRedraw();
        },
    }
}

fn onChange(ptr: ?*anyopaque, _: *vxfw.EventContext, _: []const u8) anyerror!void {
    const self: *Editor = @ptrCast(@alignCast(ptr.?));
    self.markChanged();
}

fn markChanged(self: *Editor) void {
    self.dirty = true;
    self.unrecovered = true;
}

fn onPromptSubmit(ptr: ?*anyopaque, ctx: *vxfw.EventContext, input: []const u8) anyerror!void {
    const self: *Editor = @ptrCast(@alignCast(ptr.?));
    const path = std.mem.trim(u8, input, " ");
    if (path.len == 0) return;
    const save_kind: SaveKind = switch (self.prompt.?) {
        .save_pdf => .pdf,
        .save_json => .json,
        else => unreachable,
    };
    self.stem.clearRetainingCapacity();
    try self.stem.appendSlice(self.gpa, stripExtension(path));
    try self.closePrompt(ctx);
    var arena = std.heap.ArenaAllocator.init(self.gpa);
    defer arena.deinit();
    if (try self.targetExists(arena.allocator(), ctx.io, save_kind)) |existing| {
        self.pending_save = save_kind;
        self.prompt = .overwrite;
        self.setNotice(false, "{s} exists.", .{existing});
    } else self.save(ctx.io, save_kind);
}

/// Opens the PDF save prompt only for a valid invoice; otherwise shows why
/// and focuses the field to fix.
fn startPdfSave(self: *Editor, ctx: *vxfw.EventContext) Allocator.Error!void {
    var arena = std.heap.ArenaAllocator.init(self.gpa);
    defer arena.deinit();
    switch (try self.check(arena.allocator())) {
        .valid => try self.openPrompt(ctx, .save_pdf),
        .invalid => |e| {
            self.setNotice(true, "Not saved: {s}{s}", .{ try location(arena.allocator(), e.at), e.msg });
            if (e.at) |at| try self.setFocus(ctx, at);
        },
    }
}

fn openPrompt(self: *Editor, ctx: *vxfw.EventContext, kind: PromptKind) Allocator.Error!void {
    self.prompt = kind;
    if (kind != .save_pdf and kind != .save_json) return;
    self.prompt_field.clearRetainingCapacity();
    if (self.stem.items.len > 0) {
        try self.prompt_field.insertSliceAtCursor(self.stem.items);
    } else {
        var arena = std.heap.ArenaAllocator.init(self.gpa);
        defer arena.deinit();
        const number_text = try value(arena.allocator(), &self.header[@backingInt(H.number)]);
        try self.prompt_field.insertSliceAtCursor(try fileName(arena.allocator(), number_text));
    }
    try self.prompt_field.insertSliceAtCursor(if (kind == .save_pdf) ".pdf" else ".json");
    try ctx.requestFocus(self.prompt_field.widget());
}

fn closePrompt(self: *Editor, ctx: *vxfw.EventContext) Allocator.Error!void {
    self.prompt = null;
    try self.setFocus(ctx, self.focus);
}

fn fileName(a: Allocator, number_text: []const u8) Allocator.Error![]const u8 {
    const t = std.mem.trim(u8, number_text, " ");
    if (t.len == 0) return "invoice";
    const out = try a.dupe(u8, t);
    for (out) |*c| {
        if (!(std.ascii.isAlphanumeric(c.*) or c.* == '-' or c.* == '_' or c.* == '.')) c.* = '_';
    }
    return out;
}

fn stripExtension(path: []const u8) []const u8 {
    for ([_][]const u8{ ".pdf", ".json" }) |ext| {
        if (std.mem.endsWith(u8, path, ext)) return path[0 .. path.len - ext.len];
    }
    return path;
}

fn setNotice(self: *Editor, is_error: bool, comptime fmt: []const u8, args: anytype) void {
    const s = std.fmt.bufPrint(&self.notice.buf, fmt, args) catch blk: {
        @memcpy(self.notice.buf[self.notice.buf.len - 3 ..], "...");
        break :blk self.notice.buf[0..];
    };
    self.notice = .{ .buf = self.notice.buf, .len = s.len, .is_error = is_error };
}

/// The files a save writes: the PDF also writes the draft next to it, so
/// the invoice stays editable.
fn savePaths(self: *const Editor, a: Allocator, kind: SaveKind) Allocator.Error![]const []const u8 {
    const json = try std.mem.concat(a, u8, &.{ self.stem.items, ".json" });
    return switch (kind) {
        .json => a.dupe([]const u8, &.{json}),
        .pdf => a.dupe([]const u8, &.{ try std.mem.concat(a, u8, &.{ self.stem.items, ".pdf" }), json }),
    };
}

/// The first file the save would overwrite, as a name for the prompt.
fn targetExists(self: *Editor, a: Allocator, io: std.Io, kind: SaveKind) Allocator.Error!?[]const u8 {
    for (try self.savePaths(a, kind)) |p| {
        self.dir.access(io, p, .{}) catch continue;
        return p;
    }
    return null;
}

fn save(self: *Editor, io: std.Io, kind: SaveKind) void {
    var arena = std.heap.ArenaAllocator.init(self.gpa);
    defer arena.deinit();
    self.saveIn(arena.allocator(), io, kind) catch |e| switch (e) {
        error.OutOfMemory => self.setNotice(true, "Out of memory.", .{}),
        error.NotANumber => self.setNotice(true, "Not saved: a number field is not a number.", .{}),
        error.Invalid, error.WriteFailed => {},
    };
}

fn saveIn(self: *Editor, a: Allocator, io: std.Io, kind: SaveKind) error{ OutOfMemory, NotANumber, Invalid, WriteFailed }!void {
    const paths = try self.savePaths(a, kind);
    const d = try self.draft(a);
    if (kind == .pdf) {
        const inv = switch (try self.check(a)) {
            .valid => |inv| inv,
            .invalid => |e| {
                self.setNotice(true, "Not saved: {s}", .{e.msg});
                return error.Invalid;
            },
        };
        try self.writeFile(io, paths[0], try zigferd.renderPdf(a, inv));
    }
    try self.writeFile(io, paths[paths.len - 1], try zigferd.encodeJson(a, d));
    self.dirty = false;
    self.deleteRecovery(io);
    switch (kind) {
        .pdf => self.setNotice(false, "Wrote {s} and {s}.", .{ paths[0], paths[1] }),
        .json => self.setNotice(false, "Wrote {s}.", .{paths[0]}),
    }
}

fn writeFile(self: *Editor, io: std.Io, path: []const u8, data: []const u8) error{WriteFailed}!void {
    self.dir.writeFile(io, .{ .sub_path = path, .data = data }) catch |e| {
        self.setNotice(true, "Could not write {s}: {s}", .{ path, @errorName(e) });
        return error.WriteFailed;
    };
}

// ---------------------------------------------------------------- recovery

/// Enables autosave to `path`. If a recovery file from an earlier session
/// exists, asks whether to restore it.
pub fn setRecoveryPath(self: *Editor, io: std.Io, path: []const u8, offer_restore: bool) Allocator.Error!void {
    self.recovery_path.clearRetainingCapacity();
    try self.recovery_path.appendSlice(self.gpa, path);
    if (!offer_restore) return;
    self.dir.access(io, path, .{}) catch return;
    self.prompt = .restore;
}

fn autosave(self: *Editor, io: std.Io) void {
    if (!self.unrecovered or self.recovery_path.items.len == 0) return;
    var arena = std.heap.ArenaAllocator.init(self.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const path = self.recovery_path.items;
    const json = zigferd.encodeJson(a, self.draftLenient(a) catch return) catch return;
    if (std.fs.path.dirname(path)) |d| self.dir.createDirPath(io, d) catch return;
    self.dir.writeFile(io, .{ .sub_path = path, .data = json }) catch return;
    self.unrecovered = false;
}

fn deleteRecovery(self: *Editor, io: std.Io) void {
    self.unrecovered = false;
    if (self.recovery_path.items.len == 0) return;
    self.dir.deleteFile(io, self.recovery_path.items) catch {};
}

fn restoreRecovery(self: *Editor, io: std.Io) Allocator.Error!void {
    var arena = std.heap.ArenaAllocator.init(self.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const json = self.dir.readFileAlloc(io, self.recovery_path.items, a, .limited(16 * 1024 * 1024)) catch |e|
        return self.setNotice(true, "Could not read the recovery file: {s}", .{@errorName(e)});
    const d = zigferd.decodeJson(a, json) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return self.setNotice(true, "The recovery file is damaged.", .{}),
    };
    try self.clear();
    try self.load(d, "");
    self.markChanged();
    self.setNotice(false, "Restored the unsaved invoice.", .{});
}

/// Empties the form: one blank line item, no file.
fn clear(self: *Editor) Allocator.Error!void {
    for (&self.header) |*f| f.clearRetainingCapacity();
    for (&self.seller) |*f| f.clearRetainingCapacity();
    for (&self.buyer) |*f| f.clearRetainingCapacity();
    while (self.items.items.len > 0) self.removeItem(self.items.items.len - 1);
    if (self.undo) |u| try self.spare.append(self.gpa, u.row);
    self.undo = null;
    _ = try self.insertItem(0);
    self.stem.clearRetainingCapacity();
    self.focus = .{ .row = 0 };
}

// ---------------------------------------------------------------- focus

fn rowCount(self: *const Editor) usize {
    return items_row + self.items.items.len;
}

fn colCount(row: usize) usize {
    return if (row >= items_row) item_specs.len else 1;
}

fn field(self: *Editor, pos: Pos) *TextField {
    if (pos.row < seller_row) return &self.header[pos.row];
    if (pos.row < buyer_row) return &self.seller[pos.row - seller_row];
    if (pos.row < items_row) return &self.buyer[pos.row - buyer_row];
    return &self.items.items[pos.row - items_row].fields[pos.col];
}

/// Index into the `ListView` lines built by `lines`.
fn lineOf(row: usize) u32 {
    // Each section before `row` adds a heading and a blank line; items add a column header.
    const sections: usize = if (row < seller_row) 0 else if (row < buyer_row) 1 else if (row < items_row) 2 else 3;
    const column_header: usize = if (row >= items_row) 1 else 0;
    return @intCast(row + 1 + 2 * sections + column_header);
}

fn setFocus(self: *Editor, ctx: *vxfw.EventContext, pos: Pos) Allocator.Error!void {
    self.focus = pos;
    try ctx.requestFocus(self.field(pos).widget());
    // Keep the line above (often the section heading) in view too.
    const line = lineOf(pos.row);
    self.list.cursor = line;
    if (line -| 1 < self.list.scroll.top) {
        self.list.scroll.top = line -| 1;
        self.list.scroll.offset = 0;
    } else self.list.ensureScroll();
}

fn step(self: *Editor, ctx: *vxfw.EventContext, forward: bool) Allocator.Error!void {
    var p = self.focus;
    if (forward) {
        if (p.col + 1 < colCount(p.row)) {
            p.col += 1;
        } else if (p.row + 1 < self.rowCount()) {
            p = .{ .row = p.row + 1 };
        } else return;
    } else {
        if (p.col > 0) {
            p.col -= 1;
        } else if (p.row > 0) {
            p.row -= 1;
            p.col = colCount(p.row) - 1;
        } else return;
    }
    try self.setFocus(ctx, p);
}

fn moveRow(self: *Editor, ctx: *vxfw.EventContext, delta: isize) Allocator.Error!void {
    const last: isize = @intCast(self.rowCount() - 1);
    const row: usize = @intCast(std.math.clamp(@as(isize, @intCast(self.focus.row)) + delta, 0, last));
    const col = if (row >= items_row and self.focus.row >= items_row) self.focus.col else 0;
    try self.setFocus(ctx, .{ .row = row, .col = col });
}

fn insertItem(self: *Editor, at: usize) Allocator.Error!*ItemRow {
    const r = self.spare.pop() orelse blk: {
        const r = try self.gpa.create(ItemRow);
        for (&r.fields) |*f| f.* = self.newField();
        break :blk r;
    };
    errdefer self.spare.append(self.gpa, r) catch {};
    for (&r.fields) |*f| f.clearRetainingCapacity();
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
    _ = try self.insertItem(at);
    self.markChanged();
    try self.setFocus(ctx, .{ .row = items_row + at });
}

fn deleteItem(self: *Editor, ctx: *vxfw.EventContext) Allocator.Error!void {
    if (self.focus.row < items_row) return;
    const at = self.focus.row - items_row;
    if (self.undo) |u| try self.spare.append(self.gpa, u.row);
    self.undo = .{ .row = self.items.orderedRemove(at), .at = at };
    self.markChanged();
    self.setNotice(false, "Deleted item {d}. Ctrl-Z restores it.", .{at + 1});
    try self.setFocus(ctx, .{ .row = @min(self.focus.row, self.rowCount() - 1), .col = self.focus.col });
}

fn undoDelete(self: *Editor, ctx: *vxfw.EventContext) Allocator.Error!void {
    const u = self.undo orelse return;
    const at = @min(u.at, self.items.items.len);
    try self.items.insert(self.gpa, at, u.row);
    self.undo = null;
    self.markChanged();
    try self.setFocus(ctx, .{ .row = items_row + at, .col = self.focus.col });
}

// ---------------------------------------------------------------- drawing

fn typeErasedDraw(ptr: *anyopaque, ctx: vxfw.DrawContext) Allocator.Error!vxfw.Surface {
    const self: *Editor = @ptrCast(@alignCast(ptr));
    return self.draw(ctx);
}

pub fn draw(self: *Editor, ctx: vxfw.DrawContext) Allocator.Error!vxfw.Surface {
    const a = ctx.arena;
    const max = ctx.max.size();
    if (max.height < 6 or max.width < 40) {
        const small: vxfw.Text = .{ .text = "Terminal too small." };
        return small.draw(ctx);
    }
    const chk = try self.check(a);

    self.list.children = .{ .slice = try self.lines(a, chk) };
    self.list.item_count = null;

    var title: std.ArrayList(u8) = .empty;
    try title.appendSlice(a, " zigferd · ZUGFeRD / Factur-X invoice");
    if (self.stem.items.len > 0) try title.print(a, " · {s}", .{self.stem.items});
    if (self.dirty) try title.appendSlice(a, " *");

    const bars: vaxis.Style = .{ .reverse = true };
    const rows = [_]struct { widget: vxfw.Widget, row: u16, height: u16 }{
        .{ .widget = try text(a, title.items, bars), .row = 0, .height = 1 },
        .{ .widget = self.list.widget(), .row = 1, .height = max.height - 4 },
        .{ .widget = try self.totals(a, chk), .row = max.height - 3, .height = 1 },
        .{ .widget = try self.status(a, chk), .row = max.height - 2, .height = 1 },
        .{ .widget = try text(a, " Tab/↑↓ move · ^N add item · ^D delete item · ^S save PDF · ^O save JSON draft · ^Q quit", bars), .row = max.height - 1, .height = 1 },
    };
    const children = try a.alloc(vxfw.SubSurface, rows.len);
    for (rows, children) |r, *child| {
        const size: vxfw.Size = .{ .width = max.width, .height = r.height };
        child.* = .{
            .origin = .{ .row = r.row, .col = 0 },
            .surface = try r.widget.draw(ctx.withConstraints(size, .fromSize(size))),
        };
    }
    return .{ .size = max, .widget = self.widget(), .buffer = &.{}, .children = children };
}

fn lines(self: *Editor, a: Allocator, chk: Check) Allocator.Error![]const vxfw.Widget {
    var out: std.ArrayList(vxfw.Widget) = .empty;
    const sections = [_]struct { title: []const u8, first: usize, specs: []const Spec }{
        .{ .title = "Invoice", .first = 0, .specs = &header_specs },
        .{ .title = "Seller", .first = seller_row, .specs = &party_specs },
        .{ .title = "Buyer", .first = buyer_row, .specs = &party_specs },
    };
    for (sections) |sec| {
        try out.append(a, try heading(a, sec.title));
        for (sec.specs, 0..) |spec, i| {
            const row = sec.first + i;
            try out.append(a, try flexRow(a, &.{
                .init(try sized(a, try text(a, try std.fmt.allocPrint(a, "   {s}", .{spec.label}), .{}), label_width), 0),
                .init(try sized(a, try self.cell(a, .{ .row = row }, spec.hint, chk), value_width), 0),
                .init(try text(a, "", .{}), 1),
            }));
        }
        try out.append(a, try text(a, " ", .{}));
    }

    try out.append(a, try heading(a, "Items"));
    const dim: vaxis.Style = .{ .fg = color.hint };
    var header: std.ArrayList(vxfw.FlexItem) = .empty;
    try header.append(a, .init(try sized(a, try text(a, "   #", dim), 6), 0));
    for (item_specs, 0..) |spec, c| {
        const label = try text(a, spec.label, dim);
        try header.append(a, if (c == 0) .init(label, 1) else .init(try sized(a, label, spec.width + 1), 0));
    }
    try header.append(a, .init(try sized(a, try textAligned(a, "Net", dim, .right), net_width), 0));
    try out.append(a, try flexRow(a, header.items));

    for (self.items.items, 0..) |_, i| {
        const row = items_row + i;
        var cells: std.ArrayList(vxfw.FlexItem) = .empty;
        try cells.append(a, .init(try sized(a, try text(a, try std.fmt.allocPrint(a, "   {d:>2}", .{i + 1}), .{}), 6), 0));
        for (item_specs, 0..) |spec, c| {
            const cell_widget = try self.cell(a, .{ .row = row, .col = c }, spec.hint, chk);
            if (c == 0) {
                try cells.append(a, .init(try sized(a, cell_widget, 0), 1));
            } else {
                try cells.append(a, .init(try text(a, " ", .{}), 0));
                try cells.append(a, .init(try sized(a, cell_widget, spec.width), 0));
            }
        }
        const net = switch (chk) {
            .valid => |inv| try zigferd.formatFixed2(a, inv.lines[i].net),
            .invalid => "",
        };
        try cells.append(a, .init(try sized(a, try textAligned(a, net, .{}, .right), net_width), 0));
        try out.append(a, try flexRow(a, cells.items));
    }
    if (self.items.items.len == 0) try out.append(a, try text(a, "   No items. Press Ctrl-N to add one.", dim));
    return out.items;
}

/// The field's `TextField`, or its hint while it is empty and not focused.
fn cell(self: *Editor, a: Allocator, pos: Pos, hint: []const u8, chk: Check) Allocator.Error!vxfw.Widget {
    const f = self.field(pos);
    const focused = self.prompt == null and std.meta.eql(pos, self.focus);
    const bad = if (errorAt(chk)) |e| std.meta.eql(e, pos) else false;
    var style: vaxis.Style = .{ .bg = if (focused) color.focus_bg else color.field_bg };
    if (bad) style.fg = color.red;
    f.style = style;
    if (focused or f.buf.realLength() > 0) return f.widget();
    return text(a, hint, .{ .bg = style.bg, .fg = if (bad) color.red else color.hint });
}

fn errorAt(chk: Check) ?Pos {
    return switch (chk) {
        .valid => null,
        .invalid => |inv| inv.at,
    };
}

fn totals(self: *Editor, a: Allocator, chk: Check) Allocator.Error!vxfw.Widget {
    _ = self;
    const inv = switch (chk) {
        .valid => |inv| inv,
        .invalid => return text(a, " Totals appear once the invoice is valid.", .{ .fg = color.hint }),
    };
    const t = inv.totals;
    var vat: std.ArrayList(u8) = .empty;
    for (t.groups, 0..) |g, i| {
        try vat.print(a, "{s}{s}%: {s}", .{ if (i == 0) " (" else ", ", try zigferd.formatFixed2(a, g.rate), try zigferd.formatFixed2(a, g.tax) });
    }
    if (t.groups.len > 0) try vat.append(a, ')');
    return richText(a, &.{
        .{ .text = try std.fmt.allocPrint(a, " Net {s}  ·  VAT {s}", .{ try zigferd.formatFixed2(a, t.line_total), try zigferd.formatFixed2(a, t.tax_total) }) },
        .{ .text = vat.items, .style = .{ .fg = color.hint } },
        .{ .text = try std.fmt.allocPrint(a, "  ·  Total {s} {s}", .{ try zigferd.formatFixed2(a, t.grand_total), inv.currency.text }), .style = .{ .bold = true } },
    });
}

fn status(self: *Editor, a: Allocator, chk: Check) Allocator.Error!vxfw.Widget {
    if (self.prompt) |kind| {
        const label = switch (kind) {
            .save_pdf => " Save PDF as: ",
            .save_json => " Save JSON draft as: ",
            .quit => return text(a, " The draft has unsaved changes. Quit anyway? (y/n)", .{ .bold = true }),
            .overwrite => return text(a, try std.fmt.allocPrint(a, " {s} Overwrite? (y/n)", .{self.notice.buf[0..self.notice.len]}), .{ .bold = true }),
            .restore => return text(a, " An unsaved invoice from an earlier session was found. Restore it? (y/n)", .{ .bold = true }),
        };
        self.prompt_field.style = .{ .bg = color.focus_bg };
        return flexRow(a, &.{
            .init(try text(a, label, .{ .bold = true }), 0),
            .init(self.prompt_field.widget(), 1),
        });
    }
    if (self.notice.len > 0) {
        const n = &self.notice;
        return text(a, try std.fmt.allocPrint(a, " {s} {s}", .{ if (n.is_error) "✗" else "✓", n.buf[0..n.len] }), .{ .fg = if (n.is_error) color.red else color.green });
    }
    return switch (chk) {
        .valid => text(a, " ✓ Valid. Ctrl-S saves the PDF.", .{ .fg = color.green }),
        .invalid => |inv| text(a, try std.fmt.allocPrint(a, " ✗ {s}{s}", .{ try location(a, inv.at), inv.msg }), .{ .fg = color.red }),
    };
}

fn location(a: Allocator, at: ?Pos) Allocator.Error![]const u8 {
    const pos = at orelse return "";
    if (pos.row < seller_row) return std.fmt.allocPrint(a, "{s}: ", .{header_specs[pos.row].label});
    if (pos.row < buyer_row) return std.fmt.allocPrint(a, "Seller {s}: ", .{party_specs[pos.row - seller_row].label});
    if (pos.row < items_row) return std.fmt.allocPrint(a, "Buyer {s}: ", .{party_specs[pos.row - buyer_row].label});
    return std.fmt.allocPrint(a, "Item {d} {s}: ", .{ pos.row - items_row + 1, item_specs[pos.col].label });
}

// Widgets live in the frame arena; libvaxis draws them and keeps nothing.

fn text(a: Allocator, s: []const u8, style: vaxis.Style) Allocator.Error!vxfw.Widget {
    return textAligned(a, s, style, .left);
}

fn textAligned(a: Allocator, s: []const u8, style: vaxis.Style, alignment: @FieldType(vxfw.Text, "text_align")) Allocator.Error!vxfw.Widget {
    const t = try a.create(vxfw.Text);
    t.* = .{ .text = s, .style = style, .softwrap = false, .text_align = alignment };
    return t.widget();
}

fn heading(a: Allocator, title: []const u8) Allocator.Error!vxfw.Widget {
    return text(a, try std.fmt.allocPrint(a, " {s}", .{title}), .{ .fg = color.heading, .bold = true });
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
};

test "typing a complete invoice makes it valid" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var h = try Harness.init();
    defer h.deinit();

    try std.testing.expect(try h.editor.check(a) == .invalid);
    try h.typeText("RE-1");
    try h.press(.{ .codepoint = Key.tab });
    try h.typeText("2024-06-01");
    try h.editor.setFocus(&h.ctx, .{ .row = seller_row });
    try h.typeText("Müller GmbH");
    try h.editor.setFocus(&h.ctx, .{ .row = buyer_row });
    try h.typeText("Kunde AG");
    try h.editor.setFocus(&h.ctx, .{ .row = items_row });
    for ([_][]const u8{ "Beratung", "10", "hur", "100,50", "19" }) |v| {
        try h.typeText(v);
        try h.press(.{ .codepoint = Key.enter });
    }

    const chk = try h.editor.check(a);
    try std.testing.expect(chk == .valid);
    try std.testing.expectEqual(@as(zigferd.Cents, 119595), chk.valid.totals.grand_total);
    try std.testing.expectEqualStrings("Müller GmbH", chk.valid.seller.name);
    try std.testing.expect(h.editor.dirty);
}

test "errors point at the field" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var h = try Harness.init();
    defer h.deinit();

    try h.editor.load(try zigferd.decodeJson(a,
        \\{ "invoiceNumber": "1", "issueDate": "2024-01-01", "seller": {"name":"S"}, "buyer": {"name":"B"},
        \\  "items": [{"description":"a","quantity":1,"unitPrice":1,"taxRate":0}, {"description":"b","quantity":1,"unit":"piece","unitPrice":1,"taxRate":0}] }
    ), "x");
    try std.testing.expectEqual(@as(usize, 2), h.editor.items.items.len);
    const chk = try h.editor.check(a);
    try std.testing.expectEqual(Pos{ .row = items_row + 1, .col = @backingInt(I.unit) }, chk.invalid.at.?);

    try h.editor.setFocus(&h.ctx, .{ .row = items_row, .col = @backingInt(I.quantity) });
    try h.typeText("x");
    const nan = try h.editor.check(a);
    try std.testing.expectEqualStrings("Not a number.", nan.invalid.msg);
    try std.testing.expectEqual(h.editor.focus, nan.invalid.at.?);
}

test "a blank number is missing, not zero" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var h = try Harness.init();
    defer h.deinit();
    try h.editor.load(try zigferd.decodeJson(a,
        \\{ "invoiceNumber": "1", "issueDate": "2024-01-01", "seller": {"name":"S"}, "buyer": {"name":"B"},
        \\  "items": [{"description":"a","quantity":1,"unitPrice":1}] }
    ), "x");
    const chk = try h.editor.check(a);
    try std.testing.expectEqual(Pos{ .row = items_row, .col = @backingInt(I.tax_rate) }, chk.invalid.at.?);
    try std.testing.expectEqualStrings(zigferd.message(error.MissingTaxRate), chk.invalid.msg);
}

test "items can be added and deleted" {
    var h = try Harness.init();
    defer h.deinit();
    try h.editor.setFocus(&h.ctx, .{ .row = items_row });
    try h.press(.{ .codepoint = 'n', .mods = .{ .ctrl = true } });
    try std.testing.expectEqual(@as(usize, 2), h.editor.items.items.len);
    try std.testing.expectEqual(items_row + 1, h.editor.focus.row);
    try h.press(.{ .codepoint = 'd', .mods = .{ .ctrl = true } });
    try h.press(.{ .codepoint = 'd', .mods = .{ .ctrl = true } });
    try std.testing.expectEqual(@as(usize, 0), h.editor.items.items.len);
    try std.testing.expectEqual(items_row - 1, h.editor.focus.row);
}

const valid_json =
    \\{ "invoiceNumber": "RE 1/2", "issueDate": "2024-01-01", "seller": {"name":"S"}, "buyer": {"name":"B"},
    \\  "items": [{"description":"a","quantity":1,"unitPrice":1,"taxRate":19}, {"description":"b","quantity":2,"unitPrice":1,"taxRate":19}] }
;

fn loadValid(h: *Harness, a: Allocator) !void {
    try h.editor.load(try zigferd.decodeJson(a, valid_json), "");
}

fn ctrl(c: u21) Key {
    return .{ .codepoint = c, .mods = .{ .ctrl = true } };
}

fn char(comptime c: u8) Key {
    return .{ .codepoint = c, .text = &.{c} };
}

test "save prompt proposes a path from the invoice number" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var h = try Harness.init();
    defer h.deinit();
    try loadValid(&h, arena.allocator());
    try h.press(ctrl('s'));
    try std.testing.expectEqual(PromptKind.save_pdf, h.editor.prompt.?);
    try std.testing.expectEqualStrings("RE_1_2.pdf", try value(arena.allocator(), &h.editor.prompt_field));
    try h.press(.{ .codepoint = Key.escape });
    try std.testing.expect(h.editor.prompt == null);
}

test "saving an invalid invoice as PDF focuses the problem instead of asking for a path" {
    var h = try Harness.init();
    defer h.deinit();
    try h.editor.setFocus(&h.ctx, .{ .row = buyer_row });
    try h.press(ctrl('s'));
    try std.testing.expect(h.editor.prompt == null);
    try std.testing.expectEqual(Pos{ .row = @backingInt(H.number) }, h.editor.focus);
    try std.testing.expect(h.editor.notice.is_error);
}

test "the PDF is saved together with its draft, asking before overwriting" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var h = try Harness.init();
    defer h.deinit();
    h.editor.dir = tmp.dir;
    try loadValid(&h, a);
    h.editor.markChanged();

    try h.press(ctrl('s'));
    try h.press(.{ .codepoint = Key.enter });
    try std.testing.expect(!h.editor.dirty);
    const pdf = try tmp.dir.readFileAlloc(std.testing.io, "RE_1_2.pdf", a, .limited(1 << 20));
    try std.testing.expect(std.mem.startsWith(u8, pdf, "%PDF"));
    const json = try tmp.dir.readFileAlloc(std.testing.io, "RE_1_2.json", a, .limited(1 << 20));
    try std.testing.expectEqualStrings("RE 1/2", (try zigferd.decodeJson(a, json)).invoiceNumber);

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "RE_1_2.json", .data = "keep" });
    try h.press(ctrl('o'));
    try h.press(.{ .codepoint = Key.enter });
    try std.testing.expectEqual(PromptKind.overwrite, h.editor.prompt.?);
    try h.press(char('n'));
    try std.testing.expectEqualStrings("keep", try tmp.dir.readFileAlloc(std.testing.io, "RE_1_2.json", a, .limited(1 << 20)));
    try h.press(ctrl('o'));
    try h.press(.{ .codepoint = Key.enter });
    try h.press(char('y'));
    try std.testing.expect(h.editor.prompt == null);
    try std.testing.expect(!std.mem.eql(u8, "keep", try tmp.dir.readFileAlloc(std.testing.io, "RE_1_2.json", a, .limited(1 << 20))));
}

test "a deleted item comes back with Ctrl-Z" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var h = try Harness.init();
    defer h.deinit();
    try loadValid(&h, arena.allocator());
    try h.editor.setFocus(&h.ctx, .{ .row = items_row });
    try h.press(ctrl('d'));
    try std.testing.expectEqual(@as(usize, 1), h.editor.items.items.len);
    try h.press(ctrl('z'));
    try std.testing.expectEqual(@as(usize, 2), h.editor.items.items.len);
    try std.testing.expectEqualStrings("a", try value(arena.allocator(), &h.editor.items.items[0].fields[0]));
    try std.testing.expectEqual(Pos{ .row = items_row }, h.editor.focus);
}

test "unsaved changes are autosaved and offered on the next start" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    {
        var h = try Harness.init();
        defer h.deinit();
        h.editor.dir = tmp.dir;
        try h.editor.setRecoveryPath(std.testing.io, "state/recovery.json", true);
        try std.testing.expect(h.editor.prompt == null);
        try h.typeText("RE-9");
        try h.editor.setFocus(&h.ctx, .{ .row = items_row, .col = @backingInt(I.quantity) });
        try h.typeText("x");
        h.editor.autosave(std.testing.io);
    }
    var h = try Harness.init();
    defer h.deinit();
    h.editor.dir = tmp.dir;
    try h.editor.setRecoveryPath(std.testing.io, "state/recovery.json", true);
    try std.testing.expectEqual(PromptKind.restore, h.editor.prompt.?);
    try h.press(char('y'));
    try std.testing.expectEqualStrings("RE-9", try value(a, &h.editor.header[0]));
    try std.testing.expect(h.editor.dirty);

    // Saving the draft makes the recovery file obsolete.
    try h.press(ctrl('o'));
    try h.press(.{ .codepoint = Key.enter });
    try std.testing.expectError(error.FileNotFound, tmp.dir.access(std.testing.io, "state/recovery.json", .{}));
}

test "quitting with unsaved changes asks first" {
    var h = try Harness.init();
    defer h.deinit();
    try h.typeText("x");
    try h.press(.{ .codepoint = 'q', .mods = .{ .ctrl = true } });
    try std.testing.expect(!h.ctx.quit);
    try h.press(.{ .codepoint = 'n', .text = "n" });
    try std.testing.expect(!h.ctx.quit and h.editor.prompt == null);
    try h.press(.{ .codepoint = 'q', .mods = .{ .ctrl = true } });
    try h.press(.{ .codepoint = 'y', .text = "y" });
    try std.testing.expect(h.ctx.quit);
}

test "draws without a terminal" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var h = try Harness.init();
    defer h.deinit();
    try h.editor.load(try zigferd.decodeJson(arena.allocator(), zigferd.example_json), "example");
    vxfw.DrawContext.init(.unicode);
    const surface = try h.editor.draw(.{
        .arena = arena.allocator(),
        .min = .{},
        .max = .{ .width = 100, .height = 30 },
        .cell_size = .{ .width = 10, .height = 20 },
    });
    try std.testing.expectEqual(@as(usize, 5), surface.children.len);
}
