const std = @import("std");
const rx = @import("rx");
const compiler = @import("compiler");
const rx_analysis = @import("rx_analysis");
const gateway = rx_analysis.gateway;
const Inputs = @import("watch_inputs").Inputs;
const Text = @import("../sources/text.zig");
const GatewayRoutes = @import("cli_abi").layouts.@"zig:rx_collection_host".GatewayRoutes;

pub const Options = struct {
    io: std.Io,
    root: []const u8,
    entry: []const u8,
    writer: *std.Io.Writer,
    inputs: ?*Inputs = null,
    project: compiler.project.Options = .{ .entry = "" },
    parse_cache: ?*compiler.project.ParseCache = null,
    libraries: ?*@import("../library/inputs.zig") = null,
    retained_source_allocator: ?std.mem.Allocator = null,
    texts: ?*Text.Cache = null,
    gateway_execution: bool = false,
};

pub const GatewaySource = struct { path: []const u8, node: rx.ast.Node };
pub const Data = struct { gateway: ?GatewaySource = null, modules: []const rx.ModuleSource, stores: []const rx.ModuleSource, sources: []const rx.TextSource, functions: []const rx.TextSource };

pub const Result = struct {
    arena: std.heap.ArenaAllocator,
    data: Data,
    gateway_analysis: ?gateway.Result = null,
    gateway_routes: ?*const GatewayRoutes = null,
    pub fn deinit(self: *Result) void {
        if (self.gateway_analysis) |*analysis| analysis.deinit();

        self.arena.deinit();

        self.* = undefined;
    }

    pub fn takeGateway(self: *Result) ?gateway.Result {
        const analysis = self.gateway_analysis;

        self.gateway_analysis = null;

        return analysis;
    }
};

fn gatewayRoutes(allocator: std.mem.Allocator, definition: *const gateway.Definition) !*const GatewayRoutes {
    return @import("cli_source").gateway_route_services.executeIn(allocator, &.{ .services = @ptrCast(&@import("zx").memory.borrowTextColumn("service", definition.routes)), .service_routes = definition.service_routes });
}

pub fn load(allocator: std.mem.Allocator, options: Options) !?Result {
    var result: Result = .{ .arena = std.heap.ArenaAllocator.init(allocator), .data = undefined };

    errdefer result.deinit();

    result.data = try State.collect(&result, allocator, &options) orelse {
        result.deinit();

        return null;
    };

    return result;
}

const Collector = @import("references/collector.zig");
const PhysicalResolution = @import("cli_abi").layouts.@"zig:rx_collection_host".PhysicalResolution;
const FileRead = @import("cli_abi").layouts.@"zig:rx_collection_host".FileRead;
const rule = @import("cli_source").collect_rx_sources;
const RecordState = std.meta.Child(@FieldType(rule.zx_pending, "store_1"));

