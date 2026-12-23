const std = @import("std");
const vaxis = @import("vaxis");
const keymap = @import("keymap.zig");
const Key = vaxis.Key;

pub const Paste = enum { none, in_progress };

const marker_len = 5;

pub const Held = struct {
    len: u3 = 0,
    buf: [marker_len]u8 = undefined,

    fn bytes(h: *const Held) []const u8 {
        return h.buf[0..h.len];
    }
};

pub const State = struct {
    held: ?Held = null,
    paste: Paste = .none,
};

pub const Action = union(enum) {
    swallow,
    wait_for_rest,
    deliver: Delivery,
};

pub const Delivery = struct { replay: ?Held, key: Key };

pub const Received = struct { state: State, action: Action };

const Marker = enum {
    start,
    end,

    fn bytes(m: Marker) *const [marker_len]u8 {
        return switch (m) {
            .start => "[200~",
            .end => "[201~",
        };
    }

    fn paste(m: Marker) Paste {
        return switch (m) {
            .start => .in_progress,
            .end => .none,
        };
    }
};

fn continuedMarker(held: []const u8, c: u8) ?Marker {
    for ([_]Marker{ .start, .end }) |m| {
        const want = m.bytes();
        if (c == want[held.len] and std.mem.eql(u8, held, want[0..held.len])) return m;
    }
    return null;
}

pub fn receive(s: State, key: Key) Received {
    if (s.held) |h| {
        const c = keymap.typedChar(key) orelse return deliverAfter(s, h, key);
        const m = continuedMarker(h.bytes(), c) orelse return deliverAfter(s, h, key);
        var grown = h;
        grown.buf[grown.len] = c;
        grown.len += 1;
        if (grown.len < marker_len) return .{ .state = .{ .held = grown, .paste = s.paste }, .action = .swallow };
        return .{ .state = .{ .held = null, .paste = m.paste() }, .action = .swallow };
    }
    if (key.matches(Key.escape, .{})) return .{ .state = .{ .held = .{}, .paste = s.paste }, .action = .wait_for_rest };
    return .{ .state = s, .action = .{ .deliver = .{ .replay = null, .key = key } } };
}

fn deliverAfter(s: State, h: Held, key: Key) Received {
    return .{ .state = .{ .held = null, .paste = s.paste }, .action = .{ .deliver = .{ .replay = h, .key = key } } };
}

pub const Flushed = struct { state: State, replay: ?Held };

pub fn flush(s: State) Flushed {
    return .{ .state = .{ .held = null, .paste = s.paste }, .replay = s.held };
}

pub const Replay = struct {
    keys: [1 + marker_len]Key,
    len: usize,

    pub fn slice(r: *const Replay) []const Key {
        return r.keys[0..r.len];
    }
};

const byte_texts = blk: {
    var t: [256][1]u8 = undefined;
    for (&t, 0..) |*b, i| b.* = .{@intCast(i)};
    break :blk t;
};

pub fn replayKeys(h: Held) Replay {
    var r: Replay = .{ .keys = undefined, .len = 1 + @as(usize, h.len) };
    r.keys[0] = .{ .codepoint = Key.escape };
    for (h.buf[0..h.len], r.keys[1..r.len]) |c, *k| k.* = .{ .codepoint = c, .text = &byte_texts[c] };
    return r;
}

fn typed(comptime c: u8) Key {
    return .{ .codepoint = c, .text = &.{c} };
}

const escape: Key = .{ .codepoint = Key.escape };

fn feed(s: State, keys: []const Key) State {
    var state = s;
    for (keys) |k| state = receive(state, k).state;
    return state;
}

test "a paste marker split after Escape switches paste on and off without reaching the form" {
    var s: State = .{};
    for ([_]Key{ escape, typed('['), typed('2'), typed('0'), typed('0') }) |k| {
        const r = receive(s, k);
        try std.testing.expect(r.action != .deliver);
        s = r.state;
    }
    const last = receive(s, typed('~'));
    try std.testing.expectEqual(Action.swallow, last.action);
    try std.testing.expectEqual(State{ .held = null, .paste = .in_progress }, last.state);
    try std.testing.expectEqual(Paste.none, feed(last.state, &.{ escape, typed('['), typed('2'), typed('0'), typed('1'), typed('~') }).paste);
}

test "Escape first waits, then something else delivers Escape, the held bytes and the key" {
    var s = receive(.{}, escape);
    try std.testing.expectEqual(Action.wait_for_rest, s.action);
    s = receive(s.state, typed('['));
    const r = receive(s.state, typed('x'));
    const d = r.action.deliver;
    try std.testing.expectEqual(@as(u8, 'x'), @as(u8, @intCast(d.key.codepoint)));
    const keys = replayKeys(d.replay.?);
    try std.testing.expectEqual(@as(usize, 2), keys.len);
    try std.testing.expectEqual(@as(u21, Key.escape), keys.slice()[0].codepoint);
    try std.testing.expectEqualStrings("[", keys.slice()[1].text.?);
    try std.testing.expectEqual(@as(?Held, null), r.state.held);
}

test "the wait running out replays what was held, exactly as it came" {
    const s = feed(.{}, &.{ escape, typed('['), typed('2'), typed('0'), typed('1') });
    const f = flush(s);
    try std.testing.expectEqual(@as(?Held, null), f.state.held);
    const keys = replayKeys(f.replay.?);
    try std.testing.expectEqualStrings("1", keys.slice()[4].text.?);
    try std.testing.expectEqual(@as(?Held, null), flush(.{}).replay);
}

test "ordinary keys pass straight through" {
    const r = receive(.{}, typed('a'));
    try std.testing.expectEqual(@as(?Held, null), r.action.deliver.replay);
    try std.testing.expectEqual(@as(u21, 'a'), r.action.deliver.key.codepoint);
}
