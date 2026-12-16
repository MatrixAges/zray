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

pub fn bindingFacts(comptime Facts: type, source: @FieldType(Facts, "members"), stores: []const ir.StoreTable) Facts {
    return .{
        .members = source,
        .stores = zx.columns.slice(@FieldType(Facts, "stores"), stores),
        .void_type = @backingInt(Types.scalarId(.void)),
    };
}

pub fn resolveParsed(types: *Types, input: anytype, constants: []const ir.Constant) zx.Error!Result {
    var syntax = input.output;
    var result = try Generated.analyze(types, input.source, syntax, constants);
    const ret = syntax.generator_return_type orelse return result;

    if (result.type_only or syntax.generator) return result;

    const node = syntax.types.nodes[ret];
    const count = @max(node.count, 1);

    if (count > 3) return types.reporter.fail(.type_mismatch, .{ .start = 0, .end = 0 }, "Cursor requires 1 to 3 type arguments");

    const alloc = types.allocator;
    const unit = Types.scalarId(.void);
    var args = [_]ir.TypeId{ result.ports.output_type, unit, unit };

    if (count > 1) {
        const scratch = types.scratch orelse alloc;
        const nodes = try scratch.dupe(std.meta.Elem(@TypeOf(syntax.types.nodes)), syntax.types.nodes);

        defer scratch.free(nodes);

        syntax.types.nodes = nodes;
        nodes[ret].count = 1;

        for (1..count) |i| {
            nodes[ret].head = node.head + i;
            args[i] = (try Generated.analyze(types, input.source, syntax, constants)).ports.output_type;
        }
    }

    const label = try std.fmt.allocPrint(alloc, "$Cursor#$m_{x}", .{input.file_name});
    const cursor = try appendType(types, .{ .tagged_union = .{ .name = label, .variants = .{ .names = &.{"Done"}, .types = &.{@backingInt(unit)}, .len = 1 } } });
    const step = try internStep(types, count, args);
    const output = try types.tuple(&.{ cursor, step });
    const reply = args[2] != unit;
    const members = try alloc.alloc(Member, if (reply) 2 else 1);

    result.ports.output_type = cursor;

    if (reply) {
        const init = try appendType(types, .{ .tagged_union = .{ .name = try std.mem.concat(alloc, u8, &.{ label, "#init" }), .variants = .{ .names = &.{"Init"}, .types = &.{@backingInt(unit)}, .len = 1 } } });

        result.ports.output_type = init;
        members[0] = .{ .name = "start", .kind = .callable, .ports = .{ .input_type = init, .output_type = output } };
    }

    members[members.len - 1] = .{ .name = "next", .kind = .callable, .ports = .{ .input_type = if (reply) try types.tuple(&.{ cursor, args[2] }) else cursor, .output_type = output } };
    result.members = members;

    return result;
}

fn internStep(types: *Types, count: usize, args: [3]ir.TypeId) zx.Error!ir.TypeId {
    const view = types.items.view();

    for (0..types.items.count()) |i| {
        const matches = switch (view.at(i)) {
            .optional => |child| count == 1 and child == args[0],
            .tagged_union => |tu| count > 1 and
                std.mem.eql(u8, tu.name, "$CursorStep") and tu.variants.len == 2 and
                std.mem.eql(u8, tu.variants.names[0], "Yielded") and
                std.mem.eql(u8, tu.variants.names[1], "Done") and

                tu.variants.types[0] == @backingInt(args[0]) and
                tu.variants.types[1] == @backingInt(args[1]),
            else => false,
        };

        if (matches) return @fromBackingInt(@as(u32, @intCast(i)));
    }

    if (count == 1) return appendType(types, .{ .optional = args[0] });

    return appendType(types, .{ .tagged_union = .{
        .name = "$CursorStep",
        .variants = .{
            .names = &.{ "Yielded", "Done" },
            .types = &.{ @backingInt(args[0]), @backingInt(args[1]) },
            .len = 2,
        },
    } });
}

