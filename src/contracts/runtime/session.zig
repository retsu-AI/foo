const std = @import("std");
const builtin = @import("builtin");
const foo = @import("foo");
const cli = @import("cli");
const auth = @import("auth");
const configuration = @import("configuration");
const core = @import("core");
const providers = @import("providers");
const journal = @import("journal");
const tools = @import("tools");
const process = @import("process");
const mcp = @import("mcp");
const tui = @import("tui");
const alloc = std.mem.Allocator;
const io = foo.io;

pub const App = struct {
    allocator: alloc,
    environ: *const std.process.Environ.Map,
    authentication: auth.Resolver,
    native: process.Native,
    engine: core.Engine = .{},
    transport: ?foo.transport.Runtime = null,
    roots: ?[]const u8 = null,
    cli_session: ?*Session = null,

    pub fn deinit(self: *App) void {
        if (self.transport) |transport| transport.deinit();
        if (self.roots) |roots| self.allocator.free(roots);
        if (self.native.guardian_path) |path| self.allocator.free(path);
    }

    pub fn cliRuntime(self: *App) cli.Runtime {
        return .{
            .context = self,
            .runner = .{ .context = self, .run_fn = runCli },
            .bind_fn = bindCli,
        };
    }

    fn runCli(raw: *anyopaque, a: alloc, operation: io.Context, input: foo.host.RunInput, sink: foo.events.Sink) io.Error!foo.events.Outcome {
        const self: *App = @ptrCast(@alignCast(raw));
        const session = self.cli_session orelse return error.Unavailable;
        return session.run(a, operation, input, sink);
    }

    fn bindCli(raw: *anyopaque, _: alloc, operation: io.Context, settings: configuration.Effective, mode: cli.SessionMode) cli.BindError!cli.Binding {
        const self: *App = @ptrCast(@alignCast(raw));
        const session = try Session.open(self, operation, settings, @fromBackingInt(1), .{}, switch (mode) {
            .fresh => .fresh,
            .@"resume" => .@"resume",
        });
        self.cli_session = session;
        return .{
            .session = session.id,
            .tools = session.emptyRegistry(),
            .services = session.services(),
            .release = .{ .context = self, .close_fn = closeCli },
        };
    }

    fn closeCli(raw: *anyopaque, std_io: std.Io) void {
        const self: *App = @ptrCast(@alignCast(raw));
        const session = self.cli_session.?;
        self.cli_session = null;
        const cancel: io.Cancellation = .{};
        session.closeAfter(.{ .io = std_io, .clock = session.clock, .cancellation = &cancel });
    }

    pub fn mcpContext(self: *App, allocator: alloc, operation: io.Context, settings: configuration.Effective, command: cli.arguments.McpCommand) io.Error![]const u8 {
        const server = for (settings.runtime.mcp_servers) |candidate| {
            if (std.mem.eql(u8, candidate.id, command.server)) break candidate;
        } else return error.InvalidInput;
        const process_options = settings.launch.process;
        var bounded = operation;
        const deadline = operation.clock.now() +| process_options.timeout_ms;
        bounded.deadline_ms = @min(operation.deadline_ms orelse deadline, deadline);

        var peer: Peer = undefined;
        const profile = try peer.open(self, bounded, server, settings, settings.runtime.cwd);
        const result = result: {
            errdefer peer.closeAfter(operation, process_options.cleanup_ms) catch {};
            var context: mcp.context.Source = .{
                .client = &peer.client,
                .server_id = server.id,
                .limits = settings.runtime.limits,
                .capabilities = profile.capabilities,
            };
            const source = context.interface();
            break :result try switch (command.selection) {
                .list => std.json.Stringify.valueAlloc(allocator, try source.list_fn(source.context, allocator, bounded, command.kind, null), .{}),
                .get => |selection| content: {
                    const value = try source.get_fn(source.context, allocator, bounded, .{
                        .server = server.id,
                        .kind = command.kind,
                        .id = selection.id,
                    }, selection.arguments_json);
                    const utf8 = std.unicode.utf8ValidateSlice(value.bytes);
                    const bytes = if (utf8) value.bytes else blk: {
                        const encoder = std.base64.standard.Encoder;
                        break :blk encoder.encode(try allocator.alloc(u8, encoder.calcSize(value.bytes.len)), value.bytes);
                    };
                    break :content std.json.Stringify.valueAlloc(allocator, .{
                        .reference = value.reference,
                        .mime = value.mime,
                        .bytes = bytes,
                        .encoding = if (utf8) "utf8" else "base64",
                        .truncated = value.truncated,
                    }, .{});
                },
            };
        };
        try peer.closeAfter(operation, process_options.cleanup_ms);
        return result;
    }

    pub fn httpClient(self: *App, operation: io.Context) io.Error!foo.transport.Client {
        if (self.transport == null) {
            const roots = try self.trustedRoots(operation);
            errdefer self.allocator.free(roots);
            self.transport = try foo.transport.Runtime.init();
            self.roots = roots;
        }
        return self.transport.?.client(self.allocator, operation.io, .{ .trust = .{ .pem = self.roots.? } });
    }

    fn trustedRoots(self: *App, operation: io.Context) io.Error![]const u8 {
        if (foo.transport.trust.override(self.environ)) |source| {
            return loadRoots(self.allocator, operation, source.path) catch |err| switch (err) {
                error.Cancelled, error.OutOfMemory => |e| e,
                else => {
                    diagnose(operation.io, "cannot load {s} {s}: {s}", .{ source.variable, source.path, @errorName(err) });
                    return error.Unavailable;
                },
            };
        }
        return foo.transport.trust.platformPem(self.allocator, operation.io, .now(operation.io, .real)) catch |err| {
            if (err == error.Unavailable)
                diagnose(operation.io, "no trusted certificate roots found. Set FOO_CA_FILE or SSL_CERT_FILE to a PEM bundle", .{});
            return err;
        };
    }

    fn spawner(self: *App, operation: io.Context) io.Error!io.Spawner {
        if (builtin.os.tag != .windows and self.native.guardian_path == null) {
            const path = try executableGuardian(self.allocator, operation.io);
            self.native.guardian_path = path;
        }
        return self.native.interface();
    }
};

