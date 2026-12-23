//! C ABI for non-Zig programs. The same exports form the WebAssembly module
//! used by the website. Keep in sync with `include/zigferd.h`.
const std = @import("std");
const builtin = @import("builtin");
const zigferd = @import("zigferd");

const allocator = if (builtin.cpu.arch.isWasm()) std.heap.wasm_allocator else std.heap.smp_allocator;

pub const Result = extern struct {
    data: ?[*]u8 = null,
    len: usize = 0,
    error_item: i32 = -1,
};

/// Status codes are part of the ABI: append new errors, never reorder.
const codes = [_]zigferd.ParseError{
    error.OutOfMemory,
    error.InvalidJson,
    error.MissingInvoiceNumber,
    error.MissingIssueDate,
    error.InvalidIssueDate,
    error.InvalidDueDate,
    error.InvalidCurrency,
    error.MissingSellerName,
    error.MissingBuyerName,
    error.InvalidSellerCountry,
    error.InvalidBuyerCountry,
    error.NoItems,
    error.TooManyItems,
    error.MissingItemDescription,
    error.InvalidUnit,
    error.InvalidQuantity,
    error.InvalidUnitPrice,
    error.InvalidTaxRate,
    error.AmountTooLarge,
    error.MissingQuantity,
    error.MissingUnitPrice,
    error.MissingTaxRate,
    error.InvalidZiggy,
    error.InvalidPeriodStart,
    error.InvalidPeriodEnd,
    error.PeriodEndBeforeStart,
    error.InvalidItemPeriodStart,
    error.InvalidItemPeriodEnd,
    error.ItemPeriodEndBeforeStart,
};

comptime {
    @setEvalBranchQuota(100_000);
    for (@typeInfo(zigferd.ParseError).error_set.error_names.?) |name| {
        for (codes) |c| {
            if (std.mem.eql(u8, @errorName(c), name)) break;
        } else @compileError("no C status code for error." ++ name);
    }
}

fn status(e: zigferd.ParseError) c_int {
    for (codes, 1..) |c, i| if (c == e) return @intCast(i);
    unreachable;
}

fn fromStatus(code: c_int) ?zigferd.ParseError {
    if (code < 1 or code > codes.len) return null;
    return codes[@intCast(code - 1)];
}

export fn zigferd_alloc(len: usize) ?[*]u8 {
    const slice = allocator.alloc(u8, len) catch return null;
    return slice.ptr;
}

export fn zigferd_free(ptr: ?[*]u8, len: usize) void {
    if (ptr) |p| allocator.free(p[0..len]);
}

export fn zigferd_generate(json: [*]const u8, json_len: usize, out: *Result) c_int {
    var diag: zigferd.Diagnostic = .{};
    const pdf = zigferd.generate(allocator, json[0..json_len], &diag) catch |e| return fail(out, e, diag);
    out.* = .{ .data = pdf.ptr, .len = pdf.len };
    return 0;
}

export fn zigferd_totals(json: [*]const u8, json_len: usize, out: *Result) c_int {
    var diag: zigferd.Diagnostic = .{};
    const bytes = totalsJson(json[0..json_len], &diag) catch |e| return fail(out, e, diag);
    out.* = .{ .data = bytes.ptr, .len = bytes.len };
    return 0;
}

export fn zigferd_check(json: [*]const u8, json_len: usize, out: *Result) c_int {
    const bytes = problemsJson(json[0..json_len]) catch |e| return fail(out, e, .{});
    out.* = .{ .data = bytes.ptr, .len = bytes.len };
    return 0;
}

fn problemsJson(json: []const u8) zigferd.ParseError![]u8 {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const problems = try zigferd.check(a, try zigferd.decodeJson(a, json));
    const Entry = struct { status: c_int, name: []const u8, message: []const u8, item: i32 };
    const entries = try a.alloc(Entry, problems.len);
    for (problems, entries) |p, *e| e.* = .{
        .status = status(p.err),
        .name = @errorName(p.err),
        .message = zigferd.message(p.err),
        .item = if (p.item) |i| @intCast(i) else -1,
    };
    return std.json.Stringify.valueAlloc(allocator, entries, .{});
}

