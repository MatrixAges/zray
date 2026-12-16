const std = @import("std");
const rx_exports = @import("cli_source").rx_exports;
const rx = @import("rx");
const compiler = @import("compiler");
const rx_analysis = @import("rx_analysis");
const gateway = rx_analysis.gateway;
const Inputs = @import("watch_inputs").Inputs;
const Sources = @import("../sources.zig");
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
    texts: ?*Sources.RetainedTexts = null,
    gateway_execution: bool = false,
};

pub const GatewaySource = struct { path: []const u8, node: rx.ast.Node };
pub const Data = struct { gateway: ?GatewaySource = null, modules: []const rx.ModuleSource, stores: []const rx.ModuleSource, sources: []const rx.TextSource, functions: []const compiler.project.Source };

pub const Result = struct {
    arena: std.heap.ArenaAllocator,
    data: Data,
    gateway_analysis: ?gateway.Result = null,
    gateway_routes: ?GatewayRoutes = null,
    pub fn deinit(self: *Result) void {
        if (self.gateway_analysis) |*analysis| analysis.deinit();

        self.arena.deinit();

        self.* = undefined;
    }
};

fn gatewayRoutes(allocator: std.mem.Allocator, definition: *const gateway.Definition) !GatewayRoutes {
    const zx = @import("zx");
    const route_services = rx_exports.gateway_route_services;
    const Param = @typeInfo(@TypeOf(route_services)).@"fn".param_types[1].?;
    const Request = zx.facade.DerefOne(Param);

    const request: Request = .{
        .services = zx.columns.columns(@FieldType(Request, "services"), zx.memory.borrowTextColumn("service", definition.routes)),
        .service_routes = definition.service_routes,
    };

    return route_services(allocator, zx.facade.ref(Param, &request));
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
    temporary: std.heap.ArenaAllocator,
    reference_rows: std.ArrayList(collection_layouts.ReferenceEvent) = .empty,
    import_scope: compiler.project.ImportScope = undefined,
    documents: std.ArrayList(Document) = .empty,
    checked: ?rx.Result = null,
    const Kind = abi.native.@"zig:rx_collection_host".ReferenceKind;
    const Role = rx_analysis.project.source_graph.Reference;
    const Location = rx.ast.Location;
    pub const Error = rx.HostError || error{ReferenceDiagnostic};

    pub fn dependencies(self: *State) []const compiler.project.Package {
        return self.import_scope.dependencies(self.project.packages);
    }
    pub fn aliasRoot(self: *const State, path: []const u8) []const u8 {
        return self.project.aliasRoot(path, self.import_scope.root(""));
    }
    pub fn local(self: *State, path: []const u8, at: Location, role: Role) Error!void {
        return self.recordReference(.Local, path, at, role, null, null);
    }
    pub fn qualified(self: *State, path: []const u8, member: []const u8, at: Location) Error!void {
        return self.recordReference(.Qualified, path, at, .call, member, null);
    }
    pub fn store(self: *State, path: []const u8, at: Location, _: []const u8) Error!void {
        return self.recordReference(.Local, path, at, .store, null, null);
    }
    pub fn import(self: *State, path: []const u8, at: Location, role: Role, known: ?compiler.project.PackageMatch) Error!void {
        return self.recordReference(.Import, path, at, role, null, known);
    }

    pub fn fail(self: *State, at: Location, message: []const u8) Error {
        self.recordReference(.Diagnostic, message, at, .dependency, null, null) catch |err| return err;

        return error.ReferenceDiagnostic;
    }
    fn recordReference(self: *State, kind: Kind, path: []const u8, at: Location, role: Role, member: ?[]const u8, known: ?compiler.project.PackageMatch) Error!void {
        const allocator = self.temporary.allocator();

        const row = rx_exports.rx_reference_event(allocator, &.{
            .kind = kind,
            .path = path,
            .member = member,
            .line = at.line,
            .column = at.column,
            .offset = at.offset,
            .role = @fromBackingInt(@intCast(@backingInt(role))),
            .selected = known != null,
            .first = if (known) |match| match.first else null,
            .duplicate = if (known) |match| match.duplicate else false,
        }) catch return error.OutOfMemory;

        try self.reference_rows.append(allocator, row);
    }
    pub const Document = union(enum) {
        pending,
        zx: compiler.project.Source,
        xml: struct { module: rx.ModuleSource, bytes: []const u8 },
    };
    fn collect(result: *Result, backing: std.mem.Allocator, options: *const Options) !?Data {
        const allocator = result.arena.allocator();
        const root = try std.fs.path.resolve(allocator, &.{options.root});
        var project = options.project;
        project.root_dir = root;

        const physical_root = try std.Io.Dir.cwd().realPathFileAlloc(options.io, root, allocator);
        const listener_paths = try collectListenerPaths(options.io, allocator, root);
        var local_cache = compiler.project.ParseCache{ .allocator = allocator };

        defer local_cache.deinit();

        var state: State = .{
            .result = result,
            .backing = backing,
            .allocator = allocator,
            .options = options,
            .project = project,
            .cache = options.parse_cache orelse &local_cache,
            .temporary = .init(backing),
        };

        var store_arena = std.heap.ArenaAllocator.init(backing);

        defer store_arena.deinit();
        defer state.deinit();

        var stores: @import("cli_source").@"collect_rx_sources.State" = .{ .arena = &store_arena };

        defer stores.deinit();

        try stores.initialize();

        var input = try rx_exports.initial_rx_collection(allocator, &.{
            .entry = options.entry,
            .root = root,
            .physical_root = physical_root,
            .gateway_execution = options.gateway_execution,
            .listener_paths = listener_paths,
        });

        while (true) {
            const step = try rule.execute(&store_arena, input, &stores);

            input = step;
            input.waiting = false;

            switch (input.phase) {
                .ChoosePath => input.chosen = try selectCollectionPath(&state, input.index, input.candidate.?, input.select_zx),
                .ResolvePhysical => input.physical = try resolveCollectionPhysicalPath(&state, input.selected.?.absolute, input.reference.?.owner != null),
                .Read => input.file = try readCollectionFile(&state, input.selected.?.absolute, input.retained),
                .ZxReferences => input.events = try collectReferenceEvents(&state, input.document.?, true),
                .ParseXml => input.parsed = try parseCollectionXml(&state, input.document.?),
                .ValidateXml => input.validation = try validateCollectionXml(&state, input.index),
                .Gateway => input.routes = try prepareCollectionGateway(&state, input.index),
                .XmlReferences => input.events = try collectReferenceEvents(&state, input.document.?, false),
                .SelectReference => {
                    const event = input.events[@intCast(input.event_index)];

                    input.selected_reference = try @import("../sources.zig").modulePath(options.io, state.temporary.allocator(), input.selected_reference.?, false, event.member, options.inputs);
                },
                .ResolveReference => input.reference_target = try resolveReference(&state, input.selected.?.absolute, input.events[@intCast(input.event_index)], input.reference_owner != null, input.file_import.?),
                .Done => {
                    if (input.diagnostic) |message| try options.writer.writeAll(message);
                    if (input.reference_failed) return error.InvalidSourceGraph;

                    return try state.finish(input.records orelse return null);
                },
                .Start, .Next, .NextReference => unreachable,
            }
        }
    }

    fn finish(self: *const State, selected: RecordState) !Data {
        const allocator = self.allocator;
        const documents = self.documents.items;
        const modules = try allocator.alloc(rx.ModuleSource, selected.modules.len);
        const sources = try allocator.alloc(rx.TextSource, selected.modules.len);
        const stores = try allocator.alloc(rx.ModuleSource, selected.stores.len);
        const functions = try allocator.alloc(compiler.project.Source, selected.functions.len);

        const parsed_gateway: ?GatewaySource = if (selected.gateway) |row| gateway: {
            const document = documents[@intCast(row)].xml.module;

            break :gateway .{ .path = document.path, .node = document.node };
        } else null;

        for (selected.modules, modules, sources) |row, *module, *source| {
            const document = &documents[@intCast(row)].xml;

            module.* = document.module;
            source.* = .{ .path = module.path, .source = document.bytes, .alias_root = module.alias_root, .packages = module.packages };
        }

        for (selected.stores, stores) |row, *document| document.* = documents[@intCast(row)].xml.module;
        for (selected.functions, functions) |row, *function| function.* = documents[@intCast(row)].zx;

        return .{ .gateway = parsed_gateway, .modules = modules, .stores = stores, .sources = sources, .functions = functions };
    }

    fn deinit(self: *State) void {
        self.releaseDocument();
        self.temporary.deinit();
        self.documents.deinit(self.backing);
    }

    fn releaseDocument(self: *State) void {
        if (self.checked) |*checked| checked.deinit();

        self.checked = null;
    }
    pub fn fileUnavailable(_: *State, err: anyerror) !FileRead {
        if (err == error.OutOfMemory or err == error.InternalOverflow or err == error.Canceled) return err;

        return .{
            .problem = @errorName(err),
            .source = &.{},
            .fresh = false,
            .cache_row = null,
        };
    }
};

