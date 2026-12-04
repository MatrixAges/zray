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

pub fn resolveParsed(types: *Types, input: anytype, constants: []const ir.Constant) zx.Error!Result {
    return Generated.analyze(types, input.source, input.output, constants);
}

pub fn publish(project: *@import("project.zig").Project, frame: *const @import("project.zig").LoadFrame, signature: *Result) zx.Error!void {
    const rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "ProjectFinishSignature", "project_finish_signature");
    const Facts = std.meta.Child(@FieldType(std.meta.Child(@FieldType(std.meta.Child(rule.Input), "native_bindings")), "facts"));
    const Source = std.meta.Child(@FieldType(Facts, "members"));
    const native = frame.export_functions.items;
    const forwarded = frame.signature_members.items;
    const readable = @import("function_import.zig").Readable.borrowRows(native);
    const source: Source = .{ .named = &readable.view(std.meta.Child(@FieldType(Source, "named"))), .fallback = null };
    var arena = std.heap.ArenaAllocator.init(project.scratch());

    defer arena.deinit();

    const input: std.meta.Child(rule.Input) = .{
        .declaration = &.{ .input_type = @backingInt(signature.ports.input_type), .output_type = @backingInt(signature.ports.output_type), .has_store = signature.has_store },
        .declared = !signature.type_only,
        .kinds = &kinds(std.meta.Child(@FieldType(std.meta.Child(rule.Input), "kinds"))),
        .names = &.{ .types = @ptrCast(&zx.memory.borrowTextColumn("name", signature.exports)), .type_aliases = @ptrCast(&zx.memory.borrowTextColumn("name", frame.export_aliases.items)), .constants = @ptrCast(&zx.memory.borrowTextColumn("name", signature.constant_exports)), .constant_aliases = @ptrCast(&zx.memory.borrowTextColumn("name", frame.export_constants.items)) },
        .forwarded = &.{
            .names = @ptrCast(&zx.memory.borrowTextColumn("name", forwarded)),
            .count = forwarded.len,
            .kinds = @ptrCast(&zx.memory.borrowReadColumn(Member.Kind, "kind", forwarded)),
            .inputs = @ptrCast(&zx.memory.borrowNestedColumn(ir.TypeId, &.{ "ports", "input_type" }, forwarded)),
            .outputs = @ptrCast(&zx.memory.borrowNestedColumn(ir.TypeId, &.{ "ports", "output_type" }, forwarded)),
            .stores = @ptrCast(&zx.memory.borrowReadColumn(bool, "has_store", forwarded)),
            .sources = @ptrCast(&zx.memory.borrowTextColumn("source", forwarded)),
            .callable = @backingInt(Member.Kind.callable),
            .deferred = @backingInt(Member.Kind.deferred),
            .intrinsic = @backingInt(Member.Kind.intrinsic),
        },
        .native_bindings = &.{ .names = @ptrCast(&zx.memory.borrowTextColumn("name", native)), .facts = &bindingFacts(Facts, &source, project.functions.stores.items), .count = native.len },
    };

    const result = rule.executeIn(arena.allocator(), &input) catch |err| return @import("project.zig").executionError(err);

    if (result.duplicate) |issue| return project.reporter.fail(.name, .{ .start = 0, .end = 0 }, try project.allocator.dupe(u8, issue));
    if (result.invalid) return project.reporter.fail(.module, .{ .start = 0, .end = 0 }, "a default re-export requires a callable source");

    const surface = @import("artifact/surface.zig");
    const ConstantRows = @import("../analysis/constants/input.zig").Rows;
    const merge = zx.facade.Operation(@import("generated_frontend_modules_facade"), "ProjectExportMerge", "project_export_merge");
    const MergeInput = std.meta.Child(merge.Input);
    const TypesPair = std.meta.Child(@FieldType(MergeInput, "types"));
    const ConstantsPair = std.meta.Child(@FieldType(MergeInput, "constants"));
    const Exports = std.meta.Child(@FieldType(TypesPair, "own"));
    const Constants = std.meta.Child(@FieldType(ConstantsPair, "own"));
    const own_exports = ir.Export.borrowNames(signature.exports);
    const fwd_exports = ir.Export.borrowNames(frame.export_aliases.items);
    const own_constants = ConstantRows.borrow(signature.constant_exports);
    const fwd_constants = ConstantRows.borrow(frame.export_constants.items);

    const merged = merge.executeIn(project.allocator, &.{
        .types = &.{ .own = &ir.Export.viewNames(Exports, &own_exports), .forwarded = &ir.Export.viewNames(Exports, &fwd_exports) },
        .constants = &.{ .own = &own_constants.view(Constants), .forwarded = &fwd_constants.view(Constants) },
        .members = null,
    }) catch |err| return switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
        else => unreachable,
    };

    signature.exports = try surface.Owned.takeTypes(project.allocator, merged.types);
    signature.constant_exports = try surface.Owned.takeConstants(project.allocator, merged.constants);

    const own: usize = @intFromBool(result.declared != null);
    const members = try project.allocator.alloc(Member, own + forwarded.len + result.native_members.len);

    if (result.declared) |member| members[0] = publishedMember(member);

    @memcpy(members[own..][0..forwarded.len], forwarded);

    for (members[own + forwarded.len ..], result.native_members) |*slot, member| slot.* = publishedMember(member);

    signature.* = .{ .members = members, .exports = signature.exports, .constant_exports = signature.constant_exports, .ports = .{ .input_type = @fromBackingInt(result.input_type), .output_type = @fromBackingInt(result.output_type) }, .has_store = result.has_store, .type_only = result.type_only, .has_deferred_source = result.deferred != null, .deferred_source = result.deferred orelse "" };
}

