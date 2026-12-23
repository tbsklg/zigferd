//! The editor's files: drafts and PDFs, the recovery file and the profile.
const std = @import("std");
const zigferd = @import("zigferd");
const text = @import("text.zig");
const Editor = @import("Editor.zig");
const prompt_shell = @import("prompt_shell.zig");
const Allocator = std.mem.Allocator;
const Io = std.Io;

const max_input = 16 * 1024 * 1024;

/// The files a save writes: the PDF also writes the draft next to it, so
/// the invoice stays editable.
fn savePaths(e: *const Editor, a: Allocator, kind: Editor.SaveKind) Allocator.Error![]const []const u8 {
    const json = try std.mem.concat(a, u8, &.{ e.stem.items, ".json" });
    return switch (kind) {
        .json => a.dupe([]const u8, &.{json}),
        .pdf => a.dupe([]const u8, &.{ try std.mem.concat(a, u8, &.{ e.stem.items, ".pdf" }), json }),
    };
}

/// The first file the save would overwrite.
pub fn targetExists(e: *Editor, a: Allocator, io: Io, kind: Editor.SaveKind) Allocator.Error!?[]const u8 {
    for (try savePaths(e, a, kind)) |p| {
        e.dir.access(io, p, .{}) catch continue;
        return p;
    }
    return null;
}

pub fn save(e: *Editor, io: Io, kind: Editor.SaveKind) void {
    var arena = std.heap.ArenaAllocator.init(e.gpa);
    defer arena.deinit();
    saveIn(e, arena.allocator(), io, kind) catch |err| switch (err) {
        error.OutOfMemory => e.setNotice(.failure, text.out_of_memory, .{}),
        error.NotANumber => e.setNotice(.failure, text.not_saved_nan, .{}),
        error.Invalid, error.WriteFailed => {},
    };
}

fn saveIn(e: *Editor, a: Allocator, io: Io, kind: Editor.SaveKind) error{ OutOfMemory, NotANumber, Invalid, WriteFailed }!void {
    const paths = try savePaths(e, a, kind);
    const d = try e.draft(a);
    if (kind == .pdf) {
        const inv = (try e.check(a)).invoice orelse {
            e.setNotice(.failure, text.not_saved, .{});
            return error.Invalid;
        };
        try writeFile(e, io, paths[0], try zigferd.renderPdf(a, inv));
    }
    try writeFile(e, io, paths[paths.len - 1], try zigferd.encodeJson(a, d));
    e.draft_state = .saved;
    deleteRecovery(e, io);
    switch (kind) {
        .pdf => {
            e.setNotice(.info, text.wrote_pdf, .{ paths[0], paths[1] });
            try rememberInvoice(e, io, d);
        },
        .json => e.setNotice(.info, text.wrote, .{paths[0]}),
    }
}

fn writeFile(e: *Editor, io: Io, path: []const u8, data: []const u8) error{WriteFailed}!void {
    e.dir.writeFile(io, .{ .sub_path = path, .data = data }) catch |err| {
        e.setNotice(.failure, text.write_failed, .{ path, @errorName(err) });
        return error.WriteFailed;
    };
}

/// Replaces the form with the draft at `path`.
pub fn open(e: *Editor, io: Io, path: []const u8) Allocator.Error!void {
    var arena = std.heap.ArenaAllocator.init(e.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const json = e.dir.readFileAlloc(io, path, a, .limited(max_input)) catch |err|
        return e.setNotice(.failure, text.read_failed, .{ path, @errorName(err) });
    const d = zigferd.decodeJson(a, json) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return e.setNotice(.failure, text.not_a_draft, .{path}),
    };
    try e.clear();
    try e.load(d, Editor.stripExtension(path));
    e.draft_state = .saved;
    e.recovery_state = .written;
    e.setNotice(.info, text.opened, .{path});
}

/// The `.json` files in `e.dir`, newest first, for the open prompt.
/// Unreadable folders just give no suggestions.
pub fn listDrafts(e: *Editor, io: Io) Allocator.Error!void {
    for (e.drafts.items) |n| e.gpa.free(n);
    e.drafts.clearRetainingCapacity();
    var dir = e.dir.openDir(io, ".", .{ .iterate = true }) catch return;
    defer dir.close(io);
    const Found = struct { name: []u8, mtime: i96 };
    var found: std.ArrayList(Found) = .empty;
    defer found.deinit(e.gpa);
    var it = dir.iterate();
    while (it.next(io) catch null) |entry| {
        if (entry.kind != .file or !std.mem.endsWith(u8, entry.name, ".json")) continue;
        const st = dir.statFile(io, entry.name, .{}) catch continue;
        const name = try e.gpa.dupe(u8, entry.name);
        found.append(e.gpa, .{ .name = name, .mtime = st.mtime.nanoseconds }) catch |err| {
            e.gpa.free(name);
            return err;
        };
    }
    std.mem.sort(Found, found.items, {}, struct {
        fn newer(_: void, x: Found, y: Found) bool {
            return x.mtime > y.mtime or (x.mtime == y.mtime and std.mem.lessThan(u8, x.name, y.name));
        }
    }.newer);
    try e.drafts.ensureTotalCapacity(e.gpa, found.items.len);
    for (found.items) |f| e.drafts.appendAssumeCapacity(f.name);
}

