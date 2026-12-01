//! The user's favorite models, `<user config dir>/favorites.json`. Pure over a directory handle so
//! the TUI host and the tests share one code path.
const std = @import("std");
const builtin = @import("builtin");
const foo = @import("foo");

pub const file_name = "favorites.json";
/// Held for the read-modify-write of `update`, like `auth.lock` for auth.json.
pub const lock_name = "favorites.lock";
pub const version: u32 = 1;
const max_bytes = 256 * 1024;

pub const Error = error{ OutOfMemory, IoFailure, Malformed, Unreadable, LimitExceeded, Busy };

/// Why an existing file cannot be used. Such a file is never overwritten, so toggles fail.
pub const Fault = enum {
    /// Not this format, or over the size limit.
    malformed,
    /// Could not be opened or read: permissions, a directory of that name, an I/O error.
    unreadable,

    pub fn err(self: Fault) Error {
        return switch (self) {
            .malformed => error.Malformed,
            .unreadable => error.Unreadable,
        };
    }
};

pub const Favorites = struct {
    allocator: std.mem.Allocator,
    models: std.ArrayList([]const u8) = .empty,
    fault: ?Fault = null,

    pub fn deinit(self: *Favorites) void {
        for (self.models.items) |model| self.allocator.free(model);
        self.models.deinit(self.allocator);
    }

    pub fn contains(self: *const Favorites, provider: []const u8, id: []const u8) bool {
        return self.find(provider, id) != null;
    }

    fn find(self: *const Favorites, provider: []const u8, id: []const u8) ?usize {
        for (self.models.items, 0..) |model, index| {
            if (model.len == provider.len + 1 + id.len and std.mem.startsWith(u8, model, provider) and
                model[provider.len] == '/' and std.mem.endsWith(u8, model, id)) return index;
        }
        return null;
    }

    /// Adds or removes `provider/id` in memory and returns whether it is now a favorite.
    pub fn toggle(self: *Favorites, provider: []const u8, id: []const u8) Error!bool {
        if (self.fault) |fault| return fault.err();
        if (self.find(provider, id)) |index| {
            self.allocator.free(self.models.orderedRemove(index));
            return false;
        }
        const model = try std.mem.concat(self.allocator, u8, &.{ provider, "/", id });
        errdefer self.allocator.free(model);
        try self.models.append(self.allocator, model);
        return true;
    }

    /// Replaces the file atomically. The directory is created private like the auth store.
    pub fn save(self: *const Favorites, io: std.Io, directory: []const u8) Error!void {
        if (self.fault) |fault| return fault.err();
        const bytes = try std.json.Stringify.valueAlloc(self.allocator, .{ .version = version, .models = self.models.items }, .{});
        defer self.allocator.free(bytes);
        if (bytes.len > max_bytes) return error.LimitExceeded;
        const dir = try openPrivate(io, directory);
        defer dir.close(io);
        try write(io, dir, bytes);
    }
};

fn openPrivate(io: std.Io, directory: []const u8) Error!std.Io.Dir {
    const permissions: std.Io.Dir.Permissions = if (builtin.os.tag == .windows) .default_dir else .fromMode(0o700);
    _ = std.Io.Dir.cwd().createDirPathStatus(io, directory, permissions) catch return error.IoFailure;
    return std.Io.Dir.openDirAbsolute(io, directory, .{}) catch return error.IoFailure;
}

/// How long `update` waits for another writer before it reports `Busy`. Ctrl+F runs on the UI
/// thread, so a stuck holder must not freeze the TUI.
pub const lock_wait_ms = 1000;
const lock_retry_ms = 20;

/// The exclusive advisory lock every writer takes before it reads. Close it to release.
fn lock(io: std.Io, dir: std.Io.Dir) Error!std.Io.File {
    const permissions: std.Io.File.Permissions = if (builtin.os.tag == .windows) .default_file else .fromMode(0o600);
    var waited: u64 = 0;
    while (true) {
        return dir.createFile(io, lock_name, .{ .truncate = false, .lock = .exclusive, .lock_nonblocking = true, .permissions = permissions }) catch |err| switch (err) {
            error.WouldBlock => {
                if (waited >= lock_wait_ms) return error.Busy;
                std.Io.sleep(io, .fromMilliseconds(lock_retry_ms), .awake) catch return error.IoFailure;
                waited += lock_retry_ms;
                continue;
            },
            else => error.IoFailure,
        };
    }
}