fn publishedMember(row: anytype) Member {
    return .{ .name = row.name, .kind = @fromBackingInt(row.kind), .ports = .{ .input_type = @fromBackingInt(row.input_type), .output_type = @fromBackingInt(row.output_type) }, .has_store = row.has_store };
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

        const input: std.meta.Child(rule.Input) = .{
            .states = std.mem.sliceAsBytes(state.load_states),
            .units = state.units.len,
            .rows = if (entries == .rows) entries.rows else null,
            .paths = if (entries == .paths) entries.paths else &.{},
            .root = if (entries == .paths and !registered) state.options.root_dir else null,
            .index = &.{ .keys = index.keys, .buckets = @ptrCast(&index.buckets), .capacity = index.buckets.len },
        };

        const loaded = rule.executeIn(scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
            else => unreachable,
        };

        if (!loaded.complete) return missing_entry;

        for (loaded.items, modules) |source, *module| {
            const row: usize = @intCast(source);

            Walk.run(state, row, .signature) catch |err| switch (@as(anyerror, err)) {
                error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
                error.InvalidSource => return diagnostic(state),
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
        pub fn fromUnit(unit: *const @import("project.zig").Unit, row: usize) Module {
            return .{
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
    const Input = std.meta.Child(generated.Input);
    const Request = std.meta.Child(@typeInfo(@FieldType(Input, "request")).optional.child);
    const Declarations = std.meta.Child(@FieldType(Request, "declarations"));

    pub fn analyze(types: *Types, source: []const u8, syntax: anytype, constants: []const zx.ir.Constant) zx.Error!Result {
        var arena = zx.Arena.init(types.scratch orelse types.allocator);

        defer arena.deinit();

        return run(types, &arena, source, borrow.pointer(@FieldType(Declarations, "syntax"), syntax), constants);
    }
    fn run(types: *Types, arena: *zx.Arena, source: []const u8, syntax: @FieldType(Declarations, "syntax"), constants: []const zx.ir.Constant) zx.Error!Result {
        const allocator = arena.allocator();
        const type_base = zx.ir.TypeTable.borrow(std.meta.Child(@FieldType(Declarations, "type_base")), types.items.view());
        const index = try types.refreshIndex();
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
            .native = null,
            .type_base = &type_base,
            .base_index = borrow.view(@FieldType(Declarations, "base_index"), if (index) |*view| view else null),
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

        const published = generated.executeIn(types.allocator, &.{ .request = null, .surface = output.surface }) catch |err| switch (err) {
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