// ---------------------------------------------------------------- recovery

/// Enables autosave to `path`. If a recovery file from an earlier session
/// exists, asks whether to restore it.
pub const EarlierRecovery = enum { offer_restore, ignore };

pub fn setRecoveryPath(e: *Editor, io: Io, path: []const u8, earlier: EarlierRecovery) Allocator.Error!void {
    e.recovery_path.clearRetainingCapacity();
    try e.recovery_path.appendSlice(e.gpa, path);
    switch (earlier) {
        .ignore => return,
        .offer_restore => {},
    }
    e.dir.access(io, path, .{}) catch return;
    e.prompt = .{ .question = .restore };
}

pub fn autosave(e: *Editor, io: Io) void {
    switch (e.recovery_state) {
        .written => return,
        .changes_to_write => {},
    }
    if (e.recovery_path.items.len == 0) return;
    var arena = std.heap.ArenaAllocator.init(e.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const json = zigferd.encodeJson(a, e.draftLenient(a) catch return) catch return;
    writeCreatingDir(e, io, e.recovery_path.items, json) catch return;
    e.recovery_state = .written;
}

pub fn deleteRecovery(e: *Editor, io: Io) void {
    e.recovery_state = .written;
    if (e.recovery_path.items.len == 0) return;
    e.dir.deleteFile(io, e.recovery_path.items) catch {};
}

pub fn restoreRecovery(e: *Editor, io: Io) Allocator.Error!void {
    var arena = std.heap.ArenaAllocator.init(e.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const json = e.dir.readFileAlloc(io, e.recovery_path.items, a, .limited(max_input)) catch |err|
        return e.setNotice(.failure, text.read_failed, .{ e.recovery_path.items, @errorName(err) });
    const d = zigferd.decodeJson(a, json) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return e.setNotice(.failure, text.recovery_damaged, .{}),
    };
    try e.clear();
    try e.load(d, "");
    e.markChanged();
    e.setNotice(.info, text.restored, .{});
}

fn writeCreatingDir(e: *Editor, io: Io, path: []const u8, data: []const u8) !void {
    if (std.fs.path.dirname(path)) |d| try e.dir.createDirPath(io, d);
    try e.dir.writeFile(io, .{ .sub_path = path, .data = data });
}

// ---------------------------------------------------------------- profile

/// Reads the profile at `path` if there is one; later changes are written
/// back there.
pub fn loadProfile(e: *Editor, io: Io, path: []const u8) Allocator.Error!void {
    e.profile_path.clearRetainingCapacity();
    try e.profile_path.appendSlice(e.gpa, path);
    const a = e.profile_arena.allocator();
    const src = e.dir.readFileAlloc(io, path, a, .limited(max_input)) catch |err| switch (err) {
        error.FileNotFound => return,
        else => return e.setNotice(.failure, text.read_failed, .{ path, @errorName(err) }),
    };
    e.profile = zigferd.decodeProfile(a, src) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return e.setNotice(.failure, text.not_a_draft, .{path}),
    };
}

/// After writing a PDF: remember its number and buyer, and the seller if
/// there is no profile yet, so the next invoice starts from them.
fn rememberInvoice(e: *Editor, io: Io, d: zigferd.Draft) Allocator.Error!void {
    const a = e.profile_arena.allocator();
    var p = e.profile;
    p.lastInvoiceNumber = try a.dupe(u8, d.invoiceNumber);
    p.customers = try zigferd.rememberCustomer(a, p.customers, try dupeParty(a, d.buyer));
    if (std.mem.trim(u8, p.seller.name, " ").len == 0) {
        p.seller = try dupeParty(a, d.seller);
        p.currency = try a.dupe(u8, d.currency);
    }
    e.profile = p;
    writeProfile(e, io) catch |err| e.setNotice(.failure, text.profile_failed, .{@errorName(err)});
}

/// Alt-P: the current seller and currency become the profile's.
pub fn saveSellerProfile(e: *Editor, io: Io) void {
    saveSellerIn(e, io) catch |err| return e.setNotice(.failure, text.profile_failed, .{@errorName(err)});
    e.setNotice(.info, text.profile_saved, .{});
}