const Local = struct { dir: std.Io.Dir, store: journal.Store };
pub const OpenMode = union(enum) { fresh, @"resume", editor: []const u8 };
pub const Session = struct {
    app: *App,
    id: foo.events.SessionId,
    settings: configuration.Effective,
    host: foo.host.Host,
    launch_cwd: []const u8,
    clock: io.Clock,
    transport: foo.transport.Client,
    authentication: auth.Resolver,
    provider: providers.Adapter,
    local: ?Local = null,
    /// One per `settings.runtime.mcp_servers` entry, in order.
    slots: []Slot,
    operation_ids: std.atomic.Value(u64) = .init(1),

    pub fn open(app: *App, operation: io.Context, effective: configuration.Effective, id: foo.events.SessionId, host: foo.host.Host, mode: OpenMode) (io.Error || error{SessionUnavailable})!*Session {
        try operation.check();
        const cwd = std.Io.Dir.openDirAbsolute(operation.io, effective.runtime.cwd, .{}) catch |err| return fileError(err);
        cwd.close(operation.io);
        const self = try app.allocator.create(Session);
        errdefer app.allocator.destroy(self);
        const slots = try app.allocator.alloc(Slot, effective.runtime.mcp_servers.len);
        errdefer app.allocator.free(slots);
        for (slots, effective.runtime.mcp_servers) |*slot, server| slot.* = .{ .server = server };
        self.* = .{
            .app = app,
            .id = id,
            .settings = effective,
            .host = host,
            .launch_cwd = if (mode == .editor) mode.editor else effective.runtime.cwd,
            .clock = operation.clock,
            .transport = try app.httpClient(operation),
            .authentication = app.authentication,
            .provider = undefined,
            .slots = slots,
        };
        errdefer self.transport.deinit();
        self.authentication.http = self.transport.interface();
        self.provider = .{
            .transport = self.transport.interface(),
            .environment = app.environ,
            .credentials = self.authentication.interface(),
            .retry_attempts = effective.runtime.retry_attempts,
            .scratch_allocator = app.allocator,
        };
        if (effective.launch.session.directory) |path| {
            self.local = self.openJournal(operation, path, mode) catch |err| return switch (err) {
                error.Canceled, error.Cancelled => error.Cancelled,
                error.OutOfMemory => error.OutOfMemory,
                else => error.SessionUnavailable,
            };
        }
        return self;
    }

    fn openJournal(self: *Session, operation: io.Context, path: []const u8, mode: OpenMode) !Local {
        const std_io = operation.io;
        var dir = try std.Io.Dir.openDirAbsolute(std_io, path, .{ .iterate = true });
        if (mode == .editor) {
            const parent = dir;
            defer parent.close(std_io);
            var nonce: [16]u8 = undefined;
            try std_io.randomSecure(&nonce);
            const hex = std.fmt.bytesToHex(nonce, .lower);
            var name: [36]u8 = undefined;
            @memcpy(name[0..4], "acp-");
            @memcpy(name[4..], &hex);
            const permissions: std.Io.Dir.Permissions = if (builtin.os.tag == .windows) .default_dir else .fromMode(0o700);
            try parent.createDir(std_io, &name, permissions);
            dir = try parent.openDir(std_io, &name, .{ .iterate = true });
        }
        errdefer dir.close(std_io);
        const limit = self.settings.launch.session.limits;
        const limits: journal.Limits = .{
            .max_record_bytes = limit.max_record_bytes,
            .max_journal_bytes = limit.max_journal_bytes,
            .max_context_bytes = limit.max_context_bytes,
            .max_artifact_bytes = limit.max_artifact_bytes,
            .max_artifacts = limit.max_artifacts,
        };
        const settings = self.settings.runtime;
        // The model is a journal record since format 2, so the identity covers only what must
        // still match on resume: the working directory.
        var hash: std.crypto.hash.sha2.Sha256 = .init(.{});
        for ([_][]const u8{settings.cwd}) |part| {
            var size: [8]u8 = undefined;
            std.mem.writeInt(u64, &size, part.len, .little);
            hash.update(&size);
            hash.update(part);
        }
        const identity = std.fmt.bytesToHex(hash.finalResult(), .lower);
        const store = try switch (mode) {
            .fresh, .editor => journal.Store.create(self.app.allocator, std_io, dir, &identity, limits),
            .@"resume" => journal.Store.open(self.app.allocator, std_io, dir, &identity, limits),
        };
        return .{ .dir = dir, .store = store };
    }

    pub fn deinit(self: *Session, operation: io.Context) io.Error!void {
        defer self.app.allocator.destroy(self);
        defer self.transport.deinit();
        const shield = operation.io.swapCancelProtection(.blocked);
        defer _ = operation.io.swapCancelProtection(shield);
        if (self.local) |*local| {
            local.store.deinit();
            local.dir.close(operation.io);
        }
        defer self.app.allocator.free(self.slots);
        var failure: ?io.Error = null;
        for (self.slots) |*slot| slot.close(self.app.allocator, operation) catch |err| {
            failure = err;
        };
        if (failure) |err| return err;
    }

    /// Closes every peer under the cleanup deadline. A host that frees reloaded settings, which
    /// open peers borrow, calls this first.
    pub fn closePeersAfter(self: *Session, operation: io.Context) void {
        self.closePeers(operation) catch {
            std.Io.File.stderr().writeStreamingAll(operation.io, "foo: MCP cleanup could not be confirmed\n") catch {};
        };
    }

    pub fn closeAfter(self: *Session, operation: io.Context) void {
        const cancel: io.Cancellation = .{};
        self.deinit(cleanupContext(operation, &cancel, self.settings.launch.process.cleanup_ms)) catch {
            std.Io.File.stderr().writeStreamingAll(operation.io, "foo: MCP cleanup could not be confirmed\n") catch {};
        };
    }

    pub fn runner(self: *Session) foo.host.Runner {
        return .{ .context = self, .run_fn = runSession };
    }

    pub fn emptyRegistry(self: *Session) foo.tool.Registry {
        return .{ .context = self, .declarations = &.{}, .invoke_fn = noTool };
    }

    pub fn services(self: *Session) foo.host.Services {
        return .{
            .provider = self.provider.interface(),
            .store = if (self.local) |*local| local.store.interface() else null,
            .host = self.host,
        };
    }

    /// Takes the model of a switch or a restored selection. Everything else stays the launch
    /// configuration: cached MCP peers borrow `mcp_servers` and `launch` from it for the life of
    /// the session, and a switch resolves the same layers with another model anyway.
    /// The provenance comes along because `switched` resolved the new model's entries, such as
    /// `model.reasoning`, and the old list may live in an arena the caller is about to free.
    pub fn switchModel(self: *Session, switched: configuration.Effective) void {
        self.settings.runtime.model = switched.runtime.model;
        self.settings.runtime.provenance = switched.runtime.provenance;
        self.settings.selected = switched.selected;
    }

    /// Rebinds the session to a reloaded configuration, or returns the sentence that says why it
    /// needs a restart. Open peers close because they borrow the old servers; the next run or
    /// `/mcp reconnect` opens them again. A disabled server id stays disabled.
    pub fn rebind(self: *Session, operation: io.Context, next: configuration.Effective) io.Error!?[]const u8 {
        // The journal's identity is the working directory, and its store stays open.
        if (!std.mem.eql(u8, next.runtime.cwd, self.settings.runtime.cwd))
            return "the working directory changed. Restart foo to use it";
        const before = self.settings.launch.session.directory;
        const after = next.launch.session.directory;
        if ((before == null) != (after == null) or (before != null and !std.mem.eql(u8, before.?, after.?)))
            return "the session directory changed. Restart foo to use it";
        // The open store enforces the limits it was built with. Without one nothing reads them.
        if (self.local != null and !std.meta.eql(next.launch.session.limits, self.settings.launch.session.limits))
            return "the session limits changed. Restart foo to use them";
        const slots = try self.app.allocator.alloc(Slot, next.runtime.mcp_servers.len);
        for (slots, next.runtime.mcp_servers) |*slot, server| slot.* = .{
            .server = server,
            .link = if (self.isDisabled(server.id)) .disabled else .closed,
        };
        // A peer that does not confirm its shutdown is still gone from this session.
        self.closePeers(operation) catch {};
        self.app.allocator.free(self.slots);
        self.slots = slots;
        self.settings = next;
        self.launch_cwd = next.runtime.cwd;
        self.provider.retry_attempts = next.runtime.retry_attempts;
        return null;
    }

    fn isDisabled(self: *const Session, id: []const u8) bool {
        for (self.slots) |slot| {
            if (std.mem.eql(u8, slot.server.id, id)) return slot.link == .disabled;
        }
        return false;
    }

    fn noTool(_: *anyopaque, _: alloc, _: io.Context, _: foo.tool.Invocation) io.Error!foo.tool.Result {
        return error.Unavailable;
    }

    fn runSession(raw: *anyopaque, a: alloc, operation: io.Context, input: foo.host.RunInput, sink: foo.events.Sink) io.Error!foo.events.Outcome {
        const self: *Session = @ptrCast(@alignCast(raw));
        return self.run(a, operation, input, sink);
    }

    fn run(self: *Session, a: alloc, operation: io.Context, input: foo.host.RunInput, sink: foo.events.Sink) io.Error!foo.events.Outcome {
        var turn = input;
        const selected = turn.settings.enabled_tools;
        if (selected.len == 0) return (try self.app.engine.run(a, operation, turn, sink)).outcome;

        var arena = std.heap.ArenaAllocator.init(a);
        defer arena.deinit();
        const scratch = arena.allocator();
        const launch = self.settings.launch;
        const settings = turn.settings;
        var locals: std.ArrayList([]const u8) = .empty;
        var reserved: std.ArrayList([]const u8) = .empty;
        var descriptors: std.ArrayList(tools.Descriptor) = .empty;
        var use_builtin_exec = false;
        var remote_aliases: std.ArrayList([]const u8) = .empty;
        for (selected) |name| {
            if (std.meta.stringToEnum(tools.builtin_tools.Kind, name)) |kind| {
                try reserved.append(scratch, name);
                if (!permittedBackend(turn, kind)) continue;
                try locals.append(scratch, name);
                use_builtin_exec = use_builtin_exec or kind == .exec;
                continue;
            }
            for (launch.custom_tools) |custom| {
                if (!std.mem.eql(u8, name, custom.name)) continue;
                try reserved.append(scratch, name);
                if (settings.process_backend == .client) break;
                try locals.append(scratch, name);
                try descriptors.append(scratch, .{
                    .name = custom.name,
                    .description = custom.description,
                    .schema_json = custom.schema_json,
                    .argv = custom.argv,
                    .environment = try environment(scratch, self.app.environ, custom.environment),
                    .inherit_environment = custom.inherit_environment,
                    .timeout_ms = custom.timeout_ms,
                });
                break;
            } else if (!self.onlyDisabled(name)) try remote_aliases.append(scratch, name);
        }
        var local: ?tools.Registry = null;
        defer if (local) |*registry| registry.deinit();
        var registries: std.ArrayList(foo.tool.Registry) = .empty;
        if (locals.items.len != 0) {
            var local_settings = settings;
            local_settings.enabled_tools = locals.items;
            const launch_process = launch.process;
            const local_exec = use_builtin_exec and settings.process_backend == .local;
            const spawner = if (local_exec or descriptors.items.len != 0)
                try self.app.spawner(operation)
            else
                self.app.native.interface();
            local = try tools.Registry.init(a, local_settings, descriptors.items, .{
                .spawner = spawner,
                .session = self.id,
                .run = input.run,
                .generation = @backingInt(input.run),
                .permissions = self.host.permissions,
                .host = self.host,
                .cleanup_ms = launch_process.cleanup_ms,
                .builtins = .{
                    .file_bytes = launch_process.file_bytes,
                    .environment = if (use_builtin_exec) try environment(scratch, self.app.environ, launch_process.environment) else &.{},
                    .inherit_environment = launch_process.inherit_environment,
                    .timeout_ms = launch_process.timeout_ms,
                },
            });
            try registries.append(scratch, local.?.interface());
        }
        const peers: []const *Peer = if (remote_aliases.items.len == 0) &.{} else try self.openPeers(scratch, operation, remote_aliases.items);
        const remote = try scratch.alloc(mcp.Registry, peers.len);
        var opened: usize = 0;
        defer for (remote[0..opened]) |*registry| registry.deinit();
        for (peers, remote) |peer, *registry| {
            registry.* = mcp.Registry.init(a, operation, &peer.client, .{
                .enabled_aliases = selected,
                .reserved_aliases = reserved.items,
                .generation = @backingInt(input.run),
                .session = self.id,
                .run = input.run,
                .limits = settings.limits,
                .permission_mode = settings.permissions,
                .permissions = self.host.permissions,
                .operation_ids = &self.operation_ids,
            }) catch |err| return mcpError(err);
            opened += 1;
            try registries.append(scratch, registry.interface());
        }
        var set = mcp.RegistrySet.init(a, registries.items, settings.limits.catalog_bytes) catch |err| return mcpError(err);
        defer set.deinit();
        if (set.declarations.len < locals.items.len + remote_aliases.items.len - self.excused(set.declarations, remote_aliases.items))
            return error.Unavailable;
        turn.tools = set.interface();
        return (try self.app.engine.run(a, operation, turn, sink)).outcome;
    }

    /// The open peer of every server that may supply one of `aliases`, opening those not open yet.
    fn openPeers(self: *Session, scratch: alloc, operation: io.Context, aliases: []const []const u8) io.Error![]const *Peer {
        var peers: std.ArrayList(*Peer) = .empty;
        for (self.slots) |*slot| {
            if (slot.link == .disabled or !suppliesTool(slot.server, aliases)) continue;
            try peers.append(scratch, try self.connect(operation, slot));
        }
        if (peers.items.len == 0) return error.InvalidInput;
        return peers.items;
    }

    /// Whether every server that may supply `alias` is disabled, so the run goes without it.
    fn onlyDisabled(self: *const Session, alias: []const u8) bool {
        var disabled = false;
        for (self.slots) |slot| {
            if (!mcp.catalog.maySupplyAlias(slot.server.id, alias)) continue;
            if (slot.link != .disabled) return false;
            disabled = true;
        }
        return disabled;
    }

    /// How many of `aliases` the open peers did not declare but a disabled server may supply.
    /// Prefixes overlap: with `work` enabled, `onlyDisabled` keeps `mcp_work_docs_lookup` even
    /// though only the disabled `work_docs` declares it.
    fn excused(self: *const Session, declarations: []const foo.tool.Declaration, aliases: []const []const u8) usize {
        var count: usize = 0;
        for (aliases) |alias| {
            for (declarations) |declaration| {
                if (std.mem.eql(u8, declaration.spec.name, alias)) break;
            } else for (self.slots) |slot| {
                if (slot.link == .disabled and mcp.catalog.maySupplyAlias(slot.server.id, alias)) {
                    count += 1;
                    break;
                }
            }
        }
        return count;
    }

    /// Applies `action` to the server `id` and returns its new state, or null for an unknown id.
    /// `reconnect` closes the peer and opens it now; a disabled server stays disabled. `disable`
    /// closes the peer and keeps its tools out of later runs; `enable` lets the next run open it.
    /// A peer whose shutdown fails is gone all the same, so the action still completes.
    pub fn controlPeer(self: *Session, operation: io.Context, id: []const u8, action: PeerAction) io.Error!?PeerState {
        const slot = for (self.slots) |*slot| {
            if (std.mem.eql(u8, slot.server.id, id)) break slot;
        } else return null;
        switch (action) {
            .enable => if (slot.link == .disabled) {
                slot.link = .closed;
            },
            .disable => {
                try self.closeQuietly(operation, slot);
                slot.link = .disabled;
            },
            .reconnect => if (slot.link != .disabled) {
                try self.closeQuietly(operation, slot);
                _ = self.connect(operation, slot) catch |err| switch (err) {
                    error.Cancelled, error.OutOfMemory => |e| return e,
                    else => {},
                };
            },
        }
        return slot.state();
    }

    /// Closes every open peer, so the next run or reconnect opens it again. Disabled stays.
    pub fn closePeers(self: *Session, operation: io.Context) io.Error!void {
        var failure: ?io.Error = null;
        for (self.slots) |*slot| self.closeSlot(operation, slot) catch |err| {
            failure = err;
        };
        if (failure) |err| return err;
    }

    fn closeQuietly(self: *Session, operation: io.Context, slot: *Slot) error{ Cancelled, OutOfMemory }!void {
        self.closeSlot(operation, slot) catch |err| switch (err) {
            error.Cancelled, error.OutOfMemory => |e| return e,
            else => {},
        };
    }

    fn closeSlot(self: *Session, operation: io.Context, slot: *Slot) io.Error!void {
        if (slot.link == .failed) slot.link = .closed;
        const shield = operation.io.swapCancelProtection(.blocked);
        defer _ = operation.io.swapCancelProtection(shield);
        const token: io.Cancellation = .{};
        try slot.close(self.app.allocator, cleanupContext(operation, &token, self.settings.launch.process.cleanup_ms));
    }

    fn connect(self: *Session, operation: io.Context, slot: *Slot) io.Error!*Peer {
        if (slot.link == .open) return slot.link.open;
        const a = self.app.allocator;
        const peer = try a.create(Peer);
        errdefer a.destroy(peer);
        self.start(operation, slot.server, peer) catch |err| {
            slot.link = if (err == error.Cancelled) .closed else .failed;
            return err;
        };
        slot.link = .{ .open = peer };
        return peer;
    }

    fn start(self: *Session, operation: io.Context, server: foo.config.McpServer, peer: *Peer) io.Error!void {
        const profile = try peer.open(self.app, operation, server, self.settings, self.launch_cwd);
        if (profile.capabilities.tools_changed) peer.watchTools(operation) catch |err| {
            peer.closeAfter(operation, self.settings.launch.process.cleanup_ms) catch {};
            return err;
        };
    }
};

