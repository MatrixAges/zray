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

fn ptrOrVal(comptime T: type, value: anytype) T {
    return if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one) value else value.*;
}

fn deref(value: anytype) zx.facade.DerefOne(@TypeOf(value)) {
    return if (comptime @typeInfo(@TypeOf(value)) == .pointer and @typeInfo(@TypeOf(value)).pointer.size == .one) value.* else value;
}

pub fn kinds(comptime Kinds: type) Kinds {
    return .{ .callable = @backingInt(Member.Kind.callable), .intrinsic = @backingInt(Member.Kind.intrinsic) };
}

pub fn bindingFacts(comptime Facts: type, allocator: std.mem.Allocator, source: anytype, stores: []const *const ir.StoreTable) std.mem.Allocator.Error!Facts {
    return .{
        .members = ptrOrVal(@FieldType(Facts, "members"), source),
        .stores = if (comptime @typeInfo(std.meta.Elem(@FieldType(Facts, "stores"))) == .pointer) zx.columns.slice(@FieldType(Facts, "stores"), stores) else try zx.columns.pointers(@FieldType(Facts, "stores"), allocator, stores),
        .void_type = @backingInt(Types.scalarId(.void)),
    };
}

pub fn resolveParsed(types: *Types, input: anytype, constants: []const ir.Constant) zx.Error!Result {
    return Generated.analyze(types, input.source, input.output, constants);
}

