const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
const zx = @import("zx");
const AppState = @import("../app_state.zig");
const Store = @import("../store.zig");
const target = @import("../call/target.zig");
const Graph = @import("../project/source_graph/model.zig");
const Signatures = @import("../project/signatures.zig").SignatureIndex;
const Contract = @import("../module.zig").Contract;

pub const Data = struct { definitions: []Store.Definition, context: frontend.Context };
pub const Value = union(enum) { data: Data, diagnostic: target.Diagnostic };

pub fn loadSignaturesWithStates(
    allocator: std.mem.Allocator,
    backing: std.mem.Allocator,
    sources: []const rx.ModuleSource,
    app_states: []const frontend.project.Source,
    context: frontend.Context,
    edges: []const []const Graph.Edge,
    signatures: Signatures,
    functions: zx.ir.FunctionTable,
    project_options: frontend.project.Options,
    compiled_units: ?*const frontend.project.compiled.imports.Snapshot,
) rx.HostError!Value {
    const total = sources.len + app_states.len;

    if (total == 0) return .{ .data = .{ .definitions = &.{}, .context = context } };

    var data: Data = .{ .definitions = try allocator.alloc(Store.Definition, total), .context = context };
    var values = std.heap.ArenaAllocator.init(backing);

    defer values.deinit();

    if (sources.len != 0) {
        return .{ .diagnostic = (try Store.failure(allocator, sources[0].path, sources[0].node.location, "module", ".store.rx has been removed; use .state.zx with createState and <State>")).diagnostic };
    }

    for (app_states, 0..) |doc, offset| {
        const row = sources.len + offset;

        const aliases = switch (try collectAppStateAliases(values.allocator(), doc, edges[row], signatures, data.context.native_modules, project_options, compiled_units)) {
            .aliases => |items| items,
            .diagnostic => |diag| return .{ .diagnostic = diag },
        };

        const result = try AppState.analyzeIn(allocator, backing, .{
            .owner = doc.path,
            .source = doc.source,
            .types = data.context.types,
            .nominal_types = data.context.nominal_types,
            .native_modules = data.context.native_modules,
            .aliases = aliases,
            .shared = true,
        });

        if (result == .diagnostic) return .{ .diagnostic = result.diagnostic };

        data.definitions[row] = result.analyzed.definition;
        data.definitions[row].slices = result.analyzed.slices;
        data.definitions[row].selectors = result.analyzed.selectors;
        data.definitions[row].actions = result.analyzed.actions;
        data.definitions[row].contexts = result.analyzed.contexts;
        data.definitions[row].roots = result.analyzed.roots;
        data.context.types = result.analyzed.definition.types;

        if (result.analyzed.refs.len != 0) if (try resolveRefs(allocator, values.allocator(), doc.path, result.analyzed.refs, data.context.types, data.context.native_modules, functions, project_options)) |diag| return .{ .diagnostic = diag };
        if (try @import("compile_ref_init.zig").compile(allocator, backing, doc, edges[row], aliases, result.analyzed.refs, &data.context, functions)) |diag| return .{ .diagnostic = diag };

        data.definitions[row].types = data.context.types;
        data.definitions[row].refs = result.analyzed.refs;
        data.definitions[row].listeners = result.analyzed.listeners;
        _ = values.reset(.retain_capacity);
    }

    if (try @import("resolve_roots.zig").resolve(allocator, backing, data.definitions, app_states, sources.len)) |diag| return .{ .diagnostic = diag };

    return .{ .data = data };
}