fn appendType(types: *Types, value: ir.TypeValue) zx.Error!ir.TypeId {
    const id: u32 = @intCast(types.items.count());

    try types.items.append(types.allocator, value);

    types.construction_index.invalidate();

    return @fromBackingInt(id);
}

pub fn publish(project: *@import("project.zig").Project, frame: *const @import("project.zig").LoadFrame, signature: *Result) zx.Error!void {
    const rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "ProjectFinishSignature", "project_finish_signature");
    const Input = rule.ValueInput;
    const NativeBindings = @FieldType(Input, "native_bindings");
    const Facts = @FieldType(NativeBindings, "facts");
    const Source = @FieldType(Facts, "members");
    const native = frame.export_functions.items;
    const forwarded = frame.signature_members.items;
    const readable = @import("function_import.zig").Readable.borrowRows(native);
    const named_view = readable.view(@FieldType(Source, "named"));
    const source: Source = .{ .named = named_view, .fallback = null };
    const Exports = @FieldType(Input, "exports");
    const TypesPair = @FieldType(Exports, "types");
    const ConstantsPair = @FieldType(Exports, "constants");
    const TypeRows = @FieldType(TypesPair, "own");
    const Constants = @FieldType(ConstantsPair, "own");
    const ConstantRows = @import("../analysis/constants/input.zig").Rows;
    const own_exports = ir.Export.borrowNames(signature.exports);
    const fwd_exports = ir.Export.borrowNames(frame.export_aliases.items);
    const own_constants = ConstantRows.borrow(signature.constant_exports);
    const fwd_constants = ConstantRows.borrow(frame.export_constants.items);
    const decl_view: @FieldType(Input, "declaration") = .{ .input_type = @backingInt(signature.ports.input_type), .output_type = @backingInt(signature.ports.output_type), .has_store = signature.has_store };
    const kinds_view = kinds(@FieldType(Input, "kinds"));
    const own_exp_view = ir.Export.viewNames(TypeRows, &own_exports);
    const fwd_exp_view = ir.Export.viewNames(TypeRows, &fwd_exports);
    const types_pair: TypesPair = .{ .own = own_exp_view, .forwarded = fwd_exp_view };
    const own_const_view = own_constants.view(Constants);
    const fwd_const_view = fwd_constants.view(Constants);
    const consts_pair: ConstantsPair = .{ .own = own_const_view, .forwarded = fwd_const_view };

    const exports_view: Exports = .{
        .types = types_pair,
        .constants = consts_pair,
        .members = null,
    };

    const fwd_names = zx.memory.borrowTextColumn("name", forwarded);
    const fwd_kinds = zx.memory.borrowReadColumn(Member.Kind, "kind", forwarded);
    const fwd_inputs = zx.memory.borrowNestedColumn(ir.TypeId, &.{ "ports", "input_type" }, forwarded);
    const fwd_outputs = zx.memory.borrowNestedColumn(ir.TypeId, &.{ "ports", "output_type" }, forwarded);
    const fwd_stores = zx.memory.borrowReadColumn(bool, "has_store", forwarded);
    const fwd_sources = zx.memory.borrowTextColumn("source", forwarded);
    const Forwarded = @FieldType(Input, "forwarded");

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
    const facts_view = bindingFacts(Facts, source, project.functions.stores.items);

    const native_bindings_view: NativeBindings = .{
        .names = zx.columns.pointer(@FieldType(NativeBindings, "names"), &native_names),
        .facts = facts_view,
        .count = native.len,
    };

    const input: Input = .{
        .declaration = decl_view,
        .declared = !signature.type_only,
        .kinds = kinds_view,
        .exports = exports_view,
        .forwarded = forwarded_view,
        .native_bindings = native_bindings_view,
    };

    const allocator = project.allocator;
    const result = rule.executeCanonical(allocator, input) catch |err| return @import("project.zig").executionError(err);

    if (result.duplicate) |issue| return project.reporter.fail(.name, .{ .start = 0, .end = 0 }, issue);
    if (result.invalid) return project.reporter.fail(.module, .{ .start = 0, .end = 0 }, "a default re-export requires a callable source");

    const declarations = try @import("artifact/surface.zig").Owned.materialize(allocator, result.exports.?);
    const members = try allocator.alloc(Member, result.members.len + signature.members.len);

    @memcpy(members[result.members.len..], signature.members);

    for (members[0..result.members.len], result.members) |*slot, row| slot.* = .{ .name = row.name, .kind = @fromBackingInt(row.kind), .ports = .{ .input_type = @fromBackingInt(row.input_type), .output_type = @fromBackingInt(row.output_type) }, .source = row.source, .has_store = row.has_store };

    signature.* = .{ .members = members, .exports = declarations.types, .constant_exports = declarations.constants, .ports = .{ .input_type = @fromBackingInt(result.input_type), .output_type = @fromBackingInt(result.output_type) }, .has_store = result.has_store, .type_only = result.type_only, .has_deferred_source = result.deferred != null, .deferred_source = result.deferred orelse "" };
}