pub fn publish(project: *@import("project.zig").Project, frame: *const @import("project.zig").LoadFrame, signature: *Result) zx.Error!void {
    const rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "ProjectFinishSignature", "project_finish_signature");
    const Input = rule.ValueInput;
    const NativeBindings = zx.facade.DerefOne(@FieldType(Input, "native_bindings"));
    const Facts = zx.facade.DerefOne(@FieldType(NativeBindings, "facts"));
    const Source = zx.facade.DerefOne(@FieldType(Facts, "members"));
    const native = frame.export_functions.items;
    const forwarded = frame.signature_members.items;
    const readable = @import("function_import.zig").Readable.borrowRows(native);
    const named_view = readable.view(zx.facade.DerefOne(@FieldType(Source, "named")));
    const source: Source = .{ .named = ptrOrVal(@FieldType(Source, "named"), &named_view), .fallback = null };
    const Exports = zx.facade.DerefOne(@FieldType(Input, "exports"));
    const TypesPair = zx.facade.DerefOne(@FieldType(Exports, "types"));
    const ConstantsPair = zx.facade.DerefOne(@FieldType(Exports, "constants"));
    const TypeRows = zx.facade.DerefOne(@FieldType(TypesPair, "own"));
    const Constants = zx.facade.DerefOne(@FieldType(ConstantsPair, "own"));
    const ConstantRows = @import("../analysis/constants/input.zig").Rows;
    const own_exports = ir.Export.borrowNames(signature.exports);
    const fwd_exports = ir.Export.borrowNames(frame.export_aliases.items);
    const own_constants = ConstantRows.borrow(signature.constant_exports);
    const fwd_constants = ConstantRows.borrow(frame.export_constants.items);
    const decl_view: zx.facade.DerefOne(@FieldType(Input, "declaration")) = .{ .input_type = @backingInt(signature.ports.input_type), .output_type = @backingInt(signature.ports.output_type), .has_store = signature.has_store };
    const kinds_view = kinds(zx.facade.DerefOne(@FieldType(Input, "kinds")));
    const own_exp_view = ir.Export.viewNames(TypeRows, &own_exports);
    const fwd_exp_view = ir.Export.viewNames(TypeRows, &fwd_exports);
    const types_pair: TypesPair = .{ .own = ptrOrVal(@FieldType(TypesPair, "own"), &own_exp_view), .forwarded = ptrOrVal(@FieldType(TypesPair, "forwarded"), &fwd_exp_view) };
    const own_const_view = own_constants.view(Constants);
    const fwd_const_view = fwd_constants.view(Constants);
    const consts_pair: ConstantsPair = .{ .own = ptrOrVal(@FieldType(ConstantsPair, "own"), &own_const_view), .forwarded = ptrOrVal(@FieldType(ConstantsPair, "forwarded"), &fwd_const_view) };

    const exports_view: Exports = .{
        .types = ptrOrVal(@FieldType(Exports, "types"), &types_pair),
        .constants = ptrOrVal(@FieldType(Exports, "constants"), &consts_pair),
        .members = null,
    };

    const fwd_names = zx.memory.borrowTextColumn("name", forwarded);
    const fwd_kinds = zx.memory.borrowReadColumn(Member.Kind, "kind", forwarded);
    const fwd_inputs = zx.memory.borrowNestedColumn(ir.TypeId, &.{ "ports", "input_type" }, forwarded);
    const fwd_outputs = zx.memory.borrowNestedColumn(ir.TypeId, &.{ "ports", "output_type" }, forwarded);
    const fwd_stores = zx.memory.borrowReadColumn(bool, "has_store", forwarded);
    const fwd_sources = zx.memory.borrowTextColumn("source", forwarded);
    const Forwarded = zx.facade.DerefOne(@FieldType(Input, "forwarded"));

    const forwarded_view: Forwarded = .{
        .names = zx.columns.pointer(@FieldType(Forwarded, "names"), &fwd_names),
        .count = forwarded.len,
        .kinds = zx.columns.pointer(@FieldType(Forwarded, "kinds"), &fwd_kinds),
        .inputs = zx.columns.pointer(@FieldType(Forwarded, "inputs"), &fwd_inputs),
        .outputs = zx.columns.pointer(@FieldType(Forwarded, "outputs"), &fwd_outputs),
        .stores = zx.columns.pointer(@FieldType(Forwarded, "stores"), &fwd_stores),
        .sources = zx.columns.pointer(@FieldType(Forwarded, "sources"), &fwd_sources),
        .callable = @backingInt(Member.Kind.callable),
        .deferred = @backingInt(Member.Kind.deferred),
        .intrinsic = @backingInt(Member.Kind.intrinsic),
    };

    const native_names = zx.memory.borrowTextColumn("name", native);
    const facts_view = try bindingFacts(Facts, project.bindingAllocator(), &source, project.functions.stores.items);

    const native_bindings_view: NativeBindings = .{
        .names = zx.columns.pointer(@FieldType(NativeBindings, "names"), &native_names),
        .facts = ptrOrVal(@FieldType(NativeBindings, "facts"), &facts_view),
        .count = native.len,
    };

    const input: Input = .{
        .declaration = ptrOrVal(@FieldType(Input, "declaration"), &decl_view),
        .declared = !signature.type_only,
        .kinds = ptrOrVal(@FieldType(Input, "kinds"), &kinds_view),
        .exports = ptrOrVal(@FieldType(Input, "exports"), &exports_view),
        .forwarded = ptrOrVal(@FieldType(Input, "forwarded"), &forwarded_view),
        .native_bindings = ptrOrVal(@FieldType(Input, "native_bindings"), &native_bindings_view),
    };

    const allocator = project.allocator;
    const result = rule.executeCanonical(allocator, input) catch |err| return @import("project.zig").executionError(err);

    if (result.duplicate) |issue| return project.reporter.fail(.name, .{ .start = 0, .end = 0 }, issue);
    if (result.invalid) return project.reporter.fail(.module, .{ .start = 0, .end = 0 }, "a default re-export requires a callable source");

    const declarations = try @import("artifact/surface.zig").Owned.materialize(allocator, result.exports.?);
    const members = try allocator.alloc(Member, result.members.len);

    for (members, result.members) |*slot, row| slot.* = .{ .name = row.name, .kind = @fromBackingInt(row.kind), .ports = .{ .input_type = @fromBackingInt(row.input_type), .output_type = @fromBackingInt(row.output_type) }, .source = row.source, .has_store = row.has_store };

    signature.* = .{ .members = members, .exports = declarations.types, .constant_exports = declarations.constants, .ports = .{ .input_type = @fromBackingInt(result.input_type), .output_type = @fromBackingInt(result.output_type) }, .has_store = result.has_store, .type_only = result.type_only, .has_deferred_source = result.deferred != null, .deferred_source = result.deferred orelse "" };
}