pub const PeerState = enum { not_connected, connected, failed, disabled };
pub const PeerAction = enum { reconnect, enable, disable };

/// A configured MCP server and its peer. The server borrows from the session's settings.
pub const Slot = struct {
    server: foo.config.McpServer,
    link: union(enum) { closed, open: *Peer, failed, disabled } = .closed,

    pub fn state(self: Slot) PeerState {
        return switch (self.link) {
            .closed => .not_connected,
            .failed => .failed,
            .disabled => .disabled,
            .open => |peer| if (peer.client.profile != null and !peer.client.expired.load(.acquire)) .connected else .failed,
        };
    }

    fn close(self: *Slot, a: alloc, operation: io.Context) io.Error!void {
        const peer = switch (self.link) {
            .open => |peer| peer,
            else => return,
        };
        self.link = .closed;
        defer a.destroy(peer);
        try peer.deinit(operation);
    }
};

fn suppliesTool(server: foo.config.McpServer, aliases: []const []const u8) bool {
    for (aliases) |alias| {
        if (mcp.catalog.maySupplyAlias(server.id, alias)) return true;
    }
    return false;
}

fn permittedBackend(input: foo.host.RunInput, kind: tools.builtin_tools.Kind) bool {
    const caps = input.services.host.capabilities;
    if (kind == .exec) return input.settings.process_backend == .local or caps.terminal;
    if (input.settings.files_backend == .local) return true;
    return switch (kind) {
        .read => caps.read_file,
        .write => caps.write_file,
        .edit => false,
        .exec => unreachable,
    };
}

