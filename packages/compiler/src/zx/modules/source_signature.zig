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
    return Generated.analyze(types, input.source, input.output, constants);
}

pub fn publish(project: *@import("project.zig").Project, frame: *const @import("project.zig").LoadFrame, signature: *Result, type_table: *const ir.TypeStorage) zx.Error!void {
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

    try publishSourceCapabilitiesAndHooks(project, frame, signature, type_table);
}

fn findBindingByName(items: []const @import("project.zig").FunctionImport, name: []const u8) ?@import("project.zig").FunctionImport {
    for (items) |item| {
        if (std.mem.eql(u8, item.name, name)) return item;
    }

    return null;
}

fn findMemberByName(items: []const Member, name: []const u8) ?Member {
    for (items) |item| {
        if (std.mem.eql(u8, item.name, name)) return item;
    }

    return null;
}

fn findExportTypeByName(items: []const ir.Export, name: []const u8) ?ir.TypeId {
    for (items) |item| {
        if (std.mem.eql(u8, item.name, name)) return item.type_id;
    }

    return null;
}

fn toSpan(raw: anytype) zx.Span {
    return .{ .start = @intCast(raw.start), .end = @intCast(raw.end) };
}

fn publishSourceCapabilitiesAndHooks(project: *@import("project.zig").Project, frame: *const @import("project.zig").LoadFrame, signature: *Result, type_table: *const ir.TypeStorage) zx.Error!void {
    return switch (frame.parsed.result.*) {
        .native => |r| publishSourceCapabilitiesAndHooksParsed(project, frame, signature, type_table, r.value.parsed.source, r.value.parsed.output),
        .indexed => |*r| publishSourceCapabilitiesAndHooksParsed(project, frame, signature, type_table, r.source, r.output),
    };
}

