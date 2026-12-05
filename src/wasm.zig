//! JS protocol: `alloc` an input buffer and copy JSON into it, call
//! `generate`; a non-zero result is the PDF length at `outputPtr`, zero means
//! the error name is at `errorPtr`/`errorLen`. Free the input with `dealloc`.
const std = @import("std");
const zigferd = @import("zigferd");

const allocator = std.heap.wasm_allocator;

var g_output: []u8 = &.{};
var g_error: []const u8 = &.{};

export fn alloc(len: usize) ?[*]u8 {
    const slice = allocator.alloc(u8, len) catch return null;
    return slice.ptr;
}

export fn dealloc(ptr: [*]u8, len: usize) void {
    allocator.free(ptr[0..len]);
}

export fn generate(ptr: [*]const u8, len: usize) usize {
    if (g_output.len != 0) {
        allocator.free(g_output);
        g_output = &.{};
    }
    g_error = &.{};

    const result = zigferd.generate(allocator, ptr[0..len]) catch |e| {
        g_error = @errorName(e);
        return 0;
    };
    g_output = result;
    return result.len;
}

export fn outputPtr() [*]const u8 {
    return g_output.ptr;
}

export fn outputLen() usize {
    return g_output.len;
}

export fn errorPtr() [*]const u8 {
    return g_error.ptr;
}

export fn errorLen() usize {
    return g_error.len;
}
