const std = @import("std");
const foo = @import("foo");
const cli = @import("cli");
const auth = @import("auth");
const configuration = @import("configuration");
const tui = @import("tui");
const acp = @import("acp");
const runtime = @import("contracts/runtime/session.zig");

pub fn main(init: std.process.Init) void {
    const status = run(init) catch |err| status: {
        report(init.io, @errorName(err));
        break :status .host;
    };
    if (status != .success) std.process.exit(@backingInt(status));
}

fn run(init: std.process.Init) !cli.Exit {
    var args = try std.process.Args.Iterator.initAllocator(init.minimal.args, init.gpa);
    defer args.deinit();
    _ = args.skip();
    var values: std.ArrayList([]const u8) = .empty;
    defer values.deinit(init.gpa);
    while (args.next()) |arg| try values.append(init.gpa, arg);
    const argv: []const []const u8 = if (values.items.len == 0)
        &.{"tui"}
    else if (values.items.len == 1 and eql(values.items[0], "--approve"))
        &.{ "tui", "--approve" }
    else
        values.items;

    if (argv.len == 1 and isHelp(argv[0])) {
        try std.Io.File.stdout().writeStreamingAll(init.io, cli.help);
        return .success;
    }
    if (argv.len == 1 and eql(argv[0], "--version")) {
        try std.Io.File.stdout().writeStreamingAll(init.io, "foo " ++ foo.version ++ "\n");
        return .success;
    }

    const cwd = try std.process.currentPathAlloc(init.io, init.gpa);
    defer init.gpa.free(cwd);
    var io = init.io;
    const cancellation: foo.io.Cancellation = .{};
    const operation: foo.io.Context = .{
        .io = io,
        .clock = .{ .context = &io, .now_fn = now },
        .cancellation = &cancellation,
    };
    const config_directory = try cli.arguments.userConfigDirectory(init.gpa, init.environ_map);
    defer if (config_directory) |directory| init.gpa.free(directory);
    var app: runtime.App = .{
        .allocator = init.gpa,
        .environ = init.environ_map,
        .authentication = .{
            .environment = init.environ_map,
            .store = if (config_directory) |directory| .{ .directory = directory } else null,
        },
        .native = .{ .environ = init.minimal.environ },
    };
    defer app.deinit();
    const environment_json = init.environ_map.get("FOO_CONFIG_JSON");
    const command = argv[0];
    if (eql(command, "tui") or eql(command, "acp") or eql(command, "mcp")) {
        return cli.withProcessSignals(operation, otherFrontend, .{ &app, cwd, argv, environment_json });
    }
    var network: Network = .{ .app = &app };
    defer network.deinit();
    return cli.executeProcess(init.gpa, operation, argv, .{
        .cwd = cwd,
        .environ = init.environ_map,
        .environment_json = environment_json,
        .discover_config = true,
        .runtime = app.cliRuntime(),
        .authentication = app.authentication,
        .network = .{ .context = &network, .open_fn = Network.open },
    });
}

const Network = struct {
    app: *runtime.App,
    client: ?foo.transport.Client = null,

    fn open(raw: *anyopaque, operation: foo.io.Context) foo.io.Error!foo.io.HttpTransport {
        const self: *Network = @ptrCast(@alignCast(raw));
        if (self.client == null) self.client = try self.app.httpClient(operation);
        return self.client.?.interface();
    }

    fn deinit(self: *Network) void {
        if (self.client) |*client| client.deinit();
    }
};