fn collectListenerPaths(io: std.Io, allocator: std.mem.Allocator, root_dir: []const u8) ![]const []const u8 {
    var directory = std.Io.Dir.cwd().openDir(io, root_dir, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound, error.NotDir => return &.{},
        else => return err,
    };

    defer directory.close(io);

    var walker = try directory.walk(allocator);

    defer walker.deinit();

    var paths: std.ArrayList([]const u8) = .empty;

    while (try walker.next(io)) |entry| {
        if (entry.kind != .file) continue;
        if (@import("../loop_copy.zig").isIgnoredProjectSubpath(entry.path)) continue;
        if (!std.mem.endsWith(u8, entry.path, ".listener.zx")) continue;
        try paths.append(allocator, try std.fs.path.resolve(allocator, &.{ root_dir, entry.path }));
    }

    std.mem.sort([]const u8, paths.items, {}, struct {
        fn lt(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.order(u8, a, b) == .lt;
        }
    }.lt);

    return paths.toOwnedSlice(allocator);
}

fn selectCollectionPath(self: *State, row: u64, candidate: []const u8, select_zx: bool) ![]const u8 {
    const allocator = self.allocator;
    const options = self.options;

    self.releaseDocument();

    _ = self.temporary.reset(.retain_capacity);

    const absolute = if (select_zx) try @import("../sources.zig").modulePath(options.io, allocator, candidate, false, null, options.inputs) else candidate;

    std.debug.assert(row == self.documents.items.len);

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
            .root = null,
            .problem = problem.problem,
        };
    };

    var owner_root: ?[]const u8 = null;

    if (self.project.package_scopes.len != 0) {
        const scope_root = compiler.project.ImportScope.init(self.project.package_scopes, absolute).root("");

        if (scope_root.len != 0) {
            owner_root = std.Io.Dir.cwd().realPathFileAlloc(options.io, scope_root, self.allocator) catch null;
        }
    }

    if (required and self.project.package_scopes.len != 0)
        try @import("../../package/project.zig").validateWithInputs(options.io, self.allocator, absolute, self.project.package_scopes, options.inputs);

    return .{
        .real = real,
        .root = owner_root,
        .problem = "",
    };
}

