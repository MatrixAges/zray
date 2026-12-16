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

pub fn loadSignatures(allocator: std.mem.Allocator, sources: []const rx.ModuleSource, context: frontend.Context, edges: []const []const Graph.Edge, signatures: Signatures) rx.HostError!Value {
    return loadSignaturesWithStates(allocator, allocator, sources, &.{}, context, edges, signatures, .{}, .{ .entry = "" });
}

pub fn loadSignaturesIn(allocator: std.mem.Allocator, backing: std.mem.Allocator, sources: []const rx.ModuleSource, context: frontend.Context, edges: []const []const Graph.Edge, signatures: Signatures) rx.HostError!Value {
    return loadSignaturesWithStates(allocator, backing, sources, &.{}, context, edges, signatures, .{}, .{ .entry = "" });
}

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
) rx.HostError!Value {
    const total = sources.len + app_states.len;

    if (total == 0) return .{ .data = .{ .definitions = &.{}, .context = context } };

    var data: Data = .{ .definitions = try allocator.alloc(Store.Definition, total), .context = context };
    var values = std.heap.ArenaAllocator.init(backing);

    defer values.deinit();

    var issue: ?target.Diagnostic = null;

    if (sources.len != 0) {
        return .{ .diagnostic = (try Store.failure(allocator, sources[0].path, sources[0].node.location, "module", ".store.rx has been removed; use .state.zx with createState and <State>")).diagnostic };
    }

    for (app_states, 0..) |doc, offset| {
        const row = sources.len + offset;

        const aliases = collectAppStateAliases(values.allocator(), doc, edges[row], signatures, data.context.native_modules, &issue) catch |err| switch (err) {
            error.OutOfMemory, error.InternalOverflow => return @errorCast(err),
            error.InvalidFlow => return .{ .diagnostic = issue.? },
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
        .refs = inputs, .ext_fns = ext.items, .natives = natives, .type_kinds = types.kinds, .type_first = types.first, .type_labels = types.labels,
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

fn findSignatureExports(signatures: Signatures, source_row: usize) ?[]const zx.ir.Export {
    for (signatures.modules) |mod| {
        if (mod.source_row == source_row) return mod.signature.exports;
    }

    return null;
}

fn collectAppStateAliases(
    allocator: std.mem.Allocator,
    doc: frontend.project.Source,
    source_edges: []const Graph.Edge,
    signatures: Signatures,
    native_modules: zx.ir.NativeModuleTable,
    issue: *?target.Diagnostic,
) (rx.HostError || error{InvalidFlow})![]const zx.ir.Export {
    const imports_rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxScanAppStateImports", "rx_scan_app_state_imports");

    const scanned = imports_rule.executeCanonical(allocator, doc.source) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Overflow, error.IntegerOverflow, error.TableFull => return error.InternalOverflow,
        else => unreachable,
    };

    if (scanned.diagnostic) |diag| {
        issue.* = .{
            .path = doc.path,
            .location = rx.sourceLocation(doc.source, @intCast(diag.start)),
            .code = diag.code,
            .message = diag.message,
        };

        return error.InvalidFlow;
    }

    var aliases: std.ArrayList(zx.ir.Export) = .empty;

    for (scanned.imports) |imp| {
        if (imp.kind != .TypeOnly and imp.kind != .Enumeration) continue;

        var target_edge: ?Graph.Edge = null;

        for (source_edges) |edge| {
            if (edge.location.offset == imp.span.start) {
                target_edge = edge;

                break;
            }
        }

        const edge = target_edge orelse continue;

        if (edge.target == .native) {
            for (native_modules.specifiers, native_modules.type_names, native_modules.type_ids) |spec, t_names, t_ids| {
                if (!std.mem.eql(u8, spec, edge.target.native)) continue;

                for (0..@intCast(imp.count)) |i| {
                    const slot: usize = @intCast(imp.first + i);
                    const src_name = doc.source[@intCast(scanned.sources[slot].start)..@intCast(scanned.sources[slot].end)];
                    const dst_name = doc.source[@intCast(scanned.names[slot].start)..@intCast(scanned.names[slot].end)];

                    for (t_names, t_ids) |t_name, tid| {
                        if (std.mem.eql(u8, t_name, src_name)) {
                            try aliases.append(allocator, .{ .name = dst_name, .type_id = @fromBackingInt(tid) });

                            break;
                        }
                    }
                }

                break;
            }

            continue;
        }

        if (edge.target != .source) continue;

        const exports = findSignatureExports(signatures, edge.target.source) orelse continue;

        for (0..@intCast(imp.count)) |i| {
            const slot: usize = @intCast(imp.first + i);
            const src_span = scanned.sources[slot];
            const dst_span = scanned.names[slot];
            const src_name = doc.source[@intCast(src_span.start)..@intCast(src_span.end)];
            const dst_name = doc.source[@intCast(dst_span.start)..@intCast(dst_span.end)];

            for (exports) |exp| {
                if (std.mem.eql(u8, exp.name, src_name)) {
                    try aliases.append(allocator, .{ .name = dst_name, .type_id = exp.type_id });

                    break;
                }
            }
        }
    }

    return aliases.items;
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

            if (rf.dispose_program) |*p| {
                p.types = contract.types;
                p.native_modules = contract.native_modules;
                p.functions = contract.program.functions;
            }
        }
    }

    return published;
}