fn otherFrontend(operation: foo.io.Context, app: *runtime.App, cwd: []const u8, argv: []const []const u8, environment_json: ?[]const u8) cli.Exit {
    var arena = std.heap.ArenaAllocator.init(app.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const command = cli.arguments.parseWithDiscovery(allocator, argv, cwd, environment_json, app.environ) catch |err| {
        report(operation.io, @errorName(err));
        return switch (err) {
            error.InvalidArguments => .usage,
            error.LimitExceeded => .limit,
            error.OutOfMemory => .host,
        };
    };
    if (command.action == .help) {
        std.Io.File.stdout().writeStreamingAll(operation.io, cli.help) catch return .host;
        return .success;
    }
    if (command.action == .acp) return runAcp(app, operation, command.config);

    var readiness: cli.ReadinessCheck = .{ .a = allocator, .operation = operation, .resolver = &app.authentication };
    var input = command.config;
    input.readiness = readiness.interface();
    var diagnostic: ?configuration.Diagnostic = null;
    const settings = configuration.resolve(allocator, operation, input, &diagnostic) catch |err| {
        if (readiness.failure) |failure| {
            return cli.authFailure(allocator, operation, .{ .input = .stdin(), .output = .stdout(), .diagnostic = .stderr() }, app.authentication.store, failure);
        }
        if (diagnostic) |detail| {
            report(operation.io, cli.describeDiagnostic(allocator, detail) catch "configuration is invalid");
        } else report(operation.io, @errorName(err));
        return switch (err) {
            error.InvalidConfiguration, error.InvalidJson, error.UnsupportedVersion => .usage,
            else => |shared| cli.Exit.fromError(shared),
        };
    };
    return switch (command.action) {
        .mcp => |query| mcp: {
            const json = app.mcpContext(allocator, operation, settings, query) catch |err| {
                report(operation.io, @errorName(err));
                break :mcp cli.Exit.fromError(err);
            };
            cli.waitForOperation(operation, printMcp, .{ operation, json }) catch |err| {
                report(operation.io, @errorName(err));
                break :mcp cli.Exit.fromError(err);
            };
            break :mcp .success;
        },
        .tui => runTui(app, operation, command.config, settings, command.session),
        else => unreachable,
    };
}

fn printMcp(operation: foo.io.Context, json: []const u8) foo.io.Error!void {
    const out = std.Io.File.stdout();
    for ([_][]const u8{ json, "\n" }) |part| {
        out.writeStreamingAll(operation.io, part) catch |err| return switch (err) {
            error.Canceled => error.Cancelled,
            error.BrokenPipe => error.Disconnected,
            else => error.IoFailure,
        };
    }
}

fn runTui(app: *runtime.App, operation: foo.io.Context, launch: configuration.Input, resolved: configuration.Effective, mode: cli.SessionMode) cli.Exit {
    const streams: cli.Streams = .{ .input = .stdin(), .output = .stdout(), .diagnostic = .stderr() };
    if (mode == .@"resume" and resolved.launch.session.directory == null) {
        report(operation.io, "--resume requires a configured session directory");
        return .usage;
    }
    // A fresh session that cannot start must not create a journal; a resume checks the restored
    // model in `cli.models.prepare` instead.
    if (mode == .fresh) {
        var check = std.heap.ArenaAllocator.init(app.allocator);
        defer check.deinit();
        if (cli.checkCredentials(check.allocator(), operation, streams, resolved.runtime.model, &app.authentication)) |exit| return exit;
    }
    const session = runtime.Session.open(app, operation, resolved, @fromBackingInt(1), .{}, switch (mode) {
        .fresh => .fresh,
        .@"resume" => .@"resume",
    }) catch |err| {
        report(operation.io, @errorName(err));
        return switch (err) {
            error.SessionUnavailable => .storage,
            else => |shared| cli.Exit.fromError(shared),
        };
    };
    defer session.closeAfter(operation);
    var arena = std.heap.ArenaAllocator.init(app.allocator);
    defer arena.deinit();
    const store: ?foo.session.Store = if (session.local) |*local| local.store.interface() else null;
    const prepared = switch (cli.models.prepare(arena.allocator(), operation, launch, &app.authentication, resolved, store, mode) catch |err| {
        report(operation.io, @errorName(err));
        return cli.Exit.fromError(err);
    }) {
        .failed => |failure| {
            report(operation.io, failure.message);
            return failure.exit;
        },
        .ready => |prepared| prepared,
    };
    const settings = prepared.settings;
    session.switchModel(settings);
    var history: []const foo.provider.Message = &.{};
    if (prepared.recovery) |recovery| {
        if (recovery.uncertain_call_ids.len != 0) {
            report(operation.io, "unresolved tool effects");
            return .interrupted;
        }
        history = foo.provider.convert(arena.allocator(), recovery.messages, settings.runtime.model) catch |err| {
            report(operation.io, @errorName(err));
            return cli.Exit.fromError(err);
        };
    }
    const config_directory = cli.arguments.userConfigDirectory(arena.allocator(), app.environ) catch |err| {
        report(operation.io, @errorName(err));
        return .host;
    };
    var switcher = runtime.ModelSwitcher.init(app, session, launch, prepared.thinking, config_directory, operation.io) catch |err| {
        report(operation.io, @errorName(err));
        return cli.Exit.fromError(err);
    };
    defer switcher.deinit();
    var config_view = runtime.ConfigView.init(session);
    defer config_view.deinit();
    var auth_view = runtime.AuthView.init(app);
    defer auth_view.deinit();
    var login_view = runtime.LoginView.init(app);
    defer login_view.deinit();
    var mcp_view: runtime.McpView = .{ .session = session };
    defer mcp_view.deinit();
    var reloader = runtime.Reloader.init(&switcher);
    defer reloader.deinit();
    // Open peers borrow the reloaded servers, so they close before `reloader` frees them.
    defer session.closePeersAfter(operation);
    const selected = std.fmt.allocPrint(arena.allocator(), "{s}/{s}", .{ settings.selected.provider, settings.selected.model }) catch {
        report(operation.io, "OutOfMemory");
        return .host;
    };
    const result = cli.waitForOperation(operation, tui.run, .{ app.allocator, operation, tui.Options{
        .runner = session.runner(),
        .input = .{
            .session = session.id,
            .run = @fromBackingInt(1),
            .settings = settings.runtime,
            .messages = history,
            .tools = session.emptyRegistry(),
            .services = session.services(),
        },
        .settings = settings.launch.tui,
        .environ = app.environ,
        .selected = selected,
        .models = switcher.interface(),
        .config = config_view.interface(),
        .auth = auth_view.interface(),
        .login = login_view.interface(),
        .thinking = switcher.thinkingInterface(),
        .mcp = mcp_view.interface(),
        .reload = reloader.interface(),
    } }) catch |err| {
        report(operation.io, @errorName(err));
        return cli.Exit.fromError(err);
    };
    return if (result) |outcome| cli.Exit.fromOutcome(outcome) else .success;
}

fn runAcp(app: *runtime.App, operation: foo.io.Context, input: configuration.Input) cli.Exit {
    var factory = AcpFactory{ .app = app, .input = input };
    const result = cli.waitForOperation(operation, AcpFactory.serve, .{ &factory, operation.io }) catch |err| {
        report(operation.io, @errorName(err));
        return cli.Exit.fromError(err);
    };
    if (result.runtime_cleanup_failures != 0 or result.remote_cleanup_unconfirmed != 0) {
        report(operation.io, "ACP cleanup could not be confirmed");
        return .host;
    }
    return switch (result.reason) {
        .eof => .success,
        .cancelled => .cancelled,
        .invalid_frame, .input_failed, .output_failed, .output_pressure => .host,
    };
}

const AcpFactory = struct {
    app: *runtime.App,
    input: configuration.Input,

    fn serve(self: *AcpFactory, io: std.Io) foo.io.Error!acp.Report {
        return acp.serveStdio(self.app.allocator, io, .{
            .factory = .{ .context = self, .open_fn = open },
            .mcp_http = true,
        }) catch |err| switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            else => error.IoFailure,
        };
    }

    fn open(raw: *anyopaque, allocator: std.mem.Allocator, operation: foo.io.Context, input: acp.OpenInput) acp.OpenError!acp.Runtime {
        const self: *AcpFactory = @ptrCast(@alignCast(raw));
        var readiness: cli.ReadinessCheck = .{ .a = allocator, .operation = operation, .resolver = &self.app.authentication };
        var resolve_input = self.input;
        resolve_input.readiness = readiness.interface();
        var diagnostic: ?configuration.Diagnostic = null;
        var settings = configuration.resolve(allocator, operation, resolve_input, &diagnostic) catch |err| {
            if (readiness.failure != null) return error.AuthenticationRequired;
            return switch (err) {
                error.InvalidConfiguration, error.InvalidJson, error.UnsupportedVersion => error.InvalidInput,
                else => |shared| shared,
            };
        };
        {
            var check = std.heap.ArenaAllocator.init(allocator);
            defer check.deinit();
            const missing = cli.missingCredential(check.allocator(), operation, settings.runtime.model, &self.app.authentication) catch |err| return switch (err) {
                error.Authentication, error.InvalidStore, error.UnsafeStore, error.InsecurePermissions => error.AuthenticationRequired,
                else => |shared| shared,
            };
            if (missing != null) return error.AuthenticationRequired;
        }
        try validateEditorServers(self.app.environ, settings.runtime.mcp_servers, input.editor_servers);
        const launch_cwd = settings.runtime.cwd;
        settings.runtime.cwd = input.cwd;
        const session = runtime.Session.open(self.app, operation, settings, input.session, input.client, .{ .editor = launch_cwd }) catch |err| switch (err) {
            error.SessionUnavailable => return error.IoFailure,
            else => |shared| return shared,
        };
        return .{
            .context = session,
            .runner = session.runner(),
            .settings = settings.runtime,
            .prepare_fn = prepare,
            .close_fn = close,
        };
    }

    fn prepare(raw: *anyopaque, _: std.mem.Allocator, operation: foo.io.Context, _: foo.events.RunId) foo.io.Error!acp.RunServices {
        const session: *runtime.Session = @ptrCast(@alignCast(raw));
        try operation.check();
        return .{ .tools = session.emptyRegistry(), .services = session.services() };
    }

    fn close(raw: *anyopaque, operation: foo.io.Context) foo.io.Error!void {
        const session: *runtime.Session = @ptrCast(@alignCast(raw));
        try session.deinit(operation);
    }
};

