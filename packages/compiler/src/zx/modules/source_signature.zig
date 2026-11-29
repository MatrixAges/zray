const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Types = @import("../analysis/types.zig");
pub const Ports = SignaturePorts;

const SignaturePorts = struct {
    input_type: ir.TypeId,
    output_type: ir.TypeId,
};

pub const Member = struct {
    pub const Kind = enum(u8) { callable, deferred, intrinsic };

    name: []const u8,
    kind: Kind,
    ports: Ports = .{ .input_type = Types.scalarId(.void), .output_type = Types.scalarId(.void) },
    source: []const u8 = &.{},
    has_store: bool = false,
};

pub const Result = struct {
    ports: Ports,
    exports: []const ir.Export,
    constant_exports: []const ir.Constant = &.{},
    members: []const Member = &.{},
    type_only: bool,
    has_store: bool,
    has_deferred_source: bool = false,
    deferred_source: []const u8 = &.{},
};

pub fn kinds(comptime Kinds: type) Kinds {
    return .{ .callable = @backingInt(Member.Kind.callable), .intrinsic = @backingInt(Member.Kind.intrinsic) };
}

pub fn bindingFacts(comptime Facts: type, source: @FieldType(Facts, "members"), stores: []const *const ir.StoreTable) Facts {
    return .{ .members = source, .stores = zx.columns.slice(@FieldType(Facts, "stores"), stores), .void_type = @backingInt(Types.scalarId(.void)) };
}

pub fn ports(types: *Types, program: anytype) zx.Error!Ports {
    const span = if (program.body) |body| body.span else zx.Span{ .start = 0, .end = 0 };

    return .{
        .input_type = if (program.body != null) try types.named(.{ .text = "Input", .span = span }) else Types.scalarId(.void),
        .output_type = if (program.body != null) try types.named(.{ .text = "Output", .span = span }) else Types.scalarId(.void),
    };
}

pub fn exports(types: *Types, view: anytype) zx.Error![]const ir.Export {
    const declarations = view.declarations();
    const result = try types.allocator.alloc(ir.Export, declarations.count());
    var iterator = declarations.iterator();

    for (result) |*item| {
        const declaration = iterator.next().?;

        item.* = .{
            .name = try types.allocator.dupe(u8, declaration.name.text),
            .type_id = try types.named(declaration.name),
        };
    }

    return result;
}

pub fn resolveParsed(types: *Types, input: anytype, constants: []const ir.Constant) zx.Error!Result {
    const Parsed = @import("../frontend/parse.zig").Parsed;

    if (comptime @TypeOf(input) != Parsed) return Generated.analyze(types, input.source, input.output, constants);
    if (comptime @import("parser_options").generated_parser) return Generated.analyzeNative(types, input.source, input.ast, constants);

    types.declarations = input.ast.declarations;

    try types.initialize();

    return resolve(types, input.ast, @import("type_views").Native{ .items = input.ast.declarations }, constants);
}

pub fn resolve(types: *Types, program: anytype, view: anytype, constants: []const ir.Constant) zx.Error!Result {
    const signature = try ports(types, program);

    return .{
        .ports = signature,
        .exports = try exports(types, view),
        .constant_exports = (try @import("../analysis/constants/declarations/seed.zig").apply(types, program.constants, constants)).exports,
        .type_only = program.body == null,
        .has_store = program.has_store,
    };
}

pub const Publication = struct {
    pub fn commit(allocator: std.mem.Allocator, target: []Member, source: []const Member, change: anytype) std.mem.Allocator.Error!void {
        const row: usize = @intCast(change.row);

        switch (change.action) {
            .Reserve => unreachable,
            .Forwarded => @memcpy(target[row..][0..source.len], source),
            .Reexport => {
                var member = source[@intCast(change.source_row)];
                member.name = try allocator.dupe(u8, change.name);
                target[row] = member;
            },
            .Value => {
                const name = if (change.own_name) try allocator.dupe(u8, change.name) else change.name;

                target[row] = .{
                    .name = name,
                    .kind = @fromBackingInt(change.kind),
                    .ports = .{ .input_type = @fromBackingInt(change.input_type), .output_type = @fromBackingInt(change.output_type) },
                    .has_store = change.has_store,
                };
            },
        }
    }
};