fn resolveRefs(alloc: std.mem.Allocator, tmp: std.mem.Allocator, path: []const u8, refs: []AppState.StateRef, types: zx.ir.TypeTable, mods: zx.ir.NativeModuleTable, fns: zx.ir.FunctionTable, opts: frontend.project.Options) rx.HostError!?target.Diagnostic {
    const Rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxResolveRefs", "rx_resolve_refs");
    const inputs = try tmp.alloc(std.meta.Child(@FieldType(Rule.Input, "refs")), refs.len);

    for (inputs, refs) |*out, rf| out.* = .{ .owned = rf.owned, .dispose_source = rf.dispose_source, .dispose_export = rf.dispose_export, .value_type = if (rf.value_type) |v| @backingInt(v) else null };

    var ext: std.ArrayList(std.meta.Child(@FieldType(Rule.Input, "ext_fns"))) = .empty;

    for (0..fns.count()) |i| if (fns.readExternal(i)) |e| try ext.append(tmp, .{
        .fn_idx = @intCast(i), .module_idx = @backingInt(e.module), .export_name = e.export_name,
        .single_member = if (e.member.len == 1) e.member[0] else null, .input_type = fns.input_types[i], .output_type = fns.output_types[i],
    });

    const natives = try tmp.alloc(std.meta.Child(@FieldType(Rule.Input, "natives")), mods.specifiers.len);
    const global = [_][]const frontend.project.NativeInterface{ opts.native_interfaces, opts.internal_modules };

    for (natives, mods.specifiers, mods.identities, mods.type_ids) |*out, spec, id, ids| {
        const source = search: for (0..global.len + opts.package_scopes.len) |i| {
            const list = if (i < global.len) global[i] else opts.package_scopes[i - global.len].native_interfaces;

            for (list) |ni| if (std.mem.eql(u8, ni.specifier, spec) or std.mem.eql(u8, ni.key(), id orelse spec)) break :search ni.source;
        } else null;

        out.* = .{ .specifier = spec, .identity = id, .type_ids = ids, .source = source };
    }

    const res = Rule.executeCanonical(tmp, .{
        .refs = inputs, .ext_fns = ext.items, .natives = natives, .type_kinds = types.kinds, .type_second = types.second, .type_labels = types.labels,
        .native_ref_kind = @backingInt(zx.ir.TypeTable.Rows.Kind.native_reference), .void_type_id = @backingInt(zx.ir.Scalar.void),
    }) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else error.InternalOverflow;

    if (!res.ok) return .{ .path = path, .location = refs[res.error_ref_idx].location, .code = "contract", .message = try alloc.dupe(u8, res.error_message) };

    for (refs, res.resolved) |*rf, r| {
        rf.value_type = @fromBackingInt(r.value_type);
        rf.dispose_fn_id = if (r.dispose_fn_id) |d| @fromBackingInt(d) else null;
        rf.sync = r.sync;
    }

    return null;
}

fn findCompiledExports(alloc: std.mem.Allocator, opts: *const frontend.project.Options, units: ?*const frontend.project.compiled.imports.Snapshot, ct: frontend.project.compiled.Target) ?[]const zx.ir.Export {
    const map = units orelse return null;
    const lib_idx = frontend.project.compiled.imports.resolve(alloc, opts, ct) catch return null;
    const unit = map.getPtr(lib_idx) orelse return null;

    return unit.exports[unit.names.find(unit.exports, ct.name) orelse return null].types;
}