fn saveSellerIn(e: *Editor, io: Io) !void {
    var arena = std.heap.ArenaAllocator.init(e.gpa);
    defer arena.deinit();
    const d = try e.draftLenient(arena.allocator());
    const a = e.profile_arena.allocator();
    e.profile.seller = try dupeParty(a, d.seller);
    e.profile.currency = try a.dupe(u8, d.currency);
    try writeProfile(e, io);
}

fn writeProfile(e: *Editor, io: Io) !void {
    if (e.profile_path.items.len == 0) return;
    var arena = std.heap.ArenaAllocator.init(e.gpa);
    defer arena.deinit();
    try writeCreatingDir(e, io, e.profile_path.items, try zigferd.encodeProfile(arena.allocator(), e.profile));
}

fn dupeParty(a: Allocator, p: zigferd.DraftParty) Allocator.Error!zigferd.DraftParty {
    var out = p;
    inline for (@typeInfo(zigferd.DraftParty).@"struct".field_names) |name| {
        @field(out, name) = try a.dupe(u8, @field(p, name));
    }
    return out;
}

// ---------------------------------------------------------------- tests

const Key = @import("vaxis").Key;
const vxfw = @import("vaxis").vxfw;

const Harness = struct {
    editor: *Editor,
    ctx: vxfw.EventContext,
    tmp: std.testing.TmpDir,

    fn init() !Harness {
        const editor = try Editor.create(std.testing.allocator);
        const tmp = std.testing.tmpDir(.{});
        editor.dir = tmp.dir;
        return .{ .editor = editor, .tmp = tmp, .ctx = .{ .io = std.testing.io, .alloc = std.testing.allocator, .cmds = .empty } };
    }

    fn deinit(h: *Harness) void {
        h.ctx.cmds.deinit(std.testing.allocator);
        h.editor.destroy();
        h.tmp.cleanup();
    }

    fn press(h: *Harness, key: Key) !void {
        h.ctx.consume_event = false;
        try h.editor.captureKey(&h.ctx, key);
        if (h.ctx.consume_event or h.ctx.quit) return;
        const target = if (h.editor.prompt != null) &h.editor.prompt_field else h.editor.field(h.editor.focus);
        try target.handleEvent(&h.ctx, .{ .key_press = key });
    }

    fn typeText(h: *Harness, s: []const u8) !void {
        for (s) |*c| try h.press(.{ .codepoint = c.*, .text = c[0..1] });
    }

    fn read(h: *Harness, a: Allocator, path: []const u8) ![]u8 {
        return h.tmp.dir.readFileAlloc(std.testing.io, path, a, .limited(1 << 20));
    }
};

fn ctrl(c: u21) Key {
    return .{ .codepoint = c, .mods = .{ .ctrl = true } };
}

const enter: Key = .{ .codepoint = Key.enter };

const valid_json =
    \\{ "invoiceNumber": "RE 1/2", "issueDate": "2024-01-01", "seller": {"name":"S"}, "buyer": {"name":"Kunde AG", "city":"Köln"},
    \\  "items": [{"description":"a","quantity":1,"unitPrice":1,"taxRate":19}] }
;

test "the PDF is saved with its draft, asking before overwriting" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var h = try Harness.init();
    defer h.deinit();
    try h.editor.load(try zigferd.decodeJson(a, valid_json), "");
    h.editor.markChanged();

    try h.press(ctrl('p'));
    try h.press(enter);
    try std.testing.expectEqual(Editor.DraftState.saved, h.editor.draft_state);
    try std.testing.expect(std.mem.startsWith(u8, try h.read(a, "RE_1_2.pdf"), "%PDF"));
    try std.testing.expectEqualStrings("RE 1/2", (try zigferd.decodeJson(a, try h.read(a, "RE_1_2.json"))).invoiceNumber);

    try h.tmp.dir.writeFile(std.testing.io, .{ .sub_path = "RE_1_2.json", .data = "keep" });
    try h.press(ctrl('s'));
    try h.press(enter);
    try std.testing.expectEqual(Editor.Prompt{ .question = .{ .overwrite = .json } }, h.editor.prompt.?);
    try h.typeText("n");
    try std.testing.expectEqualStrings("keep", try h.read(a, "RE_1_2.json"));
    try h.press(ctrl('s'));
    try h.press(enter);
    try h.typeText("y");
    try std.testing.expect(h.editor.prompt == null);
    try std.testing.expect(!std.mem.eql(u8, "keep", try h.read(a, "RE_1_2.json")));
}