fn validateEditorServers(environ: *const std.process.Environ.Map, configured: []const foo.config.McpServer, supplied: []const foo.config.McpServer) foo.io.Error!void {
    for (supplied) |request| {
        for (configured) |trusted| {
            if (eql(request.id, trusted.id) and matchingServer(environ, trusted, request)) break;
        } else return error.InvalidInput;
    }
}

fn matchingServer(environ: *const std.process.Environ.Map, trusted: foo.config.McpServer, supplied: foo.config.McpServer) bool {
    return switch (trusted.transport) {
        .stdio => |expected| supplied.transport == .stdio and
            matchingArgv(expected.argv, supplied.transport.stdio.argv) and
            matchingValues(environ, expected.environment, supplied.transport.stdio.environment, false),
        .http => |expected| supplied.transport == .http and
            eql(expected.url, supplied.transport.http.url) and
            matchingValues(environ, expected.headers, supplied.transport.http.headers, true),
    };
}

fn matchingArgv(trusted: []const []const u8, supplied: []const []const u8) bool {
    if (trusted.len != supplied.len) return false;
    for (trusted, supplied) |expected, actual| if (!eql(expected, actual)) return false;
    return true;
}

fn matchingValues(environ: *const std.process.Environ.Map, trusted: anytype, supplied: @TypeOf(trusted), comptime ignore_case: bool) bool {
    if (trusted.len != supplied.len) return false;
    for (trusted) |expected| {
        const value = auth.resolveValue(environ, expected.value) catch return false;
        for (supplied) |actual| {
            const same_name = if (ignore_case) std.ascii.eqlIgnoreCase(expected.name, actual.name) else eql(expected.name, actual.name);
            if (same_name and actual.value == .literal and eql(value, actual.value.literal)) break;
        } else return false;
    }
    return true;
}

fn isHelp(arg: []const u8) bool {
    return eql(arg, "--help") or eql(arg, "-h");
}

fn eql(left: []const u8, right: []const u8) bool {
    return std.mem.eql(u8, left, right);
}

fn now(raw: *anyopaque) u64 {
    const io: *std.Io = @ptrCast(@alignCast(raw));
    return @intCast(@max(0, std.Io.Clock.awake.now(io.*).toMilliseconds()));
}

pub fn report(io: std.Io, message: []const u8) void {
    std.Io.File.stderr().writeStreamingAll(io, "foo: ") catch return;
    std.Io.File.stderr().writeStreamingAll(io, message) catch return;
    std.Io.File.stderr().writeStreamingAll(io, "\n") catch {};
}

test {
    _ = runtime;
}
