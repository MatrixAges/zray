const std = @import("std");
const compiler = @import("compiler");
const gateway = @import("rx_analysis").gateway;
const collection = @import("../collection.zig");
const services = @import("../../library/analyze.zig");
const Loaded = @import("../../project.zig").Loaded;
const Inputs = @import("watch_inputs").Inputs;
const Export = @import("../../../package/manifest/model.zig").Export;
const GatewayRoutes = @import("cli_abi").layouts.@"zig:rx_collection_host".GatewayRoutes;
const Services = std.meta.Child(@FieldType(std.meta.Child(@import("cli_source").analyze_gateway_application.Output), "services"));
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
    services: ?services.Result = null,
    fn deinit(self: *State) void {
        if (self.services) |*service| service.deinit();
        if (self.loaded) |*loaded| loaded.deinit();
    }
    fn take(self: *State) Result {
        const result: Result = .{ .gateway = self.loaded.?.takeGateway().?, .services = self.services };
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

    var input = (try @import("cli_source").initial_gateway_analysis.executeIn(arena.allocator(), &.{ .has_library = options.loaded.config.library != null, .root = options.loaded.project.root_dir, .entry = options.loaded.project.entry })).*;

    while (true) {
        const step = try rule.executeIn(arena.allocator(), &input);

        switch (step.outcome) {
            .Collect => {
                const paths = step.paths.?;

                input.routes = try collectDocuments(&state, paths.root, paths.owner);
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

fn collectDocuments(self: *State, root: []const u8, owner: []const u8) !?*const GatewayRoutes {
    const options = self.options;

    self.loaded = try collection.load(self.allocator, .{
        .io = options.io,
        .root = root,
        .entry = owner,
        .writer = options.writer,
        .inputs = options.inputs,
        .project = options.loaded.project,
        .parse_cache = options.parse_cache,
        .gateway_execution = true,
    });

    const loaded = if (self.loaded) |*result| result else return null;

    if (loaded.data.gateway == null) return error.ExpectedGateway;

    return loaded.gateway_routes.?;
}

fn analyzeServices(self: *State, service_rows: Services) !bool {
    const options = self.options;
    const exports = try @import("zx").columns.bridge([]const Export, self.allocator, service_rows);

    defer self.allocator.free(exports);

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