pub const Project = struct {
    pub const Cursor = @import("binding.zig").Cursor;
    const Origins = @import("nominal_origins.zig");
    pub const Ports = SignaturePorts;
    pub const missing_entry: zx.Diagnostic = .{ .code = .module, .span = .{ .start = 0, .end = 0 }, .message = "signature entry module is missing" };

    pub fn runGenerated(state: *@import("project.zig").Project, entries: Entries, registered: bool, modules: []Module) zx.HostError!?zx.Diagnostic {
        const rule = zx.facade.Operation(@import("generated_execution_frontend_facade"), "ProjectSignaturesBatch", "project_signatures_batch");
        const Walk = @import("project/load/host.zig").Walk;
        var arena = std.heap.ArenaAllocator.init(state.scratch());

        defer arena.deinit();

        var buffer: [512]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());
        const index = state.options.source_index.?;
        const IndexView = @FieldType(rule.ValueInput, "index");
        const Buckets = @FieldType(IndexView, "buckets");
        const buckets_view: Buckets = .{ .values = index.buckets };
        const index_view: IndexView = .{ .keys = index.keys, .buckets = buckets_view, .capacity = index.buckets.len };

        const loaded = rule.executeCanonical(scratch.allocator(), .{
            .states = std.mem.sliceAsBytes(state.load_states),
            .units = state.units.len,
            .rows = if (entries == .rows) entries.rows else null,
            .paths = if (entries == .paths) entries.paths else &.{},
            .root = if (entries == .paths and !registered) state.options.root_dir else null,
            .index = index_view,
        }) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else if (err == error.Overflow or err == error.IntegerOverflow or err == error.TableFull) error.InternalOverflow else unreachable;

        if (!loaded.complete) return missing_entry;

        for (loaded.items, modules) |source, *module| {
            const row: usize = @intCast(source);

            Walk.run(state, row, .signature) catch |err| return switch (@as(anyerror, err)) {
                error.OutOfMemory => error.OutOfMemory,
                error.Overflow, error.IntegerOverflow, error.TableFull, error.InternalOverflow => error.InternalOverflow,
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
    const Request = @typeInfo(@FieldType(Input, "request")).optional.child;
    const Declarations = @FieldType(Request, "declarations");

    pub fn analyze(types: *Types, source: []const u8, syntax: anytype, constants: []const zx.ir.Constant) zx.Error!Result {
        var local_arena: ?zx.Arena = if (types.work_arena == null) zx.Arena.init(types.scratch orelse types.allocator) else null;

        defer if (local_arena) |*arena| arena.deinit();

        const allocator = if (types.work_arena) |arena| arena.allocator() else local_arena.?.allocator();
        const type_base = zx.ir.TypeTable.borrow(@FieldType(Declarations, "type_base"), types.items.view());
        const index = types.construction_index.view(@typeInfo(@FieldType(Declarations, "base_index")).optional.child);
        const nominal_base = Origins.Table.borrow(@FieldType(Declarations, "nominal_base"), if (types.shared) |shared| shared.origins.items.view() else .{});
        const origin: Origins.Origin = if (types.shared) |shared| shared.origin else .{ .source = "" };

        const nominal_origin: @FieldType(Declarations, "nominal_origin") = .{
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
        const alias_view = @import("../analysis/types/resolve.zig").Batch.viewAliasRows(@FieldType(Declarations, "aliases"), &aliases);
        const constant_rows = @import("../analysis/constants/input.zig").Rows.borrow(constants);

        const decl_view: Declarations = .{
            .bytes = source,
            .syntax = borrow.pointer(@FieldType(Declarations, "syntax"), &syntax),
            .native = null,
            .type_base = type_base,
            .base_index = index,
            .aliases = alias_view,
            .nominal_base = nominal_base,
            .nominal_origin = nominal_origin,
            .shared = types.shared != null,
        };

        const const_view = constant_rows.view(@FieldType(Request, "constant_rows"));

        const req_view: Request = .{
            .declarations = decl_view,
            .constant_rows = const_view,
        };

        const analyzed = generated.executeCanonical(allocator, .{
            .request = req_view,
            .surface = null,
        }) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            error.IntegerOverflow, error.Overflow, error.TableFull => return error.InternalOverflow,
            else => return types.reporter.fail(.contract, .{ .start = 0, .end = 0 }, try std.fmt.allocPrint(types.allocator, "internal compiler error: generated signature analysis failed with {s}", .{@errorName(err)})),
        };

        const output = analyzed.analysis.?;

        if (output.diagnostic.message.len != 0) return types.reporter.fail(std.meta.stringToEnum(@FieldType(zx.Diagnostic, "code"), output.diagnostic.code) orelse unreachable, .{ .start = @intCast(output.diagnostic.start), .end = @intCast(output.diagnostic.end) }, try types.allocator.dupe(u8, output.diagnostic.message));

        if (output.type_delta.kinds.len != 0 or output.nominal_delta.ids.len != 0) {
            var unshared: Origins.Storage = .{};
            const origins = if (types.shared) |shared| &shared.origins.items else &unshared;

            try @import("../analysis/semantic/merging/commit.zig").append(types.allocator, &types.items, origins, output.type_delta, output.nominal_delta);
        }

        if (analyzed.index_update) |update| try types.construction_index.apply(types.index_allocator orelse types.allocator, update.refreshed, update.rows);

        const empty_surface = output.surface.export_names.len == 0 and (output.surface.constant_scope == null or output.surface.constant_scope.?.names.len <= output.surface.constant_first);

        if (empty_surface) {
            return .{
                .ports = .{ .input_type = @fromBackingInt(output.input_type), .output_type = @fromBackingInt(output.output_type) },
                .exports = &.{},
                .constant_exports = &.{},
                .type_only = output.type_only,
                .has_store = output.has_store,
            };
        }

        const published = generated.executeCanonical(types.allocator, .{ .request = null, .surface = output.surface }) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else if (err == error.IntegerOverflow or err == error.Overflow or err == error.TableFull) error.InternalOverflow else unreachable;

        return .{
            .ports = .{ .input_type = @fromBackingInt(output.input_type), .output_type = @fromBackingInt(output.output_type) },
            .exports = try interface.exportRows(types.allocator, published.surface.?.exports),
            .constant_exports = try interface.constantRows(types.allocator, published.surface.?.constants),
            .type_only = output.type_only,
            .has_store = output.has_store,
        };
    }
};
