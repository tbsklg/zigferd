const std = @import("std");
const vaxis = @import("vaxis");
const vxfw = vaxis.vxfw;
const text = @import("text.zig");
const files = @import("files.zig");
const paths = @import("paths.zig");
const prompts = @import("prompt.zig");
const Editor = @import("Editor.zig");
const Allocator = std.mem.Allocator;
const Key = vaxis.Key;

pub fn captureKey(e: *Editor, ctx: *vxfw.EventContext, current: prompts.Prompt, key: Key) anyerror!void {
    const step = prompts.onKey(current, key);
    if (step.next == null) try close(e, ctx);
    switch (step.effect) {
        .close => {},
        .quit => {
            files.deleteRecovery(e, ctx.io);
            ctx.quit = true;
        },
        .save => |kind| files.save(e, ctx.io, kind),
        .keep_unsaved => e.setNotice(.info, text.not_saved, .{}),
        .restore_recovery => try files.restoreRecovery(e, ctx.io),
        .delete_recovery => files.deleteRecovery(e, ctx.io),
        .discard => |then| {
            files.deleteRecovery(e, ctx.io);
            try afterDiscard(e, ctx, then);
        },
        .pick_draft => |pick| try pickDraft(e, pick),
        .type_text => return Editor.forwardKey(ctx, &e.prompt_field, key),
        .type_draft_name => {
            try Editor.forwardKey(ctx, &e.prompt_field, key);
            if (pathPrompt(e)) |kind| switch (kind) {
                .open => try filterDrafts(e),
                .save_pdf, .save_json => {},
            };
            return;
        },
    }
    ctx.consumeAndRedraw();
}

pub fn pathPrompt(e: *const Editor) ?prompts.PathPrompt {
    return switch (e.prompt orelse return null) {
        .path => |kind| kind,
        .question => null,
    };
}

pub fn openPath(e: *Editor, ctx: *vxfw.EventContext, kind: prompts.PathPrompt) Allocator.Error!void {
    e.prompt = .{ .path = kind };
    e.prompt_field.clearRetainingCapacity();
    switch (kind) {
        .open => {
            try files.listDrafts(e, ctx.io);
            e.draft_filter.clearRetainingCapacity();
            e.draft_pick = null;
        },
        .save_pdf, .save_json => {
            var arena = std.heap.ArenaAllocator.init(e.gpa);
            defer arena.deinit();
            const a = arena.allocator();
            const stem = if (e.stem.items.len > 0)
                e.stem.items
            else
                try paths.fileName(a, try Editor.value(a, &e.header[@backingInt(Editor.H.number)]));
            try e.prompt_field.insertSliceAtCursor(stem);
            try e.prompt_field.insertSliceAtCursor(prompts.extension(kind));
        },
    }
    try ctx.requestFocus(e.prompt_field.widget());
}

pub fn onSubmit(ptr: ?*anyopaque, ctx: *vxfw.EventContext, typed: []const u8) anyerror!void {
    const e: *Editor = @ptrCast(@alignCast(ptr.?));
    const path = std.mem.trim(u8, typed, " \t");
    if (path.len == 0) return;
    const kind = pathPrompt(e) orelse return;
    try close(e, ctx);
    const save_kind = switch (prompts.onSubmit(kind)) {
        .open_draft => return files.open(e, ctx.io, path),
        .save => |k| k,
    };
    e.stem.clearRetainingCapacity();
    try e.stem.appendSlice(e.gpa, paths.stripExtension(path));
    var arena = std.heap.ArenaAllocator.init(e.gpa);
    defer arena.deinit();
    if (try files.targetExists(e, arena.allocator(), ctx.io, save_kind)) |existing| {
        e.prompt = .{ .question = .{ .overwrite = save_kind } };
        e.setNoticeText(.info, existing);
    } else files.save(e, ctx.io, save_kind);
}

pub fn draftMatches(e: *const Editor, a: Allocator) Allocator.Error![]const []const u8 {
    return paths.draftMatches(a, e.drafts.items, e.draft_filter.items);
}

fn pickDraft(e: *Editor, pick: prompts.Pick) Allocator.Error!void {
    var arena = std.heap.ArenaAllocator.init(e.gpa);
    defer arena.deinit();
    const matches = try draftMatches(e, arena.allocator());
    if (matches.len == 0) return;
    const index = prompts.pickIndex(e.draft_pick, matches.len, pick);
    e.draft_pick = index;
    try Editor.setText(&e.prompt_field, matches[index]);
}

fn filterDrafts(e: *Editor) Allocator.Error!void {
    const typed = try Editor.value(e.gpa, &e.prompt_field);
    defer e.gpa.free(typed);
    e.draft_filter.clearRetainingCapacity();
    try e.draft_filter.appendSlice(e.gpa, typed);
    e.draft_pick = null;
}

pub fn clickDraft(e: *Editor, ctx: *vxfw.EventContext, name: []const u8) anyerror!void {
    switch (pathPrompt(e) orelse return) {
        .open => {},
        .save_pdf, .save_json => return,
    }
    try Editor.setText(&e.prompt_field, name);
    try onSubmit(e, ctx, name);
    ctx.consumeAndRedraw();
}

fn close(e: *Editor, ctx: *vxfw.EventContext) Allocator.Error!void {
    e.prompt = null;
    try e.setFocus(ctx, e.focus);
}

pub fn confirmDiscard(e: *Editor, ctx: *vxfw.EventContext, then: prompts.AfterDiscard) Allocator.Error!void {
    switch (e.draft_state) {
        .unsaved_changes => e.prompt = .{ .question = .{ .discard = then } },
        .saved => try afterDiscard(e, ctx, then),
    }
}

fn afterDiscard(e: *Editor, ctx: *vxfw.EventContext, then: prompts.AfterDiscard) Allocator.Error!void {
    switch (then) {
        .open => try openPath(e, ctx, .open),
        .new => {
            try e.clear();
            try e.prefill();
            e.setNotice(.info, text.new_invoice, .{});
            try e.setFocus(ctx, .{ .row = 0 });
        },
    }
}