pub const Project = struct {
    const Origins = @import("nominal_origins.zig");
    pub const Ports = SignaturePorts;
    pub const missing_entry: zx.Diagnostic = .{ .code = .module, .span = .{ .start = 0, .end = 0 }, .message = "signature entry module is missing" };

    const BatchHost = struct {
        project: *@import("project.zig").Project,
        modules: []Module,
        pub fn commit(self: *BatchHost, pending: anytype) zx.Error!void {
            const item = pending.store_0 orelse return;
            const row: usize = @intCast(item.row);
            const project = self.project;

            try project.loadFrames(row, .signature);

            const unit = &project.units[row];

            self.modules[@intCast(item.index)] = .{
                .path = unit.path,
                .source_row = row,
                .signature = unit.signature.?,
                .type_imports = unit.signature_aliases,
                .function_imports = unit.signature_imports,
                .reexport_functions = unit.signature_reexports,
                .constant_imports = unit.signature_constant_imports,
            };
        }
    };

    pub fn runGenerated(state: *@import("project.zig").Project, entries: Entries, registered: bool) std.mem.Allocator.Error!@FieldType(@This().Result, "value") {
        const rule = @import("generated_project_signatures_batch");

        const count = switch (entries) {
            inline else => |items| items.len,
        };

        var arena = std.heap.ArenaAllocator.init(state.arena.child_allocator);

        defer arena.deinit();

        var buffer: [512]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());
        var host: BatchHost = .{ .project = state, .modules = try state.allocator.alloc(Module, count) };
        const index = state.options.source_index.?;

        const input: std.meta.Child(rule.Input) = .{
            .entries = count,
            .units = state.units.len,
            .rows = if (entries == .rows) entries.rows else null,
            .paths = if (entries == .paths) entries.paths else &.{},
            .root = if (entries == .paths and !registered) state.options.root_dir else null,
            .index = &.{ .keys = index.keys, .buckets = @ptrCast(&index.buckets), .capacity = index.buckets.len },
        };

        const complete = rule.executeIn(scratch.allocator(), &input, &host) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
            error.InvalidSource => {
                var issue = state.reporter.diagnostic.?;

                issue.source_index = state.current_source;

                return .{ .diagnostic = issue };
            },
            else => unreachable,
        };

        if (!complete) return .{ .diagnostic = missing_entry };

        return .{ .data = .{
            .types = state.types.view(),
            .nominal_types = state.nominal_origins.items.view(),
            .native_modules = state.native_modules.view(),
            .functions = state.functions.view(),
            .store_initializers = state.store_initializers.items,
            .modules = host.modules,
            .libraries = state.compiled_units.added,
        } };
    }

    pub const Entries = union(enum) {
        paths: []const []const u8,
        rows: []const u64,
    };
    pub const Module = struct {
        path: []const u8,
        source_row: usize,
        signature: @import("source_signature.zig").Result,
        type_imports: []const zx.ir.Export,
        function_imports: []const @import("function_import.zig"),
        constant_imports: []const zx.ir.Constant = &.{},
        reexport_functions: []const @import("function_import.zig") = &.{},
    };
    pub const Data = struct {
        types: zx.ir.TypeTable,
        nominal_types: Origins.Table,
        native_modules: zx.ir.NativeModuleTable,
        functions: zx.ir.FunctionTable,
        store_initializers: []const @import("compiled.zig").StoreInitializer,
        modules: []const Module,
        libraries: @import("compiled.zig").imports.Snapshot,
    };
    pub const Result = struct {
        arena: std.heap.ArenaAllocator,
        value: union(enum) { data: Data, diagnostic: zx.Diagnostic },
        pub fn deinit(self: *@This()) void {
            self.arena.deinit();

            self.* = undefined;
        }
    };
};

