//! Terminal UI for entering an invoice: `zigferd-tui [draft.json]`.
const std = @import("std");
const vxfw = @import("vaxis").vxfw;
const zigferd = @import("zigferd");
const Editor = @import("Editor.zig");

const max_input = 16 * 1024 * 1024;

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = init.gpa;

    const editor = try Editor.create(gpa);
    defer editor.destroy();

    var args = init.minimal.args.iterate();
    _ = args.skip();
    if (args.next()) |path| try load(gpa, io, editor, path);

    var buffer: [1024]u8 = undefined;
    var app: vxfw.App = try .init(io, gpa, init.environ_map, &buffer);
    defer app.deinit();
    try app.run(editor.widget(), .{});
}

fn load(gpa: std.mem.Allocator, io: std.Io, editor: *Editor, path: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const json = try std.Io.Dir.cwd().readFileAlloc(io, path, a, .limited(max_input));
    const draft = zigferd.decodeJson(a, json) catch |e| {
        var err_buf: [256]u8 = undefined;
        var stderr: std.Io.File.Writer = .init(.stderr(), io, &err_buf);
        try stderr.interface.print("error: {s}: {s}\n", .{ path, zigferd.message(e) });
        try stderr.interface.flush();
        std.process.exit(1);
    };
    const stem = if (std.mem.endsWith(u8, path, ".json")) path[0 .. path.len - ".json".len] else path;
    try editor.load(draft, stem);
}

test {
    _ = Editor;
}