const Wire = struct { version: u32, models: []const []const u8 };

/// A missing file is no favorites. A file that exists but cannot be used loads as no favorites
/// with `fault` set, so a bad file never keeps the picker from opening.
pub fn load(a: std.mem.Allocator, io: std.Io, directory: ?[]const u8) error{OutOfMemory}!Favorites {
    var favorites: Favorites = .{ .allocator = a };
    errdefer favorites.deinit();
    const path = directory orelse return favorites;
    const dir = std.Io.Dir.openDirAbsolute(io, path, .{}) catch |err| return switch (err) {
        error.FileNotFound, error.NotDir => favorites,
        else => faulted(&favorites, .unreadable),
    };
    defer dir.close(io);
    const bytes = dir.readFileAlloc(io, file_name, a, .limited(max_bytes)) catch |err| return switch (err) {
        error.FileNotFound => favorites,
        error.OutOfMemory => error.OutOfMemory,
        error.StreamTooLong => faulted(&favorites, .malformed),
        else => faulted(&favorites, .unreadable),
    };
    defer a.free(bytes);
    const parsed = std.json.parseFromSlice(Wire, a, bytes, .{}) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => faulted(&favorites, .malformed),
    };
    defer parsed.deinit();
    if (parsed.value.version != version) return faulted(&favorites, .malformed);
    for (parsed.value.models) |model| {
        const slash = std.mem.indexOfScalar(u8, model, '/') orelse return faulted(&favorites, .malformed);
        if (!foo.config.validId(model[0..slash], .provider) or !foo.config.validId(model[slash + 1 ..], .model)) return faulted(&favorites, .malformed);
        if (favorites.find(model[0..slash], model[slash + 1 ..]) != null) continue;
        try favorites.models.append(a, try a.dupe(u8, model));
    }
    return favorites;
}

/// Under the lock, reloads the file, toggles `provider/id`, and saves, so two instances never
/// overwrite each other's additions. Returns the saved list. On any error nothing is kept, so the
/// caller's list stays what the file held before.
pub fn update(a: std.mem.Allocator, io: std.Io, directory: []const u8, provider: []const u8, id: []const u8) Error!Favorites {
    const dir = try openPrivate(io, directory);
    defer dir.close(io);
    const held = try lock(io, dir);
    defer held.close(io);
    var favorites = try load(a, io, directory);
    errdefer favorites.deinit();
    _ = try favorites.toggle(provider, id);
    try favorites.save(io, directory);
    return favorites;
}

fn faulted(favorites: *Favorites, fault: Fault) Favorites {
    for (favorites.models.items) |model| favorites.allocator.free(model);
    favorites.models.clearRetainingCapacity();
    favorites.fault = fault;
    return favorites.*;
}

fn write(io: std.Io, dir: std.Io.Dir, bytes: []const u8) Error!void {
    var nonce: [8]u8 = undefined;
    io.randomSecure(&nonce) catch return error.IoFailure;
    var name: [40]u8 = undefined;
    const temp = std.fmt.bufPrint(&name, "favorites-{s}.tmp", .{std.fmt.bytesToHex(nonce, .lower)}) catch unreachable;
    const permissions: std.Io.File.Permissions = if (builtin.os.tag == .windows) .default_file else .fromMode(0o600);
    const file = dir.createFile(io, temp, .{ .exclusive = true, .permissions = permissions }) catch return error.IoFailure;
    errdefer dir.deleteFile(io, temp) catch {};
    {
        defer file.close(io);
        file.writePositionalAll(io, bytes, 0) catch return error.IoFailure;
        file.sync(io) catch return error.IoFailure;
    }
    dir.rename(temp, dir, file_name, io) catch return error.IoFailure;
}

const testing = std.testing;