pub const Project = struct {
    const Origins = @import("nominal_origins.zig");
    pub const Ports = SignaturePorts;
    pub const missing_entry: zx.Diagnostic = .{ .code = .module, .span = .{ .start = 0, .end = 0 }, .message = "signature entry module is missing" };

    pub fn runGenerated(state: *@import("project.zig").Project, entries: Entries, registered: bool, modules: []Module) std.mem.Allocator.Error!?zx.Diagnostic {
        const rule = zx.facade.Operation(@import("generated_execution_frontend_facade"), "ProjectSignaturesBatch", "project_signatures_batch");
        const Walk = @import("project/load/host.zig").Walk;
        var arena = std.heap.ArenaAllocator.init(state.scratch());

        defer arena.deinit();

        var buffer: [512]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());
        const index = state.options.source_index.?;
        const IndexView = zx.facade.DerefOne(@FieldType(rule.ValueInput, "index"));
        const Buckets = zx.facade.DerefOne(@FieldType(IndexView, "buckets"));
        const buckets_view: Buckets = .{ .values = index.buckets };
        const index_view: IndexView = .{ .keys = index.keys, .buckets = ptrOrVal(@FieldType(IndexView, "buckets"), &buckets_view), .capacity = index.buckets.len };

        const loaded = rule.executeCanonical(scratch.allocator(), .{
            .states = std.mem.sliceAsBytes(state.load_states),
            .units = state.units.len,
            .rows = if (entries == .rows) entries.rows else null,
            .paths = if (entries == .paths) entries.paths else &.{},
            .root = if (entries == .paths and !registered) state.options.root_dir else null,
            .index = ptrOrVal(@FieldType(rule.ValueInput, "index"), &index_view),
        }) catch |err| return if (err == error.OutOfMemory or err == error.Overflow or err == error.IntegerOverflow) error.OutOfMemory else unreachable;

        if (!loaded.complete) return missing_entry;

        for (loaded.items, modules) |source, *module| {
            const row: usize = @intCast(source);

            Walk.run(state, row, .signature) catch |err| return switch (@as(anyerror, err)) {
                error.OutOfMemory, error.Overflow, error.IntegerOverflow => error.OutOfMemory,
                error.InvalidSource => diagnostic(state),
                else => unreachable,
            };

            module.* = Module.fromUnit(&state.units[row], row);
        }

        return null;
    }

    pub fn diagnostic(state: *const @import("project.zig").Project) zx.Diagnostic {
        var issue = state.reporter.diagnostic.?;
        issue.source_index = state.current_source;

        return issue;
    }

    pub const Entries = union(enum) { paths: []const []const u8, rows: []const u64 };

    pub const Module = struct {
        path: []const u8,
        source_row: usize,
        signature: @import("source_signature.zig").Result,
        type_imports: []const zx.ir.Export,
        function_imports: []const @import("function_import.zig"),
        constant_imports: []const zx.ir.Constant = &.{},
        reexport_functions: []const @import("function_import.zig") = &.{},
        pub fn fromUnit(unit: *const @import("project.zig").Unit, row: usize) Module {
            return .{ .path = unit.path, .source_row = row, .signature = unit.signature.?, .type_imports = unit.signature_aliases, .function_imports = unit.signature_imports, .reexport_functions = unit.signature_reexports, .constant_imports = unit.signature_constant_imports };
        }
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
    const generated = zx.facade.Operation(@import("generated_frontend_modules_facade"), "SourceSignature", "source_signature");
    const borrow = @import("zx").columns;
    const interface = @import("../analysis/analyzer/host/root.zig").Published;
    const Input = generated.ValueInput;
    const Request = zx.facade.DerefOne(@typeInfo(@FieldType(Input, "request")).optional.child);
    const Declarations = zx.facade.DerefOne(@FieldType(Request, "declarations"));

    pub fn analyze(types: *Types, source: []const u8, syntax: anytype, constants: []const zx.ir.Constant) zx.Error!Result {
        var arena = zx.Arena.init(types.scratch orelse types.allocator);

        defer arena.deinit();

        const allocator = arena.allocator();
        const type_base = zx.ir.TypeTable.borrow(zx.facade.DerefOne(@FieldType(Declarations, "type_base")), types.items.view());
        const index = types.construction_index.view(zx.facade.DerefOne(@typeInfo(@FieldType(Declarations, "base_index")).optional.child));
        const nominal_base = Origins.Table.borrow(zx.facade.DerefOne(@FieldType(Declarations, "nominal_base")), if (types.shared) |shared| shared.origins.items.view() else .{});
        const origin: Origins.Origin = if (types.shared) |shared| shared.origin else .{ .source = "" };

        const nominal_origin: zx.facade.DerefOne(@FieldType(Declarations, "nominal_origin")) = .{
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
        const alias_view = @import("../analysis/types/resolve.zig").Batch.viewAliasRows(zx.facade.DerefOne(@FieldType(Declarations, "aliases")), &aliases);
        const constant_rows = @import("../analysis/constants/input.zig").Rows.borrow(constants);

        const decl_view: Declarations = .{
            .bytes = source,
            .syntax = borrow.pointer(@FieldType(Declarations, "syntax"), if (comptime @typeInfo(@TypeOf(syntax)) == .pointer) syntax else &syntax),
            .native = null,
            .type_base = ptrOrVal(@FieldType(Declarations, "type_base"), &type_base),
            .base_index = ptrOrVal(@typeInfo(@FieldType(Declarations, "base_index")).optional.child, &index),
            .aliases = ptrOrVal(@FieldType(Declarations, "aliases"), &alias_view),
            .nominal_base = ptrOrVal(@FieldType(Declarations, "nominal_base"), &nominal_base),
            .nominal_origin = ptrOrVal(@FieldType(Declarations, "nominal_origin"), &nominal_origin),
            .shared = types.shared != null,
        };

        const const_view = constant_rows.view(zx.facade.DerefOne(@FieldType(Request, "constant_rows")));

        const req_view: Request = .{
            .declarations = ptrOrVal(@FieldType(Request, "declarations"), &decl_view),
            .constant_rows = ptrOrVal(@FieldType(Request, "constant_rows"), &const_view),
        };

        const analyzed = generated.executeCanonical(allocator, .{
            .request = ptrOrVal(@typeInfo(@FieldType(Input, "request")).optional.child, &req_view),
            .surface = null,
        }) catch |err| switch (err) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => return types.reporter.fail(.contract, .{ .start = 0, .end = 0 }, try std.fmt.allocPrint(types.allocator, "internal compiler error: generated signature analysis failed with {s}", .{@errorName(err)})),
        };

        const output = analyzed.analysis.?;

        if (output.diagnostic.message.len != 0) return types.reporter.fail(std.meta.stringToEnum(@FieldType(zx.Diagnostic, "code"), output.diagnostic.code) orelse unreachable, .{ .start = @intCast(output.diagnostic.start), .end = @intCast(output.diagnostic.end) }, try types.allocator.dupe(u8, output.diagnostic.message));

        var unshared: Origins.Storage = .{};
        const origins = if (types.shared) |shared| &shared.origins.items else &unshared;

        try @import("../analysis/semantic/merging/commit.zig").append(types.allocator, &types.items, origins, deref(output.type_delta), deref(output.nominal_delta));
        if (analyzed.index_update) |update| try types.construction_index.apply(types.index_allocator orelse types.allocator, update.refreshed, update.rows);

        const published = generated.executeCanonical(types.allocator, .{ .request = null, .surface = output.surface }) catch |err| return if (err == error.OutOfMemory or err == error.IntegerOverflow or err == error.Overflow) error.OutOfMemory else unreachable;

        return .{
            .ports = .{ .input_type = @fromBackingInt(output.input_type), .output_type = @fromBackingInt(output.output_type) },
            .exports = try interface.exportRows(types.allocator, published.surface.?.exports),
            .constant_exports = try interface.constantRows(types.allocator, published.surface.?.constants),
            .type_only = output.type_only,
            .has_store = output.has_store,
        };
    }
};
