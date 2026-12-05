const std = @import("std");
const zigferd = @import("zigferd");

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = init.gpa;

    var err_buf: [256]u8 = undefined;
    var stderr: std.Io.File.Writer = .init(.stderr(), io, &err_buf);
    const ew = &stderr.interface;

    var it = init.minimal.args.iterate();
    _ = it.skip();
    const input_path = it.next() orelse {
        try ew.writeAll("usage: zigferd <input.json> [output.pdf]\n");
        try ew.flush();
        return error.MissingArgument;
    };
    const output_path = it.next() orelse try defaultOutput(gpa, input_path);

    const dir = std.Io.Dir.cwd();
    const json = try dir.readFileAlloc(io, input_path, gpa, .limited(16 * 1024 * 1024));
    defer gpa.free(json);

    var diag: zigferd.Diagnostic = .{};
    const pdf = zigferd.generate(gpa, json, &diag) catch |e| {
        try ew.writeAll("error: ");
        if (diag.item) |i| try ew.print("item {d}: ", .{i + 1});
        try ew.print("{s} ({s})\n", .{ zigferd.message(e), @errorName(e) });
        try ew.flush();
        std.process.exit(1);
    };
    defer gpa.free(pdf);

    try dir.writeFile(io, .{ .sub_path = output_path, .data = pdf });

    var out_buf: [256]u8 = undefined;
    var stdout: std.Io.File.Writer = .init(.stdout(), io, &out_buf);
    const ow = &stdout.interface;
    try ow.print("wrote {s} ({d} bytes)\n", .{ output_path, pdf.len });
    try ow.flush();
}

fn defaultOutput(gpa: std.mem.Allocator, input_path: []const u8) ![]const u8 {
    const stem = if (std.mem.endsWith(u8, input_path, ".json"))
        input_path[0 .. input_path.len - ".json".len]
    else
        input_path;
    if (stem.len == 0) return "invoice.pdf";
    return std.fmt.allocPrint(gpa, "{s}.pdf", .{stem});
}