fn tmpPath(tmp: *testing.TmpDir, a: std.mem.Allocator) ![]const u8 {
    const real = try tmp.dir.realPathFileAlloc(testing.io, ".", a);
    defer a.free(real);
    return a.dupe(u8, real);
}

test "a missing file or directory is no favorites and a toggle creates it" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const base = try tmpPath(&tmp, testing.allocator);
    defer testing.allocator.free(base);
    const directory = try std.fs.path.join(testing.allocator, &.{ base, "config", "foo" });
    defer testing.allocator.free(directory);

    var none = try load(testing.allocator, testing.io, null);
    defer none.deinit();
    try testing.expectEqual(@as(usize, 0), none.models.items.len);

    var favorites = try load(testing.allocator, testing.io, directory);
    defer favorites.deinit();
    try testing.expectEqual(null, favorites.fault);
    try testing.expect(!favorites.contains("zai", "glm-5.3"));
    try testing.expect(try favorites.toggle("zai", "glm-5.3"));
    try testing.expect(try favorites.toggle("openai", "gpt-6.2-sol"));
    try testing.expect(favorites.contains("zai", "glm-5.3"));
    try favorites.save(testing.io, directory);

    var reloaded = try load(testing.allocator, testing.io, directory);
    defer reloaded.deinit();
    try testing.expectEqual(@as(usize, 2), reloaded.models.items.len);
    try testing.expectEqualStrings("zai/glm-5.3", reloaded.models.items[0]);
    try testing.expectEqualStrings("openai/gpt-6.2-sol", reloaded.models.items[1]);
    try testing.expect(!try reloaded.toggle("zai", "glm-5.3"));
    try testing.expect(!reloaded.contains("zai", "glm-5.3"));
    try testing.expect(reloaded.contains("openai", "gpt-6.2-sol"));
    try reloaded.save(testing.io, directory);
    const bytes = try tmp.dir.readFileAlloc(testing.io, "config/foo/" ++ file_name, testing.allocator, .limited(4096));
    defer testing.allocator.free(bytes);
    try testing.expectEqualStrings("{\"version\":1,\"models\":[\"openai/gpt-6.2-sol\"]}", bytes);
    var it = tmp.dir.openDir(testing.io, "config/foo", .{ .iterate = true }) catch unreachable;
    defer it.close(testing.io);
    var entries = it.iterate();
    while (try entries.next(testing.io)) |entry| try testing.expectEqualStrings(file_name, entry.name);
}

test "a malformed file is never overwritten" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const directory = try tmpPath(&tmp, testing.allocator);
    defer testing.allocator.free(directory);
    for ([_][]const u8{ "{not json", "{\"version\":2,\"models\":[]}", "{\"version\":1,\"models\":[\"noslash\"]}", "[]" }) |content| {
        try tmp.dir.writeFile(testing.io, .{ .sub_path = file_name, .data = content });
        var favorites = try load(testing.allocator, testing.io, directory);
        defer favorites.deinit();
        try testing.expectEqual(Fault.malformed, favorites.fault);
        try testing.expectEqual(@as(usize, 0), favorites.models.items.len);
        try testing.expectError(error.Malformed, favorites.toggle("zai", "glm-5.3"));
        try testing.expectError(error.Malformed, favorites.save(testing.io, directory));
        try testing.expectError(error.Malformed, update(testing.allocator, testing.io, directory, "zai", "glm-5.3"));
        const bytes = try tmp.dir.readFileAlloc(testing.io, file_name, testing.allocator, .limited(4096));
        defer testing.allocator.free(bytes);
        try testing.expectEqualStrings(content, bytes);
    }
}

test "duplicates in the file collapse and order is kept" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const directory = try tmpPath(&tmp, testing.allocator);
    defer testing.allocator.free(directory);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = file_name, .data = "{\"version\":1,\"models\":[\"b/2\",\"a/1\",\"b/2\"]}" });
    var favorites = try load(testing.allocator, testing.io, directory);
    defer favorites.deinit();
    try testing.expectEqual(@as(usize, 2), favorites.models.items.len);
    try testing.expectEqualStrings("b/2", favorites.models.items[0]);
    try testing.expectEqualStrings("a/1", favorites.models.items[1]);
}

