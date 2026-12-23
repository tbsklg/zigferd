//! Terminal UI for entering an invoice: `zigferd-tui [draft.json]`.
const std = @import("std");
const vxfw = @import("vaxis").vxfw;
const zigferd = @import("zigferd");
const Editor = @import("Editor.zig");
const files = @import("files.zig");

const max_input = 16 * 1024 * 1024;

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = init.gpa;
    const env = init.environ_map;
    const arena = init.arena.allocator();

    const editor = try Editor.create(gpa);
    defer editor.destroy();
    editor.lang = language(env);
    editor.today = today(io);
    if (try configPath(arena, env, "XDG_CONFIG_HOME", ".config", "profile.ziggy")) |p| try files.loadProfile(editor, io, p);

    var args = init.minimal.args.iterate();
    _ = args.skip();
    const path = args.next();
    if (path) |p| try load(gpa, io, editor, p) else try editor.prefill();
    if (try configPath(arena, env, "XDG_STATE_HOME", ".local/state", "recovery.json")) |p| {
        try files.setRecoveryPath(editor, io, p, if (path == null) .offer_restore else .ignore);
    }

    var buffer: [1024]u8 = undefined;
    var app: vxfw.App = try .init(io, gpa, env, &buffer);
    defer app.deinit();
    try app.run(editor.widget(), .{});
}

/// German if the locale says so; `ZIGFERD_LANG=de` or `en` overrides it.
fn language(env: *const std.process.Environ.Map) zigferd.Lang {
    for ([_][]const u8{ "ZIGFERD_LANG", "LC_ALL", "LC_MESSAGES", "LANG" }) |name| {
        if (env.get(name)) |v| if (v.len > 0) return .fromLocale(v);
    }
    return .en;
}

/// In UTC: the library has no time zone data, and an invoice date that is
/// off by one around midnight can be corrected with `+` / `-`.
fn today(io: std.Io) ?zigferd.Date {
    const secs = std.Io.Clock.real.now(io).toSeconds();
    return zigferd.Date.fromEpochDays(@intCast(@divFloor(secs, std.time.s_per_day)));
}

/// `$<var>/zigferd/<file>`, falling back to `~/<fallback>/zigferd/<file>` as
/// the XDG base directory spec says.
fn configPath(a: std.mem.Allocator, env: *const std.process.Environ.Map, xdg_var: []const u8, fallback: []const u8, file: []const u8) !?[]const u8 {
    if (env.get(xdg_var)) |d| if (d.len > 0) return try std.fs.path.join(a, &.{ d, "zigferd", file });
    const home = env.get("HOME") orelse return null;
    return try std.fs.path.join(a, &.{ home, fallback, "zigferd", file });
}

/// A path that does not exist yet starts a new invoice saved there.
fn load(gpa: std.mem.Allocator, io: std.Io, editor: *Editor, path: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const json = std.Io.Dir.cwd().readFileAlloc(io, path, a, .limited(max_input)) catch |e| switch (e) {
        error.FileNotFound => {
            try editor.prefill();
            return editor.stem.appendSlice(gpa, Editor.stripExtension(path));
        },
        else => fail(io, path, @errorName(e)),
    };
    const draft = zigferd.decodeJson(a, json) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => fail(io, path, zigferd.catalog.message(e, editor.lang)),
    };
    try editor.load(draft, Editor.stripExtension(path));
}

fn fail(io: std.Io, path: []const u8, why: []const u8) noreturn {
    var err_buf: [256]u8 = undefined;
    var stderr: std.Io.File.Writer = .init(.stderr(), io, &err_buf);
    stderr.interface.print("error: {s}: {s}\n", .{ path, why }) catch {};
    stderr.interface.flush() catch {};
    std.process.exit(1);
}

test {
    _ = Editor;
    _ = @import("layout.zig");
    _ = @import("date_step.zig");
    _ = @import("keymap.zig");
    _ = @import("items.zig");
    _ = @import("form_text.zig");
    _ = @import("prompt.zig");
    _ = @import("suggest.zig");
    _ = @import("form_check.zig");
    _ = @import("paths.zig");
    _ = @import("input.zig");
    _ = @import("prompt_shell.zig");
    _ = @import("screen.zig");
}