const Peer = struct {
    app: *App,
    client: mcp.Client,
    link: union(enum) { stdio: *mcp.Stdio, http: HttpPeer },
    listener: ?std.Io.Future(void) = null,
    listening: io.Cancellation = .{},

    fn open(self: *Peer, app: *App, operation: io.Context, server: foo.config.McpServer, settings: configuration.Effective, cwd: []const u8) io.Error!mcp.client.Profile {
        const limits = settings.runtime.limits;
        self.* = .{ .app = app, .client = undefined, .link = undefined };
        const resolved = try mcp.connection_config.resolve(app.allocator, server, cwd, app.environ);
        switch (resolved) {
            .stdio => |spec| {
                defer app.allocator.free(spec.environment);
                const spawner = try app.spawner(operation);
                self.link = .{ .stdio = mcp.Stdio.init(app.allocator, operation, spawner, spec, .{ .limits = limits }) catch |err| return mcpError(err) };
            },
            .http => |spec| {
                errdefer app.allocator.free(spec.headers);
                self.link = .{ .http = undefined };
                try self.link.http.open(app, operation, spec.url, spec.headers, limits);
            },
        }
        errdefer {
            const shield = operation.io.swapCancelProtection(.blocked);
            defer _ = operation.io.swapCancelProtection(shield);
            const token: io.Cancellation = .{};
            self.closeLink(cleanupContext(operation, &token, settings.launch.process.cleanup_ms)) catch {};
        }
        const link = switch (self.link) {
            .stdio => |stdio| stdio.interface(),
            .http => |*http| http.adapter.interface(),
        };
        self.client = mcp.Client.init(link, .{ .server_id = server.id, .revision = server.revision, .limits = limits }) catch |err| return mcpError(err);
        return self.client.connect(app.allocator, operation) catch |err| mcpError(err);
    }

    fn watchTools(self: *Peer, operation: io.Context) io.Error!void {
        const background: io.Context = .{ .io = operation.io, .clock = operation.clock, .cancellation = &self.listening };
        self.listener = operation.io.concurrent(listen, .{ self, background }) catch return error.Unavailable;
    }

    fn closeAfter(self: *Peer, operation: io.Context, cleanup_ms: u64) io.Error!void {
        const shield = operation.io.swapCancelProtection(.blocked);
        defer _ = operation.io.swapCancelProtection(shield);
        const token: io.Cancellation = .{};
        try self.deinit(cleanupContext(operation, &token, cleanup_ms));
    }

    fn listen(self: *Peer, operation: io.Context) void {
        self.client.listen(self.app.allocator, operation) catch {};
    }

    fn deinit(self: *Peer, operation: io.Context) io.Error!void {
        if (self.listener) |*listener| {
            self.listening.request();
            listener.cancel(operation.io);
        }
        const outcome: io.Error!void = self.client.shutdown(operation) catch |err| mcpError(err);
        try self.closeLink(operation);
        try outcome;
    }

    fn closeLink(self: *Peer, operation: io.Context) io.Error!void {
        switch (self.link) {
            .stdio => |stdio| stdio.deinit(operation) catch |err| return mcpError(err),
            .http => |*http| http.deinit(self.app.allocator),
        }
    }
};