pub const State = struct {
    result: *Result,
    backing: std.mem.Allocator,
    allocator: std.mem.Allocator,
    options: *const Options,
    project: compiler.project.Options,
    cache: *compiler.project.ParseCache,
    reference_memory: std.heap.ArenaAllocator,
    references: std.ArrayList(*const Collector.SourceReference) = .empty,
    documents: std.ArrayList(Document) = .empty,
    checked: ?rx.Result = null,
    pub const Document = union(enum) {
        pending,
        zx: rx.TextSource,
        xml: struct { module: rx.ModuleSource, bytes: []const u8 },
    };
    fn collect(result: *Result, backing: std.mem.Allocator, options: *const Options) !?Data {
        const allocator = result.arena.allocator();
        const root = try std.fs.path.resolve(allocator, &.{options.root});
        var project = options.project;
        project.root_dir = root;
        const physical_root = try std.Io.Dir.cwd().realPathFileAlloc(options.io, root, allocator);
        var local_cache = compiler.project.ParseCache{ .allocator = allocator };

        defer local_cache.deinit();

        var state: State = .{
            .result = result,
            .backing = backing,
            .allocator = allocator,
            .options = options,
            .project = project,
            .cache = options.parse_cache orelse &local_cache,
            .reference_memory = .init(backing),
        };

        var store_arena = std.heap.ArenaAllocator.init(backing);

        defer store_arena.deinit();
        defer state.deinit();

        var stores: @import("cli_source").@"collect_rx_sources.State" = .{ .arena = &store_arena };

        defer stores.deinit();

        try stores.initialize();

        var input = (try @import("cli_source").initial_rx_collection.executeIn(allocator, &.{
            .entry = options.entry,
            .root = root,
            .physical_root = physical_root,
            .gateway_execution = options.gateway_execution,
        })).*;

        var physical: PhysicalResolution = undefined;
        var file: FileRead = undefined;

        while (true) {
            const step = try rule.execute(&store_arena, &input, &stores);

            input = step.*;
            input.waiting = false;

            switch (input.phase) {
                .ChoosePath => input.chosen = try selectCollectionPath(&state, input.index, input.candidate.?, input.select_zx),
                .ResolvePhysical => {
                    physical = try resolveCollectionPhysicalPath(&state, input.selected.?.absolute, input.reference.?.owner != null);
                    input.physical = &physical;
                },
                .Read => {
                    file = try readCollectionFile(&state, input.selected.?.absolute, input.retained);
                    input.file = &file;
                },
                .ZxReferences => input.references = try collectZxReferences(&state, input.document.?),
                .ParseXml => input.parsed = try parseCollectionXml(&state, input.document.?),
                .ValidateXml => input.validation = try validateCollectionXml(&state, input.index),
                .Gateway => input.routes = try prepareCollectionGateway(&state, input.index),
                .XmlReferences => input.references = try collectXmlReferences(&state, input.index, input.selected.?.absolute),
                .Done => {
                    if (input.issue) |issue| try options.writer.print("{s}: {s}\n", .{ issue.path, issue.message });

                    return try state.finish(input.records orelse return null);
                },
                .Start, .Next => unreachable,
            }
        }
    }

    fn finish(self: *const State, selected: RecordState) !Data {
        const allocator = self.allocator;
        const documents = self.documents.items;
        const modules = try allocator.alloc(rx.ModuleSource, selected.modules.len);
        const sources = try allocator.alloc(rx.TextSource, selected.modules.len);
        const stores = try allocator.alloc(rx.ModuleSource, selected.stores.len);
        const functions = try allocator.alloc(rx.TextSource, selected.functions.len);

        const parsed_gateway: ?GatewaySource = if (selected.gateway) |row| gateway: {
            const document = documents[@intCast(row)].xml.module;

            break :gateway .{ .path = document.path, .node = document.node };
        } else null;

        for (selected.modules, modules, sources) |row, *module, *source| {
            const document = &documents[@intCast(row)].xml;

            module.* = document.module;
            source.* = .{ .path = module.path, .source = document.bytes, .packages = module.packages };
        }

        for (selected.stores, stores) |row, *store| store.* = documents[@intCast(row)].xml.module;
        for (selected.functions, functions) |row, *function| function.* = documents[@intCast(row)].zx;

        return .{ .gateway = parsed_gateway, .modules = modules, .stores = stores, .sources = sources, .functions = functions };
    }

    fn deinit(self: *State) void {
        self.releaseDocument();
        self.reference_memory.deinit();
        self.documents.deinit(self.backing);
        self.references.deinit(self.backing);
    }

    fn releaseDocument(self: *State) void {
        if (self.checked) |*checked| checked.deinit();

        self.checked = null;
    }

    fn collector(self: *State, owner: []const u8) Collector {
        const options = self.options;

        return .{
            .allocator = self.allocator,
            .temporary = &self.reference_memory,
            .options = self.project,
            .owner = owner,
            .paths = &self.references,
            .path_allocator = self.backing,
            .io = options.io,
            .inputs = options.inputs,
            .libraries = options.libraries,
            .writer = options.writer,
        };
    }
    pub fn fileUnavailable(_: *State, err: anyerror) !FileRead {
        if (err == error.OutOfMemory or err == error.Canceled) return err;

        return .{
            .problem = @errorName(err),
            .source = &.{},
            .fresh = false,
        };
    }
};

fn selectCollectionPath(self: *State, row: u64, candidate: []const u8, select_zx: bool) ![]const u8 {
    const allocator = self.allocator;
    const options = self.options;

    self.releaseDocument();

    _ = self.reference_memory.reset(.retain_capacity);

    const absolute = if (select_zx) try @import("../sources.zig").modulePath(options.io, allocator, candidate, false, null, options.inputs) else candidate;

    std.debug.assert(row == self.documents.items.len);
    self.references.clearRetainingCapacity();

    try self.documents.append(self.backing, .pending);

    return absolute;
}

fn resolveCollectionPhysicalPath(self: *State, absolute: []const u8, required: bool) !PhysicalResolution {
    const options = self.options;

    if (options.inputs) |inputs| try inputs.add(options.io, absolute);

    const real = std.Io.Dir.cwd().realPathFileAlloc(options.io, absolute, self.allocator) catch |err| {
        const problem = try self.fileUnavailable(err);

        return .{
            .real = "",
            .problem = problem.problem,
        };
    };

    if (required and self.project.package_scopes.len != 0)
        try @import("../../package/project.zig").validateWithInputs(options.io, self.allocator, absolute, self.project.package_scopes, options.inputs);

    return .{
        .real = real,
        .problem = "",
    };
}