export fn zigferd_error_name(code: c_int) [*:0]const u8 {
    const e = fromStatus(code) orelse return if (code == 0) "Ok" else "Unknown";
    return @errorName(e);
}

export fn zigferd_error_message(code: c_int) [*:0]const u8 {
    const e = fromStatus(code) orelse return if (code == 0) "" else "Unknown error.";
    return zigferd.message(e);
}

fn fail(out: *Result, e: zigferd.ParseError, diag: zigferd.Diagnostic) c_int {
    out.* = .{ .error_item = if (diag.item) |i| @intCast(i) else -1 };
    return status(e);
}

fn totalsJson(json: []const u8, diag: *zigferd.Diagnostic) zigferd.ParseError![]u8 {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const inv = try zigferd.parseJson(a, json, diag);
    const t = inv.totals;

    const Group = struct { rate: []const u8, basis: []const u8, tax: []const u8 };
    const groups = try a.alloc(Group, t.groups.len);
    for (t.groups, groups) |g, *o| o.* = .{
        .rate = try zigferd.formatFixed2(a, g.rate),
        .basis = try zigferd.formatFixed2(a, g.basis),
        .tax = try zigferd.formatFixed2(a, g.tax),
    };
    return std.json.Stringify.valueAlloc(allocator, .{
        .currency = inv.currency.text,
        .lineTotal = try zigferd.formatFixed2(a, t.line_total),
        .taxTotal = try zigferd.formatFixed2(a, t.tax_total),
        .grandTotal = try zigferd.formatFixed2(a, t.grand_total),
        .vat = groups,
    }, .{});
}

test "generate returns a PDF and frees it" {
    var out: Result = .{};
    const json = zigferd.example_json;
    try std.testing.expectEqual(@as(c_int, 0), zigferd_generate(json.ptr, json.len, &out));
    defer zigferd_free(out.data, out.len);
    try std.testing.expect(std.mem.startsWith(u8, out.data.?[0..out.len], "%PDF"));
}

test "errors carry a status, name, message and item index" {
    var out: Result = .{};
    const json =
        \\{ "invoiceNumber": "1", "issueDate": "2024-01-01", "seller": {"name":"S"}, "buyer": {"name":"B"},
        \\  "items": [{"description":"a","quantity":1,"unitPrice":1,"taxRate":0}, {"description":"b","quantity":1,"unitPrice":1,"taxRate":200}] }
    ;
    const code = zigferd_totals(json.ptr, json.len, &out);
    try std.testing.expectEqualStrings("InvalidTaxRate", std.mem.span(zigferd_error_name(code)));
    try std.testing.expect(std.mem.span(zigferd_error_message(code)).len > 0);
    try std.testing.expectEqual(@as(i32, 1), out.error_item);
    try std.testing.expect(out.data == null);
}

test "totals as JSON" {
    var out: Result = .{};
    const json = zigferd.example_json;
    try std.testing.expectEqual(@as(c_int, 0), zigferd_totals(json.ptr, json.len, &out));
    defer zigferd_free(out.data, out.len);
    try std.testing.expectEqualStrings(
        \\{"currency":"EUR","lineTotal":"1515.50","taxTotal":"286.09","grandTotal":"1801.59","vat":[{"rate":"19.00","basis":"1500.00","tax":"285.00"},{"rate":"7.00","basis":"15.50","tax":"1.09"}]}
    , out.data.?[0..out.len]);
}

test "check lists all problems as JSON" {
    var out: Result = .{};
    const json =
        \\{ "issueDate": "2024-01-01", "seller": {"name":"S"}, "buyer": {"name":"B"},
        \\  "items": [{"description":"a","quantity":1,"unitPrice":1,"taxRate":0}, {"description":"b","quantity":1,"unitPrice":1,"taxRate":200}] }
    ;
    try std.testing.expectEqual(@as(c_int, 0), zigferd_check(json.ptr, json.len, &out));
    defer zigferd_free(out.data, out.len);
    try std.testing.expectEqualStrings(
        \\[{"status":3,"name":"MissingInvoiceNumber","message":"Invoice number is required.","item":-1},{"status":18,"name":"InvalidTaxRate","message":"VAT rate must be between 0 and 100.","item":1}]
    , out.data.?[0..out.len]);
}