fn readCollectionFile(self: *State, absolute: []const u8, retained: bool) !FileRead {
    const options = self.options;
    const allocator = if (retained) options.retained_source_allocator orelse self.allocator else self.allocator;
    const documents = if (retained) options.texts else null;

    const text = Sources.readText(options.io, allocator, absolute, documents) catch |err| {
        return self.fileUnavailable(err);
    };

    if (text.fresh) if (options.inputs) |inputs| try inputs.record(options.io, absolute, text.source);

    return .{
        .problem = "",
        .source = text.source,
        .fresh = text.fresh,
        .cache_row = text.cache_row,
    };
}

const abi = @import("cli_abi");
const collection_layouts = abi.layouts.@"zig:rx_collection_host";
const CollectionDocument = collection_layouts.CollectionDocument;
const XmlValidation = abi.native.@"zig:rx_collection_host".XmlValidation;

fn collectReferenceEvents(self: *State, file: CollectionDocument, is_zx: bool) ![]const collection_layouts.ReferenceEvent {
    self.import_scope = compiler.project.ImportScope.init(self.project.package_scopes, file.absolute);
    self.reference_rows = .empty;
    const scanner = rx_analysis.project.source_graph.references;
    const row: usize = @intCast(file.row);

    if (is_zx) {
        self.documents.items[row] = .{ .zx = .{ .path = try self.allocator.dupe(u8, file.relative), .source = file.source } };

        if (std.mem.endsWith(u8, file.relative, ".state.zx") or std.mem.endsWith(u8, file.relative, ".listener.zx")) {
            scanner.collectAppStateSource(self, self.temporary.allocator(), file.source) catch |err| switch (err) {
                error.ReferenceDiagnostic => {},
                else => return err,
            };
        } else {
            const parsed = try self.cache.getModule(file.source, file.absolute);

            if (parsed.diagnostic() != null) return &.{};

            scanner.collectZx(self, parsed) catch |err| switch (err) {
                error.ReferenceDiagnostic => {},
                else => return err,
            };
        }
    } else {
        scanner.collect(self, self.documents.items[row].xml.module) catch |err| switch (err) {
            error.ReferenceDiagnostic => {},
            else => return err,
        };
    }

    return self.reference_rows.items;
}