test "writing a PDF remembers the number, the buyer and a first seller" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var h = try Harness.init();
    defer h.deinit();
    try loadProfile(h.editor, std.testing.io, "config/profile.ziggy");
    try h.editor.load(try zigferd.decodeJson(a, valid_json), "");
    try h.press(ctrl('p'));
    try h.press(enter);

    const p = try zigferd.decodeProfile(a, try h.read(a, "config/profile.ziggy"));
    try std.testing.expectEqualStrings("RE 1/2", p.lastInvoiceNumber);
    try std.testing.expectEqualStrings("S", p.seller.name);
    try std.testing.expectEqualStrings("Köln", p.customers[0].city);

    // A later Alt-P replaces the seller.
    try h.editor.setFocus(&h.ctx, .{ .row = Editor.seller_row });
    try h.press(ctrl('u'));
    try h.typeText("Neu GmbH");
    try h.press(.{ .codepoint = 'p', .mods = .{ .alt = true } });
    const again = try zigferd.decodeProfile(a, try h.read(a, "config/profile.ziggy"));
    try std.testing.expectEqualStrings("Neu GmbH", again.seller.name);
    try std.testing.expectEqualStrings("RE 1/2", again.lastInvoiceNumber);
}

test "Ctrl-O suggests the drafts in the folder, newest first" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var h = try Harness.init();
    defer h.deinit();
    const io = std.testing.io;
    for ([_][]const u8{ "RE-1.json", "RE-2.json", "Angebot.json", "notes.txt" }, 0..) |name, i| {
        try h.tmp.dir.writeFile(io, .{ .sub_path = name, .data = valid_json });
        const f = try h.tmp.dir.openFile(io, name, .{ .mode = .read_write });
        defer f.close(io);
        const t: Io.Timestamp = .{ .nanoseconds = @as(i96, @intCast(i + 1)) * std.time.ns_per_s };
        try f.setTimestamps(io, .{ .access_timestamp = .{ .new = t }, .modify_timestamp = .{ .new = t } });
    }
    try h.press(ctrl('o'));
    try std.testing.expectEqualDeep(@as([]const []const u8, &.{ "Angebot.json", "RE-2.json", "RE-1.json" }), try prompt_shell.draftMatches(h.editor, a));

    try h.typeText("re");
    try std.testing.expectEqualDeep(@as([]const []const u8, &.{ "RE-2.json", "RE-1.json" }), try prompt_shell.draftMatches(h.editor, a));
    try h.press(.{ .codepoint = Key.down });
    try h.press(.{ .codepoint = Key.down });
    try std.testing.expectEqualStrings("RE-1.json", try Editor.value(a, &h.editor.prompt_field));
    try h.press(.{ .codepoint = Key.tab });
    try std.testing.expectEqualStrings("RE-2.json", try Editor.value(a, &h.editor.prompt_field));
    // The choice does not narrow the list; only typing does.
    try std.testing.expectEqual(@as(usize, 2), (try prompt_shell.draftMatches(h.editor, a)).len);
    try h.press(enter);
    try std.testing.expectEqualStrings("RE-2", h.editor.stem.items);
}

test "Ctrl-O opens a draft" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var h = try Harness.init();
    defer h.deinit();
    try h.tmp.dir.writeFile(std.testing.io, .{ .sub_path = "old.json", .data = valid_json });
    try h.tmp.dir.writeFile(std.testing.io, .{ .sub_path = "bad.json", .data = "nope" });
    try h.press(ctrl('o'));
    try h.typeText("bad.json");
    try h.press(enter);
    try std.testing.expectEqual(Editor.NoticeKind.failure, h.editor.notice.kind);
    try h.press(ctrl('o'));
    try h.typeText("old.json");
    try h.press(enter);
    try std.testing.expectEqualStrings("RE 1/2", try Editor.value(a, &h.editor.header[0]));
    try std.testing.expectEqualStrings("old", h.editor.stem.items);
    try std.testing.expectEqual(Editor.DraftState.saved, h.editor.draft_state);
}

test "unsaved changes are autosaved and offered on the next start" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    {
        const e = try Editor.create(std.testing.allocator);
        defer e.destroy();
        e.dir = tmp.dir;
        try setRecoveryPath(e, std.testing.io, "state/recovery.json", .offer_restore);
        try std.testing.expect(e.prompt == null);
        try Editor.setText(&e.header[0], "RE-9");
        try Editor.setText(&e.items.items[0].fields[1], "x");
        e.markChanged();
        autosave(e, std.testing.io);
    }
    var h = try Harness.init();
    defer h.deinit();
    h.editor.dir = tmp.dir;
    try setRecoveryPath(h.editor, std.testing.io, "state/recovery.json", .offer_restore);
    try std.testing.expectEqual(Editor.Prompt{ .question = .restore }, h.editor.prompt.?);
    try h.typeText("y");
    try std.testing.expectEqualStrings("RE-9", try Editor.value(a, &h.editor.header[0]));
    try std.testing.expectEqual(Editor.DraftState.unsaved_changes, h.editor.draft_state);

    // Saving the draft makes the recovery file obsolete.
    try h.press(ctrl('s'));
    try h.press(enter);
    try std.testing.expectError(error.FileNotFound, tmp.dir.access(std.testing.io, "state/recovery.json", .{}));
}
