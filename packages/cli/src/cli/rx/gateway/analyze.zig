const std = @import("std");
const compiler = @import("compiler");
const gateway = @import("rx_analysis").gateway;
const collection = @import("../collection.zig");
const services = @import("../../library/analyze.zig");
const Loaded = @import("../../project.zig").Loaded;
const Inputs = @import("watch_inputs").Inputs;
const Export = @import("../../../package/manifest/model.zig").Export;
const abi = @import("cli_abi");
const GatewayRoutes = abi.layouts.@"zig:rx_execution_host".GatewayRoutes;
const GatewayService = abi.native.@"zig:rx_execution_host".GatewayService;
pub const Options = struct { io: std.Io, loaded: Loaded, writer: *std.Io.Writer, inputs: ?*Inputs = null, parse_cache: ?*compiler.project.ParseCache = null };

pub const Result = struct {
    gateway: gateway.Result,
    services: ?services.Result,
    pub fn deinit(self: *Result) void {
        if (self.services) |*value| value.deinit();

        self.gateway.deinit();

        self.* = undefined;
    }

    pub fn link(self: *Result, allocator: std.mem.Allocator) !?compiler.library.Result {
        if (self.services) |*value| return try value.link(allocator);

        return null;
    }
};

const State = struct {
    allocator: std.mem.Allocator,
    options: *const Options,
    loaded: ?collection.Result = null,
    gateway: ?gateway.Result = null,
    services: ?services.Result = null,
    fn deinit(self: *State) void {
        if (self.services) |*service| service.deinit();
        if (self.gateway) |*analyzed| analyzed.deinit();
        if (self.loaded) |*loaded| loaded.deinit();
    }

    fn take(self: *State) Result {
        const result: Result = .{ .gateway = self.gateway.?, .services = self.services };
        self.gateway = null;
        self.services = null;

        return result;
    }
};

pub fn run(allocator: std.mem.Allocator, options: Options) !?Result {
    var state: State = .{ .allocator = allocator, .options = &options };
    const rule = @import("cli_source").analyze_gateway_application;
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();
    defer state.deinit();

    var input: std.meta.Child(rule.Input) = .{
        .has_library = options.loaded.config.library != null,
        .root = options.loaded.project.root_dir,
        .entry = options.loaded.project.entry,
        .phase = .Start,
        .routes = null,
        .valid = false,
    };

    while (true) {
        const step = try rule.executeIn(arena.allocator(), &input);

        switch (step.outcome) {
            .Collect => {
                const paths = step.paths.?;

                input.routes = try collectDocuments(&state, arena.allocator(), paths.root, paths.owner);
                input.phase = .Documents;
            },
            .AnalyzeServices => {
                input.valid = try analyzeServices(&state, step.services.?);
                input.phase = .Services;
            },
            .Valid => return state.take(),
            .Invalid => return null,
            .SourceRequired => return error.GatewaySourceRequired,
            .OutsideProject => return error.RxEntryOutsideProject,
        }
    }
}

fn collectDocuments(self: *State, allocator: std.mem.Allocator, root: []const u8, owner: []const u8) !?*const GatewayRoutes {
    const options = self.options;

    self.loaded = try collection.load(self.allocator, .{
        .io = options.io,
        .root = root,
        .entry = owner,
        .writer = options.writer,
        .inputs = options.inputs,
        .project = options.loaded.project,
        .parse_cache = options.parse_cache,
    });

    const loaded = if (self.loaded) |*result| result else return null;
    const source = loaded.data.gateway orelse return error.ExpectedGateway;

    if (loaded.takeGateway()) |analyzed| {
        self.gateway = analyzed;

        return loaded.gateway_routes.?;
    }

    self.gateway = try gateway.analyze(self.allocator, .{ .owner = source.path, .node = source.node });

    const result = &self.gateway.?.value;

    if (result.* == .diagnostic) {
        const issue = result.diagnostic;

        try self.options.writer.print("{s}:{d}:{d}: {s}: {s}\n", .{ issue.path, issue.location.line, issue.location.column, issue.code, issue.message });

        return null;
    }

    return try collection.gatewayRoutes(allocator, &result.definition);
}

fn analyzeServices(self: *State, service_rows: []const GatewayService) !bool {
    const options = self.options;
    const exports = try self.allocator.alloc(Export, service_rows.len);

    defer self.allocator.free(exports);

    for (service_rows, 0..) |service, index| {
        exports[index] = .{ .path = service.name, .source = service.source };
    }

    var configured = options.loaded;

    configured.config.exports = exports;

    self.services = try services.run(self.allocator, .{
        .io = options.io,
        .backing = self.allocator,
        .loaded = configured,
        .writer = options.writer,
        .inputs = options.inputs,
        .parse_cache = options.parse_cache,
    });

    return self.services != null;
}