const HttpPeer = struct {
    clients: [3]foo.transport.Client,
    adapter: mcp.Http,
    headers: []const io.Header,

    fn open(self: *HttpPeer, app: *App, operation: io.Context, url: []const u8, headers: []const io.Header, limits: foo.config.Limits) io.Error!void {
        self.headers = headers;
        var count: usize = 0;
        errdefer for (self.clients[0..count]) |*client| client.deinit();
        for (&self.clients) |*client| {
            client.* = try app.httpClient(operation);
            count += 1;
        }
        self.adapter = mcp.Http.init(.{
            .url = url,
            .headers = headers,
            .transport = self.clients[0].interface(),
            .listener = self.clients[1].interface(),
            .housekeeping = self.clients[2].interface(),
            .max_message_bytes = limits.wire_message_bytes,
            .max_stream_bytes = @max(limits.wire_message_bytes, limits.transcript_bytes),
            .scratch_allocator = app.allocator,
        }) catch |err| return mcpError(err);
    }

    fn deinit(self: *HttpPeer, allocator: alloc) void {
        self.adapter.deinit();
        for (&self.clients) |*client| client.deinit();
        allocator.free(self.headers);
    }
};

fn loadRoots(allocator: alloc, operation: io.Context, path: []const u8) (io.Error || error{FileNotFound})![]const u8 {
    const max_bytes = 2 * 1024 * 1024;
    const dir: std.Io.Dir = .cwd();
    const stat = dir.statFile(operation.io, path, .{}) catch |err| return switch (err) {
        error.FileNotFound => error.FileNotFound,
        else => fileError(err),
    };
    if (stat.kind != .file or stat.size == 0) return error.InvalidInput;
    if (stat.size > max_bytes) return error.LimitExceeded;
    return dir.readFileAlloc(operation.io, path, allocator, .limited(max_bytes + 1)) catch |err| return switch (err) {
        error.StreamTooLong => error.LimitExceeded,
        else => fileError(err),
    };
}

fn diagnose(std_io: std.Io, comptime format: []const u8, args: anytype) void {
    var buffer: [256]u8 = undefined;
    var stderr = std.Io.File.stderr().writer(std_io, &buffer);
    stderr.interface.print("foo: " ++ format ++ "\n", args) catch {};
    stderr.interface.flush() catch {};
}

fn executableGuardian(a: alloc, std_io: std.Io) io.Error![]u8 {
    const dir = std.process.executableDirPathAlloc(std_io, a) catch |err| return fileError(err);
    defer a.free(dir);
    return std.fs.path.join(a, &.{ dir, "foo-process-guardian" });
}

fn environment(a: alloc, environ: *const std.process.Environ.Map, values: []const foo.config.Environment) io.Error![]const io.Environment {
    const result = try a.alloc(io.Environment, values.len);
    for (values, result) |entry, *resolved| resolved.* = .{
        .name = entry.name,
        .value = try auth.resolveValue(environ, entry.value),
    };
    return result;
}

fn cleanupContext(operation: io.Context, cancellation: *const io.Cancellation, max_ms: u64) io.Context {
    return .{
        .io = operation.io,
        .clock = operation.clock,
        .cancellation = cancellation,
        .deadline_ms = operation.clock.now() +| max_ms,
    };
}

fn fileError(err: anyerror) io.Error {
    return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.Canceled, error.Cancelled => error.Cancelled,
        else => error.IoFailure,
    };
}

fn mcpError(err: anyerror) io.Error {
    return switch (err) {
        error.InvalidInput, error.AliasCollision => error.InvalidInput,
        error.Cancelled => error.Cancelled,
        error.DeadlineExceeded => error.DeadlineExceeded,
        error.LimitExceeded => error.LimitExceeded,
        error.OutOfMemory => error.OutOfMemory,
        error.Disconnected => error.Disconnected,
        error.IoFailure, error.Untrusted => error.IoFailure,
        else => error.Unavailable,
    };
}

