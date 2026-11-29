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

pub fn gatewayRoutes(allocator: std.mem.Allocator, definition: *const gateway.Definition) std.mem.Allocator.Error!*const GatewayRoutes {
    const route_services = try allocator.alloc([]const u8, definition.routes.len);

    for (definition.routes, route_services) |route, *service| service.* = route.service;

    const routes = try allocator.create(GatewayRoutes);

    routes.* = .{ .route_services = route_services, .service_routes = definition.service_routes };

    return routes;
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

pub fn outside(path: []const u8) bool {
    return std.fs.path.isAbsolute(path) or std.mem.eql(u8, path, "..") or std.mem.startsWith(u8, path, "../") or std.mem.startsWith(u8, path, "..\\");
}

const Collector = @import("references/collector.zig");
const PhysicalResolution = @import("cli_abi").layouts.@"zig:rx_collection_host".PhysicalResolution;
const CollectionPath = @import("cli_abi").layouts.@"zig:rx_collection_host".CollectionPath;
const FileRead = @import("cli_abi").layouts.@"zig:rx_collection_host".FileRead;
const rule = @import("cli_source").collect_rx_sources;
const WorkState = std.meta.Child(@FieldType(rule.zx_pending, "store_0"));
const RecordState = std.meta.Child(@FieldType(rule.zx_pending, "store_1"));
const PhysicalState = std.meta.Child(@FieldType(rule.zx_pending, "store_2"));

const StoreHost = struct {
    store_0: *WorkState,
    store_1: *RecordState,
    store_2: *PhysicalState,
    pub fn commit(self: *StoreHost, pending: anytype) error{}!void {
        if (pending.store_0) |next| self.store_0.* = next;
        if (pending.store_1) |next| self.store_1.* = next;
        if (pending.store_2) |next| self.store_2.* = next;
    }
};

pub const State = struct {
    result: *Result,
    backing: std.mem.Allocator,
    allocator: std.mem.Allocator,
    options: *const Options,
    project: compiler.project.Options,
    physical_root: []const u8,
    cache: *compiler.project.ParseCache,
    reference_memory: std.heap.ArenaAllocator,
    references: std.ArrayList([]const u8) = .empty,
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
            .physical_root = physical_root,
            .cache = options.parse_cache orelse &local_cache,
            .reference_memory = .init(backing),
        };

        var store_arena = std.heap.ArenaAllocator.init(backing);

        defer store_arena.deinit();
        defer state.deinit();

        var seen: PhysicalState = &.{ .real_paths = &.{}, .logical_paths = &.{} };
        var records: RecordState = &.{ .functions = &.{}, .modules = &.{}, .stores = &.{}, .gateway = null };
        var work: WorkState = &.{ .paths = &.{}, .seen = &.{ .keys = &.{}, .values = &.{}, .buckets = &.{} } };
        var host: StoreHost = .{ .store_0 = &work, .store_1 = &records, .store_2 = &seen };

        var input: std.meta.Child(rule.Input) = .{
            .phase = .Start,
            .waiting = false,
            .entry = options.entry,
            .root = root,
            .index = 0,
            .candidate = null,
            .select_zx = false,
            .selected = null,
            .kind = null,
            .retained = false,
            .physical = null,
            .file = null,
            .document = null,
            .references = null,
            .parsed = false,
            .validation = null,
            .routes = null,
            .records = null,
            .issue = null,
        };

        var selected: CollectionPath = undefined;
        var physical: PhysicalResolution = undefined;
        var file: FileRead = undefined;

        while (true) {
            const step = try rule.execute(&store_arena, &input, &host);

            input = step.*;
            input.waiting = false;

            switch (input.phase) {
                .ChoosePath => {
                    selected = try selectCollectionPath(&state, input.index, input.candidate.?, input.select_zx);
                    input.selected = &selected;
                },
                .ResolvePhysical => {
                    physical = try resolveCollectionPhysicalPath(&state, input.selected.?.absolute);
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
        if (err == error.OutOfMemory) return err;

        return .{
            .availability = if (err == error.FileNotFound) .Missing else .Failed,
            .problem = @errorName(err),
            .source = &.{},
            .fresh = false,
        };
    }
};

fn selectCollectionPath(self: *State, row: u64, candidate: []const u8, select_zx: bool) !CollectionPath {
    const allocator = self.allocator;
    const root = self.project.root_dir;
    const options = self.options;

    self.releaseDocument();

    _ = self.reference_memory.reset(.retain_capacity);

    const absolute = if (select_zx) try @import("../sources.zig").modulePath(options.io, allocator, candidate, false, null, options.inputs) else candidate;
    const path = try std.fs.path.relative(allocator, root, null, root, absolute);

    std.debug.assert(row == self.documents.items.len);
    self.references.clearRetainingCapacity();

    try self.documents.append(self.backing, .pending);

    return .{ .absolute = absolute, .relative = path };
}

fn resolveCollectionPhysicalPath(self: *State, absolute: []const u8) !PhysicalResolution {
    const options = self.options;

    if (options.inputs) |inputs| try inputs.add(options.io, absolute);

    const real = std.Io.Dir.cwd().realPathFileAlloc(options.io, absolute, self.allocator) catch |err| {
        const problem = try self.fileUnavailable(err);

        return .{
            .availability = problem.availability,
            .real = "",
            .relative = "",
            .problem = problem.problem,
        };
    };

    const relative = try std.fs.path.relative(self.allocator, self.physical_root, null, self.physical_root, real);

    return .{
        .availability = .Ready,
        .real = real,
        .relative = relative,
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
        .availability = .Ready,
        .problem = "",
        .source = text.bytes,
        .fresh = text.fresh,
    };
}

const abi = @import("cli_abi");
const CollectionDocument = abi.layouts.@"zig:rx_collection_host".CollectionDocument;
const XmlValidation = abi.native.@"zig:rx_collection_host".XmlValidation;

fn collectZxReferences(self: *State, file: *const CollectionDocument) ![]const []const u8 {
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

    if (data == .gateway and (data.gateway.attributes.protocol orelse .http) == .http) return .HttpGateway;

    return .Valid;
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

fn collectXmlReferences(self: *State, row: u64, absolute: []const u8) !?[]const []const u8 {
    var collector = self.collector(absolute);
    const module = self.documents.items[@intCast(row)].xml.module;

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