fn resolveReference(self: *State, owner: []const u8, event: collection_layouts.ReferenceEvent, module: bool, file: bool) !collection_layouts.ReferenceTarget {
    const zx = @import("zx");
    var reporter: zx.Reporter = .{};
    const offset: usize = @intCast(event.offset);

    const known: ?compiler.project.PackageMatch = if (event.selected) .{
        .first = if (event.first) |index| @intCast(index) else null,
        .duplicate = event.duplicate,
    } else null;

    const target = compiler.project.resolveScopedTarget(
        .{ .source = self.temporary.allocator(), .compiled = self.allocator },
        owner,
        event.path,
        if (file) .File else .Package,
        self.project,
        self.import_scope,
        known,
        &reporter,
        .{ .start = offset, .end = offset },
    ) catch |err| {
        if (err == error.OutOfMemory or err == error.InternalOverflow) return err;

        return .{ .path = null, .executable = null, .diagnostic = reporter.diagnostic.?.message, .compiled = false };
    };

    switch (target) {
        .source => |path| return .{ .path = path, .executable = null, .diagnostic = null, .compiled = false },
        .compiled => |compiled| {
            const executable: ?bool = if (module and event.type_import) null else if (self.options.libraries) |libraries|
                (try libraries.add(self.options.io, compiled, self.project, self.options.inputs)).function != null

            else
                null;

            return .{ .path = null, .executable = executable, .diagnostic = null, .compiled = true };
        },
    }
}

fn parseCollectionXml(self: *State, file: CollectionDocument) !bool {
    const document = if (!file.fresh and file.cache_row != null)
        try self.options.texts.?.parse(@intCast(file.cache_row.?), file.source)

    else
        try rx.parseBorrowedIndexedXml(self.allocator, file.source);

    const parsed = document.xml;

    if (parsed.value == .diagnostic) return diagnose(self, file.relative, parsed.value.diagnostic);

    const scope = compiler.project.ImportScope.init(self.project.package_scopes, file.absolute);
    const packages = scope.dependencies(self.project.packages);
    const module: rx.ModuleSource = .{ .path = try self.allocator.dupe(u8, file.relative), .node = parsed.value.node, .packages = packages, .references = document.references };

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

fn prepareCollectionGateway(self: *State, row: u64) !?GatewayRoutes {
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

    _ = try writeDiagnostic(self, issue.path, issue.location.line, issue.location.column, issue.code, issue.message);

    return null;
}

fn writeDiagnostic(self: *State, path: []const u8, line: usize, column: usize, code: []const u8, message: []const u8) !bool {
    try self.options.writer.writeAll(try rx_exports.cli_diagnostic(self.temporary.allocator(), &.{
        .path = path,
        .code = code,
        .message = message,
        .source = null,
        .position = .{ .line = line, .column = column },
    }));

    return false;
}

fn diagnose(self: *State, path: []const u8, issue: rx.Diagnostic) !bool {
    return writeDiagnostic(self, path, issue.location.line, issue.location.column, @tagName(issue.code), issue.message);
}