/// The host side of the TUI `/model` command: picker rows from `cli.models.list`, switches through
/// `cli.models.select`, favorites in the user config directory, and a `model` journal record.
pub const ModelSwitcher = struct {
    app: *App,
    session: *Session,
    launch: configuration.Input,
    config_directory: ?[]const u8,
    arena: std.heap.ArenaAllocator,
    favorites: cli.favorites.Favorites,
    /// The provider of the current model, for a `/model id` without a slash.
    provider: []const u8,
    /// Lives until `deinit`; the TUI borrows the resolved model from it after a switch.
    retained: std.heap.ArenaAllocator,
    /// The rule behind the current model, so `/reload` resolves the same one.
    rule: cli.models.Rule = .restored,

    /// `thinking` is the level the user chose, which every switch carries.
    pub fn init(app: *App, session: *Session, launch: configuration.Input, thinking: ?configuration.Thinking, config_directory: ?[]const u8, std_io: std.Io) io.Error!ModelSwitcher {
        // A bad favorites file never blocks the picker: it loads empty with a fault Ctrl+F reports.
        var favorites = try cli.favorites.load(app.allocator, std_io, config_directory);
        errdefer favorites.deinit();
        return .{
            .app = app,
            .session = session,
            .launch = with: {
                var carried = launch;
                carried.model_patch.thinking = thinking;
                break :with carried;
            },
            .config_directory = config_directory,
            .arena = .init(app.allocator),
            .retained = .init(app.allocator),
            .favorites = favorites,
            .provider = try app.allocator.dupe(u8, session.settings.selected.provider),
        };
    }

    pub fn deinit(self: *ModelSwitcher) void {
        self.app.allocator.free(self.provider);
        self.favorites.deinit();
        self.arena.deinit();
        self.retained.deinit();
    }

    pub fn interface(self: *ModelSwitcher) tui.Models {
        return .{ .context = self, .list_fn = list, .select_fn = select, .favorite_fn = favorite };
    }

    /// The host side of `/thinking`. It lives here because every later switch carries the level.
    pub fn thinkingInterface(self: *ModelSwitcher) tui.Thinking {
        return .{ .context = self, .set_fn = setThinking };
    }

    fn setThinking(raw: *anyopaque, operation: io.Context, level: foo.config.Reasoning) io.Error!tui.Thought {
        const self: *ModelSwitcher = @ptrCast(@alignCast(raw));
        try operation.check();
        if (self.session.local) |*local| {
            cli.models.recordReasoning(local.store.interface(), operation, level) catch |err| return switch (err) {
                error.OutOfMemory, error.Cancelled, error.DeadlineExceeded => |shared| shared,
                else => .{ .failed = "the journal rejected the reasoning record" },
            };
        }
        self.launch.model_patch.thinking = .{ .level = level, .location = "/thinking" };
        self.session.settings.runtime.model.reasoning = level;
        const provenance = try self.retained.allocator().dupe(foo.config.Provenance, self.session.settings.runtime.provenance);
        for (provenance) |*entry| if (std.mem.eql(u8, entry.key, "model.reasoning")) {
            entry.* = .{ .key = entry.key, .source = .command_line, .location = "/thinking", .input_key = "thinking" };
        };
        self.session.settings.runtime.provenance = provenance;
        return .{ .model = self.session.settings.runtime.model };
    }

    fn list(raw: *anyopaque, operation: io.Context) io.Error![]const tui.Choice {
        const self: *ModelSwitcher = @ptrCast(@alignCast(raw));
        _ = self.arena.reset(.retain_capacity);
        const a = self.arena.allocator();
        const listing = cli.models.list(a, operation, self.session.settings, &self.app.authentication, .{}) catch |err| return switch (err) {
            error.OutOfMemory, error.Cancelled, error.DeadlineExceeded => |shared| shared,
            else => error.Unavailable,
        };
        var pinned: std.ArrayList(tui.Choice) = .empty;
        var rest: std.ArrayList(tui.Choice) = .empty;
        for (listing.rows) |row| {
            if (row.status != .ready) continue;
            var window: [16]u8 = undefined;
            const context = if (row.context) |tokens| try a.dupe(u8, cli.models.humanize(&window, tokens)) else "";
            const liked = self.favorites.contains(row.provider, row.id);
            try (if (liked) &pinned else &rest).append(a, .{
                .provider = row.provider,
                .id = row.id,
                .name = row.name,
                .context = context,
                .favorite = liked,
            });
        }
        try pinned.appendSlice(a, rest.items);
        return pinned.items;
    }

    fn select(raw: *anyopaque, operation: io.Context, text: []const u8) io.Error!tui.Switch {
        const self: *ModelSwitcher = @ptrCast(@alignCast(raw));
        var scratch = std.heap.ArenaAllocator.init(self.app.allocator);
        errdefer scratch.deinit();
        const a = scratch.allocator();
        switch (try cli.models.select(a, operation, self.launch, &self.app.authentication, text, self.provider, .switched)) {
            .failed => |failure| {
                const copy = try self.retained.allocator().dupe(u8, failure.message);
                scratch.deinit();
                return .{ .failed = copy };
            },
            .model => |resolved| {
                var effective = resolved;
                // A bare id resolves against `self.provider`, which the switch replaces below.
                effective.selected.provider = try a.dupe(u8, effective.selected.provider);
                if (self.session.local) |*local| {
                    cli.models.record(local.store.interface(), operation, effective) catch |err| switch (err) {
                        error.OutOfMemory, error.Cancelled, error.DeadlineExceeded => |shared| return shared,
                        else => {
                            scratch.deinit();
                            return .{ .failed = "the journal rejected the model record" };
                        },
                    };
                }
                const provider = try self.app.allocator.dupe(u8, effective.selected.provider);
                self.app.allocator.free(self.provider);
                self.provider = provider;
                self.session.switchModel(effective);
                self.rule = .switched;
                self.retained.deinit();
                self.retained = scratch;
                return .{ .model = .{ .model = effective.runtime.model, .provider = effective.selected.provider, .id = effective.selected.model } };
            },
        }
    }

    /// Reloads the file, toggles, and saves, so another instance's additions survive and the
    /// picker never shows a toggle the file does not hold.
    fn favorite(raw: *anyopaque, operation: io.Context, provider: []const u8, id: []const u8) io.Error!?[]const u8 {
        const self: *ModelSwitcher = @ptrCast(@alignCast(raw));
        try operation.check();
        const directory = self.config_directory orelse return "no user configuration directory. Set FOO_CONFIG_DIR to an absolute path";
        const saved = cli.favorites.update(self.app.allocator, operation.io, directory, provider, id) catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.Malformed => try self.fileMessage("favorites file is malformed", directory),
            error.Unreadable => try self.fileMessage("favorites file is unreadable", directory),
            error.IoFailure, error.LimitExceeded => try self.fileMessage("could not write", directory),
            error.Busy => "favorites are being updated by another foo. Try again",
        };
        self.favorites.deinit();
        self.favorites = saved;
        return null;
    }

    fn fileMessage(self: *ModelSwitcher, what: []const u8, directory: []const u8) io.Error![]const u8 {
        const path = try std.fs.path.join(self.retained.allocator(), &.{ directory, cli.favorites.file_name });
        return std.fmt.allocPrint(self.retained.allocator(), "{s}: {s}", .{ what, path });
    }
};

/// The host side of `/reload`: the launch's configuration layers resolved again around the current
/// model, then bound to the session.
pub const Reloader = struct {
    switcher: *ModelSwitcher,
    /// Holds the session's settings after a reload until the next one replaces them.
    retained: std.heap.ArenaAllocator,
    /// The last failure sentence.
    message: std.heap.ArenaAllocator,

    pub fn init(switcher: *ModelSwitcher) Reloader {
        const a = switcher.app.allocator;
        return .{ .switcher = switcher, .retained = .init(a), .message = .init(a) };
    }

    pub fn deinit(self: *Reloader) void {
        self.retained.deinit();
        self.message.deinit();
    }

    pub fn interface(self: *Reloader) tui.Reload {
        return .{ .context = self, .reload_fn = reload };
    }

    fn reload(raw: *anyopaque, operation: io.Context) io.Error!tui.Reloaded {
        const self: *Reloader = @ptrCast(@alignCast(raw));
        const switcher = self.switcher;
        const session = switcher.session;
        var scratch = std.heap.ArenaAllocator.init(switcher.app.allocator);
        defer scratch.deinit();
        const a = scratch.allocator();
        const current = session.settings;
        const text = try std.mem.concat(a, u8, &.{ current.selected.provider, "/", current.selected.model });
        const next = switch (try cli.models.select(a, operation, switcher.launch, &switcher.app.authentication, text, current.selected.provider, switcher.rule)) {
            .failed => |failure| return self.fail(failure.message),
            .model => |resolved| resolved,
        };
        if (try session.rebind(operation, next)) |refusal| return self.fail(refusal);
        std.mem.swap(std.heap.ArenaAllocator, &self.retained, &scratch);
        return .{ .settings = .{ .runtime = next.runtime, .tui = next.launch.tui, .provider = next.selected.provider, .id = next.selected.model } };
    }

    fn fail(self: *Reloader, sentence: []const u8) io.Error!tui.Reloaded {
        _ = self.message.reset(.retain_capacity);
        return .{ .failed = try self.message.allocator().dupe(u8, sentence) };
    }
};