test "an unreadable file loads as no favorites with a fault and is never written" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const directory = try tmpPath(&tmp, testing.allocator);
    defer testing.allocator.free(directory);
    try tmp.dir.createDir(testing.io, file_name, .default_dir);
    var favorites = try load(testing.allocator, testing.io, directory);
    defer favorites.deinit();
    try testing.expectEqual(Fault.unreadable, favorites.fault);
    try testing.expectEqual(@as(usize, 0), favorites.models.items.len);
    try testing.expectError(error.Unreadable, favorites.toggle("zai", "glm-5.3"));
    try testing.expectError(error.Unreadable, update(testing.allocator, testing.io, directory, "zai", "glm-5.3"));
    try testing.expectEqual(std.Io.File.Kind.directory, (try tmp.dir.statFile(testing.io, file_name, .{})).kind);
}

test "an update reloads the file so two instances keep each other's favorites" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const directory = try tmpPath(&tmp, testing.allocator);
    defer testing.allocator.free(directory);
    var first = try load(testing.allocator, testing.io, directory);
    defer first.deinit();
    var second = try load(testing.allocator, testing.io, directory);
    defer second.deinit();

    var saved = try update(testing.allocator, testing.io, directory, "zai", "glm-5.3");
    first.deinit();
    first = saved;
    saved = try update(testing.allocator, testing.io, directory, "openai", "gpt-6.2-sol");
    second.deinit();
    second = saved;
    try testing.expect(second.contains("zai", "glm-5.3"));
    try testing.expect(second.contains("openai", "gpt-6.2-sol"));
    const bytes = try tmp.dir.readFileAlloc(testing.io, file_name, testing.allocator, .limited(4096));
    defer testing.allocator.free(bytes);
    try testing.expectEqualStrings("{\"version\":1,\"models\":[\"zai/glm-5.3\",\"openai/gpt-6.2-sol\"]}", bytes);

    var removed = try update(testing.allocator, testing.io, directory, "zai", "glm-5.3");
    defer removed.deinit();
    try testing.expect(!removed.contains("zai", "glm-5.3"));
    try testing.expect(removed.contains("openai", "gpt-6.2-sol"));
}

test "an update waits for the lock another writer holds" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const directory = try tmpPath(&tmp, testing.allocator);
    defer testing.allocator.free(directory);
    const dir = try openPrivate(testing.io, directory);
    defer dir.close(testing.io);
    const held = try lock(testing.io, dir);
    var released: std.Io.Event = .unset;
    var writer = try testing.io.concurrent(updateWhenUnlocked, .{ directory, &released });
    defer writer.cancel(testing.io);
    // The writer blocks on the lock, so the file is still missing after it has been scheduled.
    std.Io.sleep(testing.io, .fromMilliseconds(100), .awake) catch {};
    try testing.expectError(error.FileNotFound, tmp.dir.statFile(testing.io, file_name, .{}));
    held.close(testing.io);
    released.wait(testing.io) catch unreachable;
    const bytes = try tmp.dir.readFileAlloc(testing.io, file_name, testing.allocator, .limited(4096));
    defer testing.allocator.free(bytes);
    try testing.expectEqualStrings("{\"version\":1,\"models\":[\"zai/glm-5.3\"]}", bytes);
}

test "an update gives up with Busy when another writer keeps the lock" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const directory = try tmpPath(&tmp, testing.allocator);
    defer testing.allocator.free(directory);
    const dir = try openPrivate(testing.io, directory);
    defer dir.close(testing.io);
    const held = try lock(testing.io, dir);
    defer held.close(testing.io);
    try testing.expectError(error.Busy, update(testing.allocator, testing.io, directory, "zai", "glm-5.3"));
    try testing.expectError(error.FileNotFound, tmp.dir.statFile(testing.io, file_name, .{}));
}

fn updateWhenUnlocked(directory: []const u8, released: *std.Io.Event) void {
    defer released.set(testing.io);
    var saved = update(testing.allocator, testing.io, directory, "zai", "glm-5.3") catch unreachable;
    saved.deinit();
}