fn collectAppStateAliases(allocator: std.mem.Allocator, doc: frontend.project.Source, source_edges: []const Graph.Edge, signatures: Signatures, native_modules: zx.ir.NativeModuleTable, project_options: frontend.project.Options, compiled_units: ?*const frontend.project.compiled.imports.Snapshot) rx.HostError!union(enum) { aliases: []const zx.ir.Export, diagnostic: target.Diagnostic } {
    const Rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxCollectAppStateAliases", "rx_collect_app_state_aliases");
    const edges = try allocator.alloc(std.meta.Child(@FieldType(Rule.Input, "edges")), source_edges.len);
    const natives = try allocator.alloc(std.meta.Child(@FieldType(Rule.Input, "native_modules")), native_modules.count());
    var modules = try std.ArrayList(std.meta.Child(@FieldType(Rule.Input, "signature_modules"))).initCapacity(allocator, signatures.modules.len);

    for (signatures.modules) |mod| modules.appendAssumeCapacity(.{ .source_row = mod.source_row, .exports = zx.columns.view(@TypeOf(modules.items[0].exports), zx.ir.Export.borrowNames(mod.signature.exports)) });

    for (edges, source_edges, 0..) |*out, edge, edge_idx| {
        var compiled_row: ?u64 = null;

        if (edge.target == .compiled) if (findCompiledExports(allocator, &project_options, compiled_units, edge.target.compiled)) |exp_types| {
            const synth_row: u64 = (@as(u64, 1) << 62) + edge_idx;

            try modules.append(allocator, .{ .source_row = synth_row, .exports = zx.columns.view(@TypeOf(modules.items[0].exports), zx.ir.Export.borrowNames(exp_types)) });

            compiled_row = synth_row;
        };

        out.* = .{
            .offset = edge.location.offset,
            .native_specifier = if (edge.target == .native) edge.target.native else null,
            .source_row = if (edge.target == .source) edge.target.source else compiled_row,
        };
    }

    for (natives, native_modules.specifiers, native_modules.type_names, native_modules.type_ids) |*out, spec, names, ids| {
        out.* = .{ .specifier = spec, .type_names = names, .type_ids = ids };
    }

    const result = Rule.executeCanonical(allocator, .{
        .source = doc.source,
        .edges = edges,
        .native_modules = natives,
        .signature_modules = modules.items,
    }) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else error.InternalOverflow;

    if (result.diagnostic) |diag| return .{ .diagnostic = .{
        .path = doc.path,
        .location = rx.sourceLocation(doc.source, @intCast(diag.start)),
        .code = diag.code,
        .message = diag.message,
    } };

    const aliases = try allocator.alloc(zx.ir.Export, result.aliases.len);

    for (aliases, result.aliases) |*out, alias| {
        out.* = .{ .name = alias.name, .type_id = @fromBackingInt(alias.type_id) };
    }

    return .{ .aliases = aliases };
}

pub fn publish(allocator: std.mem.Allocator, definitions: []Store.Definition, contract: *const Contract, retained: bool) std.mem.Allocator.Error![]Store.Definition {
    const has_local = contract.local_refs.len != 0 or contract.local_states.len != 0;

    if (definitions.len == 0 and !has_local) return definitions;

    const total = definitions.len + @intFromBool(has_local);
    const published = try allocator.alloc(Store.Definition, total);

    @memcpy(published[0..definitions.len], definitions);

    if (has_local) {
        published[definitions.len] = .{ .source_path = "$lref", .name = "$lref", .version = 1, .types = contract.types, .objects = @constCast(contract.local_states), .refs = contract.local_refs };
    }

    for (published) |*definition| {
        const objects = if (retained or contract.local_states.len != 0) try allocator.dupe(Store.Object, definition.objects) else definition.objects;
        const refs = if (retained or contract.local_refs.len != 0) try allocator.dupe(@import("../app_state.zig").StateRef, definition.refs) else @constCast(definition.refs);

        definition.types = contract.types;
        definition.objects = objects;
        definition.refs = refs;

        for (objects) |*object| {
            object.initial.types = contract.types;
            object.initial.native_modules = contract.native_modules;
        }

        for (refs) |*rf| {
            if (rf.init_program) |*p| {
                p.types = contract.types;
                p.native_modules = contract.native_modules;
                p.functions = contract.program.functions;
            }

            if (rf.scoped_init_program) |*p| {
                p.types = contract.types;
                p.native_modules = contract.native_modules;
                p.functions = contract.program.functions;
            }

            if (rf.dispose_program) |*p| {
                p.types = contract.types;
                p.native_modules = contract.native_modules;
                p.functions = contract.program.functions;
            }
        }
    }

    return published;
}