/// The host side of `/config`: the session's effective configuration, redacted.
pub const ConfigView = struct {
    session: *Session,
    arena: std.heap.ArenaAllocator,

    pub fn init(session: *Session) ConfigView {
        return .{ .session = session, .arena = .init(session.app.allocator) };
    }

    pub fn deinit(self: *ConfigView) void {
        self.arena.deinit();
    }

    pub fn interface(self: *ConfigView) tui.Config {
        return .{ .context = self, .json_fn = json };
    }

    fn json(raw: *anyopaque, operation: io.Context) io.Error![]const u8 {
        const self: *ConfigView = @ptrCast(@alignCast(raw));
        try operation.check();
        _ = self.arena.reset(.retain_capacity);
        return configuration.effectiveJson(self.arena.allocator(), self.session.settings) catch |err| switch (err) {
            error.InvalidConfiguration, error.InvalidJson, error.UnsupportedVersion => error.Unavailable,
            else => |shared| shared,
        };
    }
};

/// The host side of `/mcp`: the session's configured servers and their peers.
pub const McpView = struct {
    session: *Session,
    rows: std.ArrayList(tui.McpServer) = .empty,

    pub fn deinit(self: *McpView) void {
        self.rows.deinit(self.session.app.allocator);
    }

    pub fn interface(self: *McpView) tui.Mcp {
        return .{ .context = self, .list_fn = list, .control_fn = control };
    }

    fn list(raw: *anyopaque, operation: io.Context) io.Error![]const tui.McpServer {
        const self: *McpView = @ptrCast(@alignCast(raw));
        try operation.check();
        self.rows.clearRetainingCapacity();
        for (self.session.slots) |slot| try self.rows.append(self.session.app.allocator, .{
            .id = slot.server.id,
            .transport = switch (slot.server.transport) {
                .stdio => .stdio,
                .http => .http,
            },
            .state = sameTag(tui.McpState, slot.state()),
        });
        return self.rows.items;
    }

    fn control(raw: *anyopaque, operation: io.Context, id: []const u8, action: tui.McpAction) io.Error!?tui.McpState {
        const self: *McpView = @ptrCast(@alignCast(raw));
        const state = try self.session.controlPeer(operation, id, sameTag(PeerAction, action)) orelse return null;
        return sameTag(tui.McpState, state);
    }
};

fn sameTag(comptime T: type, value: anytype) T {
    return switch (value) {
        inline else => |tag| @field(T, @tagName(tag)),
    };
}

/// The host side of `/logout`: the stored logins of the user configuration directory.
pub const AuthView = struct {
    app: *App,
    arena: std.heap.ArenaAllocator,

    const no_store = "no user configuration directory. Set FOO_CONFIG_DIR to an absolute path";

    pub fn init(app: *App) AuthView {
        return .{ .app = app, .arena = .init(app.allocator) };
    }

    pub fn deinit(self: *AuthView) void {
        self.arena.deinit();
    }

    pub fn interface(self: *AuthView) tui.Auth {
        return .{ .context = self, .list_fn = list, .logout_fn = logout };
    }

    fn list(raw: *anyopaque, operation: io.Context) io.Error!tui.Logins {
        const self: *AuthView = @ptrCast(@alignCast(raw));
        _ = self.arena.reset(.retain_capacity);
        const a = self.arena.allocator();
        const store = self.app.authentication.store orelse return .{ .failed = no_store };
        const snapshot = store.read(a, operation) catch |err| return .{ .failed = try self.failure(err) };
        const now_ms = std.Io.Timestamp.now(operation.io, .real).toMilliseconds();
        const logins = try a.alloc(tui.Login, snapshot.entries.count());
        for (logins, snapshot.entries.keys(), snapshot.entries.values()) |*login, provider, entry| login.* = switch (entry) {
            .api_key => .{ .provider = provider, .method = .api_key, .detail = "no expiry" },
            .oauth => |token| .{ .provider = provider, .method = .oauth, .detail = try std.fmt.allocPrint(a, "expires in {d}h", .{
                std.math.divCeil(i64, @max(0, token.expires_ms -| @as(i64, @intCast(now_ms))), 3_600_000) catch unreachable,
            }) },
        };
        return .{ .logins = logins };
    }

    /// Reads first because `Store.remove` succeeds when nothing is stored.
    fn logout(raw: *anyopaque, operation: io.Context, provider: []const u8) io.Error!tui.Logout {
        const self: *AuthView = @ptrCast(@alignCast(raw));
        _ = self.arena.reset(.retain_capacity);
        const a = self.arena.allocator();
        const store = self.app.authentication.store orelse return .{ .failed = no_store };
        const snapshot = store.read(a, operation) catch |err| return .{ .failed = try self.failure(err) };
        if (!snapshot.entries.contains(provider))
            return .{ .failed = try std.fmt.allocPrint(a, "not logged in to {s}", .{provider}) };
        store.remove(a, operation, provider) catch |err| return .{ .failed = try self.failure(err) };
        return .removed;
    }

    fn failure(self: *AuthView, err: auth.Error) io.Error![]const u8 {
        const failed = cli.authFailureMessage(self.arena.allocator(), self.app.authentication.store, err) catch |shared| return shared;
        return failed.message;
    }
};