pub const Generated = struct {
    const Origins = @import("nominal_origins.zig");
    const generated = @import("generated_source_signature");
    const borrow = @import("zx").columns;
    const interface = @import("../analysis/analyzer/host/root.zig").Published;
    const Input = std.meta.Child(generated.Input);
    const Request = std.meta.Child(@typeInfo(@FieldType(Input, "request")).optional.child);
    const Declarations = std.meta.Child(@FieldType(Request, "declarations"));
    const Surface = std.meta.Child(@typeInfo(@FieldType(Input, "surface")).optional.child);

    pub fn analyze(types: *Types, source: []const u8, syntax: anytype, constants: []const zx.ir.Constant) zx.Error!Result {
        var arena = zx.Arena.init(types.allocator);

        defer arena.deinit();

        return run(types, &arena, source, borrow.pointer(@FieldType(Declarations, "syntax"), syntax), null, constants);
    }
    pub fn analyzeNative(types: *Types, source: []const u8, program: zx.ast.Program, constants: []const zx.ir.Constant) zx.Error!Result {
        var arena = zx.Arena.init(types.allocator);

        defer arena.deinit();

        const input = try @import("../analysis/analyzer/host/native/root.zig").convert(.header, arena.allocator(), program);

        return run(types, &arena, source, borrow.pointer(@FieldType(Declarations, "syntax"), input.syntax), borrow.pointer(@typeInfo(@FieldType(Declarations, "native")).optional.child, input.native), constants);
    }

    fn run(types: *Types, arena: *zx.Arena, source: []const u8, syntax: @FieldType(Declarations, "syntax"), native: @FieldType(Declarations, "native"), constants: []const zx.ir.Constant) zx.Error!Result {
        const allocator = arena.allocator();
        const type_base = zx.ir.TypeTable.borrow(std.meta.Child(@FieldType(Declarations, "type_base")), types.items.view());
        const nominal_base = Origins.Table.borrow(std.meta.Child(@FieldType(Declarations, "nominal_base")), if (types.shared) |shared| shared.origins.items.view() else .{});
        const origin: Origins.Origin = if (types.shared) |shared| shared.origin else .{ .source = "" };

        const nominal_origin: std.meta.Child(@FieldType(Declarations, "nominal_origin")) = .{
            .kind = switch (origin) {
                .source => 0,
                .native => 1,
                .external => 2,
            },
            .owner = switch (origin) {
                .source, .native => |name| name,
                .external => |value| value.module,
            },
            .member = if (origin == .external) origin.external.member else "",
        };

        const aliases = zx.ir.Export.borrowNames(types.aliases);
        const alias_view = @import("../analysis/types/resolve.zig").Batch.viewAliasRows(std.meta.Child(@FieldType(Declarations, "aliases")), &aliases);

        const declarations = Declarations{
            .bytes = source,
            .syntax = syntax,
            .native = native,
            .type_base = &type_base,
            .aliases = &alias_view,
            .nominal_base = &nominal_base,
            .nominal_origin = &nominal_origin,
            .shared = types.shared != null,
        };

        const Values = std.meta.Child(@typeInfo(@FieldType(Request, "imports")).optional.child);

        const request = Request{
            .declarations = &declarations,
            .imports = try @import("../analysis/constants/input.zig").marshal(Values, allocator, constants),
        };

        const analyzed = generated.executeIn(allocator, &.{ .request = &request, .surface = null }) catch |err| switch (err) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => return types.reporter.fail(.contract, .{ .start = 0, .end = 0 }, try std.fmt.allocPrint(types.allocator, "internal compiler error: generated signature analysis failed with {s}", .{@errorName(err)})),
        };

        const output = analyzed.analysis.?;

        if (output.diagnostic.message.len != 0) return types.reporter.fail(
            std.meta.stringToEnum(@FieldType(zx.Diagnostic, "code"), output.diagnostic.code) orelse unreachable,
            .{ .start = @intCast(output.diagnostic.start), .end = @intCast(output.diagnostic.end) },
            try types.allocator.dupe(u8, output.diagnostic.message),
        );

        var unshared: Origins.Storage = .{};
        const origins = if (types.shared) |shared| &shared.origins.items else &unshared;

        try @import("../analysis/semantic/merging/commit.zig").append(types.allocator, &types.items, origins, output.type_delta.*, output.nominal_delta.*);

        const surface: Surface = .{
            .export_names = output.export_names,
            .export_types = output.export_types,
            .constant_scope = output.constant_scope,
            .constant_first = output.constant_first,
        };

        const published = generated.executeIn(types.allocator, &.{ .request = null, .surface = &surface }) catch |err| switch (err) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => unreachable,
        };

        return .{
            .ports = .{ .input_type = @fromBackingInt(output.input_type), .output_type = @fromBackingInt(output.output_type) },
            .exports = try interface.exportRows(types.allocator, published.surface.?.exports),
            .constant_exports = try interface.constantRows(types.allocator, published.surface.?.constants),
            .type_only = output.type_only,
            .has_store = output.has_store,
        };
    }
};