fn publishSourceCapabilitiesAndHooksParsed(project: *@import("project.zig").Project, frame: *const @import("project.zig").LoadFrame, signature: *Result, type_table: *const ir.TypeStorage, source: []const u8, output: anytype) zx.Error!void {
    var has_any = false;

    for (output.declarations) |decl| {
        if (decl.capability or decl.hook) {
            has_any = true;

            break;
        }
    }

    if (!has_any) return;

    const allocator = project.allocator;
    var members: std.ArrayList(Member) = .empty;

    try members.appendSlice(allocator, signature.members);

    for (output.declarations) |decl| {
        if (decl.capability) {
            const cap_name = source[@intCast(decl.name.start)..@intCast(decl.name.end)];
            var seen: std.ArrayList([]const u8) = .empty;

            defer seen.deinit(project.scratch());

            const pair_count: usize = @intCast(decl.count);
            const first: usize = @intCast(decl.first);

            for (0..pair_count) |i| {
                const mem_span = output.members[first + 2 * i];
                const tgt_span = output.members[first + 2 * i + 1];
                const mem_name = source[@intCast(mem_span.start)..@intCast(mem_span.end)];
                const tgt_name = source[@intCast(tgt_span.start)..@intCast(tgt_span.end)];

                for (seen.items) |prev| {
                    if (std.mem.eql(u8, prev, mem_name)) {
                        return project.reporter.fail(.name, toSpan(mem_span), "duplicate capability member");
                    }
                }

                try seen.append(project.scratch(), mem_name);

                const ports: Ports = if (findBindingByName(frame.imports.items, tgt_name)) |imp| blk: {
                    if (imp.intrinsic != null) return project.reporter.fail(.capability, toSpan(tgt_span), "capability member cannot reference an intrinsic");

                    break :blk .{
                        .input_type = imp.input_type orelse return project.reporter.fail(.capability, toSpan(tgt_span), "capability member must reference a concrete function"),
                        .output_type = imp.output_type orelse return project.reporter.fail(.capability, toSpan(tgt_span), "capability member must reference a concrete function"),
                    };
                } else if (findMemberByName(frame.signature_imports.items, tgt_name)) |mem| blk: {
                    if (mem.kind != .callable) return project.reporter.fail(.capability, toSpan(tgt_span), "capability member must reference a concrete function");

                    break :blk mem.ports;
                } else if (findMemberByName(frame.signature_members.items, tgt_name)) |mem| blk: {
                    if (mem.kind != .callable) return project.reporter.fail(.capability, toSpan(tgt_span), "capability member must reference a concrete function");

                    break :blk mem.ports;
                } else if (findBindingByName(frame.export_functions.items, tgt_name)) |imp| blk: {
                    if (imp.intrinsic != null) return project.reporter.fail(.capability, toSpan(tgt_span), "capability member cannot reference an intrinsic");

                    break :blk .{
                        .input_type = imp.input_type orelse return project.reporter.fail(.capability, toSpan(tgt_span), "capability member must reference a concrete function"),
                        .output_type = imp.output_type orelse return project.reporter.fail(.capability, toSpan(tgt_span), "capability member must reference a concrete function"),
                    };
                } else return project.reporter.fail(.capability, toSpan(tgt_span), "capability member target function is missing");

                const tag = try std.fmt.allocPrint(allocator, "__zx_cap_{s}__{s}", .{ cap_name, mem_name });

                try members.append(allocator, .{
                    .name = tag,
                    .kind = .callable,
                    .ports = ports,
                    .has_store = false,
                });
            }
        } else if (decl.hook) {
            const hook_name = source[@intCast(decl.name.start)..@intCast(decl.name.end)];

            if (!std.mem.startsWith(u8, hook_name, "use") or hook_name.len <= 3) {
                return project.reporter.fail(.contract, toSpan(decl.name), "export hook name must start with 'use'");
            }

            const ret_node = output.types.nodes[@intCast(decl.value)];

            if (ret_node.kind != .Named) {
                return project.reporter.fail(.contract, toSpan(decl.name), "export hook must return a capability type");
            }

            const ret_name = source[@intCast(ret_node.name.start)..@intCast(ret_node.name.end)];

            const cap_type_id = findExportTypeByName(signature.exports, ret_name) orelse
                findExportTypeByName(frame.aliases.items, ret_name) orelse

                return project.reporter.fail(.contract, toSpan(decl.name), "export hook must return a capability type");

            const tv = type_table.view().get(cap_type_id);

            if (tv != .enumeration or tv.enumeration.members.len != 1 or !std.mem.eql(u8, tv.enumeration.members[0], "capability")) {
                return project.reporter.fail(.contract, toSpan(decl.name), "export hook must return a capability type");
            }

            try members.append(allocator, .{
                .name = try allocator.dupe(u8, hook_name),
                .kind = .intrinsic,
                .ports = .{ .input_type = Types.scalarId(.void), .output_type = cap_type_id },
                .has_store = false,
            });
        }
    }

    signature.members = members.items;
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

        const members: []const Member = if (output.members.len == 0) &.{} else blk: {
            const list = try types.allocator.alloc(Member, output.members.len);

            for (list, output.members) |*slot, row| {
                slot.* = .{
                    .name = try types.allocator.dupe(u8, row.name),
                    .kind = .callable,
                    .ports = .{
                        .input_type = @fromBackingInt(row.input_type),
                        .output_type = @fromBackingInt(row.output_type),
                    },
                };
            }

            break :blk list;
        };

        const empty_surface = output.surface.export_names.len == 0 and (output.surface.constant_scope == null or output.surface.constant_scope.?.names.len <= output.surface.constant_first);

        if (empty_surface) {
            return .{
                .ports = .{ .input_type = @fromBackingInt(output.input_type), .output_type = @fromBackingInt(output.output_type) },
                .exports = &.{},
                .constant_exports = &.{},
                .members = members,
                .type_only = output.type_only,
                .has_store = output.has_store,
            };
        }

        const published = generated.executeCanonical(types.allocator, .{ .request = null, .surface = output.surface }) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else if (err == error.IntegerOverflow or err == error.Overflow or err == error.TableFull) error.InternalOverflow else unreachable;

        return .{
            .ports = .{ .input_type = @fromBackingInt(output.input_type), .output_type = @fromBackingInt(output.output_type) },
            .exports = try interface.exportRows(types.allocator, published.surface.?.exports),
            .constant_exports = try interface.constantRows(types.allocator, published.surface.?.constants),
            .members = members,
            .type_only = output.type_only,
            .has_store = output.has_store,
        };
    }
};