/// The host side of `/login`: the `foo auth login` provider table and plan, and the store.
pub const LoginView = struct {
    app: *App,
    arena: std.heap.ArenaAllocator,

    pub fn init(app: *App) LoginView {
        return .{ .app = app, .arena = .init(app.allocator) };
    }

    pub fn deinit(self: *LoginView) void {
        self.arena.deinit();
    }

    pub fn interface(self: *LoginView) tui.LoginHost {
        return .{ .context = self, .providers_fn = providerList, .plan_fn = plan, .put_key_fn = putKey, .oauth_fn = runOAuth };
    }

    fn providerList(raw: *anyopaque, operation: io.Context) io.Error![]const u8 {
        const self: *LoginView = @ptrCast(@alignCast(raw));
        try operation.check();
        _ = self.arena.reset(.retain_capacity);
        const table = try cli.providerTable(self.arena.allocator(), self.app.authentication.registry);
        return std.mem.trimEnd(u8, table, "\n");
    }

    fn plan(raw: *anyopaque, operation: io.Context, provider: []const u8) io.Error!tui.LoginPlan {
        const self: *LoginView = @ptrCast(@alignCast(raw));
        try operation.check();
        _ = self.arena.reset(.retain_capacity);
        const a = self.arena.allocator();
        if (self.app.authentication.store == null) return .{ .failed = AuthView.no_store };
        if (!cli.login.isBuiltin(provider)) return .{ .failed = try cli.login.unknownProvider(a, provider, "Run /login to list providers") };
        return switch (try cli.login.plan(a, provider, .auto, auth.findFlow(self.app.authentication.registry, provider), true)) {
            .api_key => .api_key,
            .oauth => .oauth,
            .refuse => |message| .{ .failed = message },
        };
    }

    fn putKey(raw: *anyopaque, operation: io.Context, provider: []const u8, key: []const u8) io.Error!?[]const u8 {
        const self: *LoginView = @ptrCast(@alignCast(raw));
        _ = self.arena.reset(.retain_capacity);
        const a = self.arena.allocator();
        const store = self.app.authentication.store orelse return AuthView.no_store;
        store.put(a, operation, provider, .{ .api_key = key }) catch |err| return switch (err) {
            error.InvalidInput => "the API key holds spaces or control characters",
            else => (cli.authFailureMessage(a, store, err) catch |shared| return shared).message,
        };
        return null;
    }

    /// Runs on the TUI's login task, so it touches only `app.authentication`, which it reads,
    /// and an HTTP client of its own.
    fn runOAuth(raw: *anyopaque, a: alloc, operation: io.Context, provider: []const u8, notices: tui.LoginNotices) io.Error!?[]const u8 {
        const self: *LoginView = @ptrCast(@alignCast(raw));
        const resolver = &self.app.authentication;
        const store = resolver.store orelse return AuthView.no_store;
        const flow_login = switch (try cli.login.plan(a, provider, .auto, auth.findFlow(resolver.registry, provider), true)) {
            .oauth => |f| f,
            .api_key => return "this provider takes an API key",
            .refuse => |message| return message,
        };
        var client = try self.app.httpClient(operation);
        defer client.deinit();
        var prompt: OAuthPrompt = .{ .notices = notices };
        const token = flow_login(.{
            .a = a,
            .operation = operation,
            .http = client.interface(),
            .prompt = .{ .context = &prompt, .show_fn = OAuthPrompt.show },
        }) catch |err| return switch (err) {
            error.Cancelled => error.Cancelled,
            error.Authentication => try std.fmt.allocPrint(a, "login for {s} was not completed", .{provider}),
            error.DeadlineExceeded => try std.fmt.allocPrint(a, "login for {s} timed out", .{provider}),
            else => |e| (try cli.authFailureMessage(a, store, e)).message,
        };
        store.put(a, operation, provider, .{ .oauth = token }) catch |err| return (try cli.authFailureMessage(a, store, err)).message;
        return null;
    }

    const OAuthPrompt = struct {
        notices: tui.LoginNotices,

        fn show(raw: *anyopaque, operation: io.Context, notice: auth.Notice) auth.Error!void {
            const self: *OAuthPrompt = @ptrCast(@alignCast(raw));
            var buffer: [4096]u8 = undefined;
            const bytes = switch (notice) {
                .url => |url| std.fmt.bufPrint(&buffer, "Open this URL to log in:\n  {s}", .{url}),
                .device_code => |device| std.fmt.bufPrint(&buffer, "Open {s} and enter code {s}", .{ device.uri, device.code }),
            } catch return error.LimitExceeded;
            try self.notices.show(operation, bytes);
        }
    };
};

test "a slot reports the state of its peer" {
    const Wire = struct {
        fn exchange(_: *anyopaque, _: alloc, _: io.Context, _: mcp.link.Request, _: ?mcp.link.Observer, _: *io.Delivery) mcp.link.Error!mcp.link.Reply {
            return error.Unavailable;
        }
        fn shutdown(_: *anyopaque, _: io.Context) mcp.link.Error!void {}
    };
    var context: u8 = 0;
    const server: foo.config.McpServer = .{ .id = "work", .transport = .{ .http = .{ .url = "https://work.invalid/mcp" } } };
    var peer: Peer = .{
        .app = undefined,
        .client = try .init(.{ .context = &context, .exchange_fn = Wire.exchange, .shutdown_fn = Wire.shutdown }, .{ .server_id = server.id }),
        .link = undefined,
    };
    try std.testing.expectEqual(PeerState.not_connected, (Slot{ .server = server }).state());
    try std.testing.expectEqual(PeerState.failed, (Slot{ .server = server, .link = .failed }).state());
    try std.testing.expectEqual(PeerState.disabled, (Slot{ .server = server, .link = .disabled }).state());
    const open: Slot = .{ .server = server, .link = .{ .open = &peer } };
    try std.testing.expectEqual(PeerState.failed, open.state());
    peer.client.profile = .{ .revision = .@"2026-07-28", .capabilities = .{} };
    try std.testing.expectEqual(PeerState.connected, open.state());
    peer.client.expired.store(true, .release);
    try std.testing.expectEqual(PeerState.failed, open.state());
}

test "control enables and disables a peer, and a disabled server's tools leave the run" {
    const server: foo.config.McpServer = .{ .id = "work", .transport = .{ .http = .{ .url = "https://work.invalid/mcp" } } };
    const other: foo.config.McpServer = .{ .id = "other", .transport = .{ .http = .{ .url = "https://other.invalid/mcp" } } };
    var slots = [_]Slot{ .{ .server = server }, .{ .server = other } };
    var app: App = .{ .allocator = std.testing.allocator, .environ = undefined, .authentication = undefined, .native = .{} };
    var session: Session = undefined;
    session.app = &app;
    session.slots = &slots;
    session.settings.launch = .{};
    const cancellation: io.Cancellation = .{};
    const Clock = struct {
        fn now(_: *anyopaque) u64 {
            return 0;
        }
    };
    const operation: io.Context = .{ .io = std.testing.io, .cancellation = &cancellation, .clock = .{ .context = &app, .now_fn = Clock.now } };

    try std.testing.expectEqual(null, try session.controlPeer(operation, "nope", .disable));
    try std.testing.expect(!session.onlyDisabled("mcp_work_lookup"));
    try std.testing.expectEqual(PeerState.disabled, (try session.controlPeer(operation, "work", .disable)).?);
    try std.testing.expectEqual(PeerState.disabled, (try session.controlPeer(operation, "work", .reconnect)).?);
    try std.testing.expect(session.onlyDisabled("mcp_work_lookup"));
    try std.testing.expect(!session.onlyDisabled("mcp_other_lookup"));
    try std.testing.expect(!session.onlyDisabled("mcp_nobody_lookup"));
    try std.testing.expectEqual(PeerState.not_connected, (try session.controlPeer(operation, "work", .enable)).?);
    try std.testing.expectEqual(PeerState.not_connected, (try session.controlPeer(operation, "work", .enable)).?);
    try std.testing.expect(!session.onlyDisabled("mcp_work_lookup"));
    slots[1].link = .failed;
    try session.closePeers(operation);
    try std.testing.expectEqual(PeerState.not_connected, slots[1].state());
}
