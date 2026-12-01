const std = @import("std");
const builtin = @import("builtin");

pub const SizeError = error{ TerminalDisconnected, Unexpected };
pub const Size = struct { columns: u16, rows: u16 };
pub const Read = union(enum) { bytes: usize, timeout, eof, terminated };

pub const Terminal = switch (builtin.os.tag) {
    .linux, .macos => @import("posix.zig").Terminal,
    .windows => @import("windows.zig").Terminal,
    else => @compileError("native terminal support requires Linux, macOS, or Windows"),
};

pub const enter = "\x1b[?1049h\x1b[?2004h";
pub const leave = "\x1b[?2004l\x1b[?1049l";

/// The OSC 52 sequence that asks the terminal to put `text` on the system clipboard:
/// `ESC ] 52 ; c ; <base64> BEL`. Terminals never answer it, so a complete write is all a
/// caller can know, and some terminals ignore or truncate it.
pub fn clipboard(a: std.mem.Allocator, text: []const u8) error{OutOfMemory}![]u8 {
    const encoder = std.base64.standard.Encoder;
    const prefix = "\x1b]52;c;";
    const bytes = try a.alloc(u8, prefix.len + encoder.calcSize(text.len) + 1);
    @memcpy(bytes[0..prefix.len], prefix);
    _ = encoder.encode(bytes[prefix.len .. bytes.len - 1], text);
    bytes[bytes.len - 1] = 0x07;
    return bytes;
}

test "the clipboard sequence carries the text as standard base64" {
    const bytes = try clipboard(std.testing.allocator, "héllo\x1b[2J\n");
    defer std.testing.allocator.free(bytes);
    try std.testing.expectEqualStrings("\x1b]52;c;aMOpbGxvG1sySgo=\x07", bytes);
    const empty = try clipboard(std.testing.allocator, "");
    defer std.testing.allocator.free(empty);
    try std.testing.expectEqualStrings("\x1b]52;c;\x07", empty);
}

const Lifecycle = enum(u8) { idle, active, terminating };
var lifecycle: std.atomic.Value(Lifecycle) = .init(.idle);

pub fn claim() error{TerminalAlreadyOpen}!void {
    if (lifecycle.cmpxchgStrong(.idle, .active, .acquire, .monotonic) != null)
        return error.TerminalAlreadyOpen;
}

pub fn terminate() void {
    _ = lifecycle.cmpxchgStrong(.active, .terminating, .release, .monotonic);
}

pub fn terminated() bool {
    return lifecycle.load(.acquire) == .terminating;
}

pub fn release() void {
    lifecycle.store(.idle, .release);
}

pub fn nowMs(io: std.Io) i64 {
    return std.Io.Clock.awake.now(io).toMilliseconds();
}