fn readCollectionFile(self: *State, absolute: []const u8, retained: bool) !FileRead {
    const options = self.options;
    const allocator = if (retained) options.retained_source_allocator orelse self.allocator else self.allocator;
    const documents = if (retained) options.texts else null;

    const text = Text.read(options.io, allocator, absolute, documents) catch |err| {
        return self.fileUnavailable(err);
    };

    if (text.fresh) if (options.inputs) |inputs| try inputs.record(options.io, absolute, text.bytes);

    return .{
        .problem = "",
        .source = text.bytes,
        .fresh = text.fresh,
    };
}

const abi = @import("cli_abi");
const CollectionDocument = abi.layouts.@"zig:rx_collection_host".CollectionDocument;
const XmlValidation = abi.native.@"zig:rx_collection_host".XmlValidation;

fn collectZxReferences(self: *State, file: *const CollectionDocument) ![]const *const Collector.SourceReference {
    self.documents.items[@intCast(file.row)] = .{ .zx = .{ .path = file.relative, .source = file.source } };

    const parsed = try self.cache.getModule(file.source, file.absolute);

    if (parsed.diagnostic() == null) {
        var collector = self.collector(file.absolute);

        try rx_analysis.project.source_graph.references.collectZx(&collector, parsed);
    }

    return self.references.items;
}

fn parseCollectionXml(self: *State, file: *const CollectionDocument) !bool {
    const cache = if (file.retained) self.options.texts else null;
    const text: Text.Read = .{ .bytes = file.source, .fresh = file.fresh };
    const document = try Text.parseRx(self.allocator, cache, file.absolute, text);
    const parsed = document.xml;

    if (parsed.value == .diagnostic) return diagnose(self, file.relative, parsed.value.diagnostic);

    const scope = compiler.project.ImportScope.init(self.project.package_scopes, file.absolute);
    const packages = scope.dependencies(self.project.packages);
    const module: rx.ModuleSource = .{ .path = file.relative, .node = parsed.value.node, .packages = packages, .references = document.references };

    self.documents.items[@intCast(file.row)] = .{ .xml = .{ .module = module, .bytes = file.source } };

    return true;
}

fn validateCollectionXml(self: *State, row: u64) !XmlValidation {
    const module = &self.documents.items[@intCast(row)].xml.module;

    self.checked = try rx.validateSource(self.backing, module);

    const checked = &self.checked.?;

    if (checked.value == .diagnostic) {
        _ = try diagnose(self, module.path, checked.value.diagnostic);

        return .Invalid;
    }

    const data = checked.value.data;

    return if (data != .gateway) .Valid else if ((data.gateway.attributes.protocol orelse .http) == .http) .HttpGateway else .OtherGateway;
}

fn prepareCollectionGateway(self: *State, row: u64) !?*const GatewayRoutes {
    const module = &self.documents.items[@intCast(row)].xml.module;
    const attrs = self.checked.?.value.data.gateway.attributes;

    self.result.gateway_analysis = try gateway.analyze(self.backing, .{
        .owner = module.path,
        .node = module.node,
        .validated_attributes = attrs,
    });

    const value = &self.result.gateway_analysis.?.value;

    if (value.* != .diagnostic) {
        const routes = try gatewayRoutes(self.allocator, &value.definition);

        self.result.gateway_routes = routes;

        return routes;
    }

    const issue = value.diagnostic;

    try self.options.writer.print("{s}:{d}:{d}: {s}: {s}\n", .{ issue.path, issue.location.line, issue.location.column, issue.code, issue.message });

    return null;
}

fn collectXmlReferences(self: *State, row: u64, absolute: []const u8) !?[]const *const Collector.SourceReference {
    var collector = self.collector(absolute);
    const module = self.documents.items[@intCast(row)].xml.module;

    if (!self.options.gateway_execution) collector.document = module.path;

    rx_analysis.project.source_graph.references.collect(&collector, module) catch |err| {
        if (err == error.InvalidSourceGraph) return null;

        return err;
    };

    return self.references.items;
}

fn diagnose(self: *State, path: []const u8, issue: rx.Diagnostic) !bool {
    try self.options.writer.print("{s}:{d}:{d}: {t}: {s}\n", .{ path, issue.location.line, issue.location.column, issue.code, issue.message });

    return false;
}
