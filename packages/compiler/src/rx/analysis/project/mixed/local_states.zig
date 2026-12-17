const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
const zx = @import("zx");
const State = @import("state.zig");
const Store = @import("../../store.zig");
const Zx = @import("zx.zig");
const Preparation = @import("ahead.zig").Preparation;
const init_rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxCheckLocalInit", "rx_check_local_init");
const ExprKind = std.meta.Elem(@FieldType(zx.ir.ExpressionTable, "kinds"));
const StmtKind = std.meta.Elem(@FieldType(zx.ir.ControlTable, "statement_kinds"));

const lru_rule = zx.facade.Operation(
    @import("generated_rx_analysis_facade"),
    "RxBuildLocalStateIr",
    "rx_build_local_state_ir",
);

pub const SynthImport = struct {
    alias: []const u8,
    id: zx.ir.FunctionId,
    input_type: zx.ir.TypeId,
    output_type: zx.ir.TypeId,
};

pub const Output = struct {
    objects: []const Store.Object = &.{},
    synths: []const SynthImport = &.{},
};

const ProbeTypes = struct {
    val_type: zx.ir.TypeId,
    key_type: ?zx.ir.TypeId = null,
    dep_types: []const zx.ir.TypeId = &.{},
};

pub fn compile(
    temp: std.mem.Allocator,
    state: *State,
    path: []const u8,
    prepared: Zx.Prepared,
    lowered_parsed: *const frontend.ModuleResult,
    lowered_src: []const u8,
    type_aliases: []const zx.ir.Export,
    f_bindings: []const frontend.project.FunctionImport,
    partial_stores: @FieldType(frontend.Context, "stores"),
    specs: anytype,
    local_probe_body: ?u64,
) State.Error!Output {
    if (specs.len == 0) return .{};

    var aliases, var funcs = .{ std.ArrayList(zx.ir.Export).empty, std.ArrayList(frontend.project.FunctionImport).empty };

    for ([_][]const zx.ir.Export{ prepared.signature.type_imports, prepared.signature.signature.exports }) |list| for (list) |a| {
        if (!std.mem.eql(u8, a.name, "Input") and !std.mem.eql(u8, a.name, "Output")) try aliases.append(temp, a);
    };

    const consts = try std.mem.concat(temp, zx.ir.Constant, &.{ prepared.signature.constant_imports, prepared.signature.signature.constant_exports });

    for (f_bindings) |b| if (!std.mem.startsWith(u8, b.name, "__zx_")) try funcs.append(temp, b);

    const probed = try probeLocalTypes(temp, state, prepared, lowered_parsed, lowered_src, type_aliases, funcs.items, partial_stores, specs, local_probe_body.?);
    const objs = try temp.alloc(Store.Object, specs.len);
    var synths: std.ArrayList(SynthImport) = .empty;

    for (specs, probed, objs) |spec, pt, *dst| {
        const loc = zx.source.locate(prepared.source, @intCast(spec.offset));
        const rloc: rx.ast.Location = .{ .offset = @intCast(spec.offset), .line = loc.line, .column = loc.column };

        if (pt.val_type == frontend.types.scalarId(.void) or try checkType(temp, state.types.items.view(), pt.val_type, .disallowed_value)) {
            return state.reject(rloc, "contract", "Local state cannot store void, ref, or capability values");
        }

        const identity = try std.fmt.allocPrint(state.allocator, "$store.$hooks/{s}:{d}", .{ path, spec.slot });

        if (!spec.is_keyed) {
            var req: lru_rule.ValueInput = .{
                .op = .MemoInitial,
                .input_type = @backingInt(frontend.types.scalarId(.void)),
                .entry_type = 0,
                .slice_type = 0,
                .key_type = 0,
                .value_type = 0,
                .map_type = 0,
                .order_type = 0,
                .map_op_ret_type = 0,
                .push_order_ret_type = 0,
                .filter_loop_type = 0,
                .capacity = 0,
                .wrap = null,
            };

            if (spec.is_memo) {
                const fc = pt.dep_types.len + 1;
                const fnames = try temp.alloc([]const u8, fc);
                const ftids = try temp.alloc(u32, fc);

                for (pt.dep_types, 0..) |dt, di| {
                    fnames[di], ftids[di] = .{ try std.fmt.allocPrint(temp, "d{d}", .{di}), @backingInt(dt) };
                }

                fnames[fc - 1], ftids[fc - 1] = .{ "value", @backingInt(pt.val_type) };

                const entry_type = try internObject(state, temp, fnames, ftids);
                const opt_entry = try internOneChild(state, .{ .optional = entry_type }, .optional, @backingInt(entry_type), 0);
                const slice_type = try internObject(state, temp, &.{"entry"}, &.{@backingInt(opt_entry)});
                req.entry_type = @backingInt(opt_entry);
                req.slice_type = @backingInt(slice_type);
            } else {
                const pure_init = try compilePureInit(temp, state, path, spec.init_source, pt.val_type, aliases.items, consts, funcs.items, rloc);
                const wrap_type = try internObject(state, temp, &.{"value"}, &.{@backingInt(pt.val_type)});
                const Wrap = zx.facade.DerefOptionalField(lru_rule.ValueInput, "wrap");

                req.op = .WrapValue;
                req.input_type = @backingInt(pure_init.input_type);

                req.wrap = .{
                    .symbols = zx.columns.view(@FieldType(Wrap, "symbols"), pure_init.symbols),
                    .expressions = zx.columns.view(@FieldType(Wrap, "expressions"), pure_init.expressions),
                    .control = zx.columns.pointer(@FieldType(Wrap, "control"), pure_init.body.control),
                    .root = @backingInt(pure_init.body.root.?),
                    .wrapper_type = @backingInt(wrap_type),
                };
            }

            const init_prog = try buildLocalProgram(state, temp, path, req, rloc);
            dst.* = .{ .name = try std.fmt.allocPrint(state.allocator, "__lstate_{d}", .{spec.slot}), .identity = identity, .initial = init_prog };

            try state.local_states.append(state.allocator, dst.*);

            continue;
        }

        const key_type = pt.key_type.?;

        if (!try checkType(temp, state.types.items.view(), key_type, .map_key)) {
            return state.reject(rloc, "contract", "Local state key must be a scalar, string, or enum type");
        }

        const entry_type = try internObject(state, temp, &.{"v"}, &.{@backingInt(pt.val_type)});
        const opt_entry = try internOneChild(state, .{ .optional = entry_type }, .optional, @backingInt(entry_type), 0);
        const map_type = try internMap(state, key_type, entry_type);
        const order_type = try internOneChild(state, .{ .list = key_type }, .list, @backingInt(key_type), 0);
        const slice_type = try internObject(state, temp, &.{ "entries", "order" }, &.{ @backingInt(map_type), @backingInt(order_type) });
        const map_ret = try internTuple(state, temp, &.{ @backingInt(map_type), @backingInt(opt_entry) });
        const push_ret = try internTuple(state, temp, &.{ @backingInt(order_type), @backingInt(frontend.types.scalarId(.void)) });
        const loop_type = try internObject(state, temp, &.{ "out", "pos" }, &.{ @backingInt(order_type), @backingInt(frontend.types.scalarId(.u64)) });
        const upsert_in = try internTuple(state, temp, &.{ @backingInt(slice_type), @backingInt(key_type), @backingInt(pt.val_type) });
        const touch_in = try internTuple(state, temp, &.{ @backingInt(slice_type), @backingInt(key_type) });

        const base_req: lru_rule.ValueInput = .{
            .op = .Initial,
            .key_type = @backingInt(key_type),
            .value_type = @backingInt(pt.val_type),
            .entry_type = @backingInt(entry_type),
            .map_type = @backingInt(map_type),
            .order_type = @backingInt(order_type),
            .slice_type = @backingInt(slice_type),
            .map_op_ret_type = @backingInt(map_ret),
            .push_order_ret_type = @backingInt(push_ret),
            .filter_loop_type = @backingInt(loop_type),
            .input_type = @backingInt(frontend.types.scalarId(.void)),
            .capacity = spec.capacity,
            .wrap = null,
        };

        const init_prog = try buildLocalProgram(state, temp, path, base_req, rloc);

        dst.* = .{ .name = try std.fmt.allocPrint(state.allocator, "__lstate_{d}", .{spec.slot}), .identity = identity, .initial = init_prog };

        try state.local_states.append(state.allocator, dst.*);

        if (spec.has_write) {
            var up_req = base_req;
            up_req.op = .Upsert;
            up_req.input_type = @backingInt(upsert_in);
            const up_prog = try buildLocalProgram(state, temp, path, up_req, rloc);

            try synths.append(temp, try registerLruFn(state, try std.fmt.allocPrint(temp, "__zx_lru_upsert_{d}", .{spec.slot}), path, up_prog));

            var tc_req = base_req;
            tc_req.op = .Touch;
            tc_req.input_type = @backingInt(touch_in);
            const tc_prog = try buildLocalProgram(state, temp, path, tc_req, rloc);

            try synths.append(temp, try registerLruFn(state, try std.fmt.allocPrint(temp, "__zx_lru_touch_{d}", .{spec.slot}), path, tc_prog));
        }
    }

    return .{ .objects = objs, .synths = try synths.toOwnedSlice(temp) };
}

fn probeLocalTypes(
    temp: std.mem.Allocator,
    state: *State,
    prepared: Zx.Prepared,
    lowered_parsed: *const frontend.ModuleResult,
    lowered_src: []const u8,
    type_aliases: []const zx.ir.Export,
    f_bindings: []const frontend.project.FunctionImport,
    partial_stores: @FieldType(frontend.Context, "stores"),
    specs: anytype,
    local_probe_body: u64,
) State.Error![]ProbeTypes {
    var probe_parsed = lowered_parsed.*;
    probe_parsed.indexed.output.body = local_probe_body;
    const orig_imps = probe_parsed.indexed.output.imports;
    const kept_imps = try temp.alloc(@TypeOf(orig_imps[0]), orig_imps.len);
    var i_n: usize = 0;

    for (orig_imps) |imp| {
        const is_synth = if (imp.count == 1) blk: {
            const sp = probe_parsed.indexed.output.import_names[imp.first];

            break :blk std.mem.startsWith(u8, lowered_src[@intCast(sp.start)..@intCast(sp.end)], "__zx_");
        } else false;

        if (!is_synth) {
            kept_imps[i_n], i_n = .{ imp, i_n + 1 };
        }
    }

    probe_parsed.indexed.output.imports = kept_imps[0..i_n];
    const orig_nodes = probe_parsed.indexed.output.types.nodes;
    const patched_nodes = try temp.dupe(@TypeOf(orig_nodes[0]), orig_nodes);
    const probe_src = try std.mem.concat(temp, u8, &.{ lowered_src, "void" });

    for (probe_parsed.indexed.output.declarations) |d| {
        if (!d.enumeration and std.mem.eql(u8, lowered_src[@intCast(d.name.start)..@intCast(d.name.end)], "Output")) {
            patched_nodes[@intCast(d.value)] = .{
                .kind = .Named,
                .name = .{ .start = @intCast(lowered_src.len), .end = @intCast(lowered_src.len + 4) },
                .child = 0,
                .head = 0,
                .count = 0,
            };
        }
    }

    probe_parsed.indexed.source = probe_src;
    probe_parsed.indexed.output.types.nodes = patched_nodes;

    var p = try frontend.analyzeResolvedIn(temp, &probe_parsed, .{ .types = state.types.items.view(), .nominal_types = state.types.origins.items.view(), .native_modules = state.native_modules.view(), .stores = partial_stores, .base_index = &state.types.base_index }, .{ .aliases = type_aliases, .constant_imports = prepared.signature.constant_imports, .imports = f_bindings, .functions = state.functions.view(), .verified_functions = state.verifiedFunctions(), .store_initializers = state.initializers.items, .generator_modules = if (prepared.bindings.generator_imports.len != 0) state.generator_modules.items else &.{}, .generator_imports = prepared.bindings.generator_imports });

    if (p.value == .diagnostic and std.mem.eql(u8, p.value.diagnostic.message, "unused private function") and probe_parsed.indexed.output.private_functions.len != 0) {
        probe_parsed.indexed.output.private_functions = &.{};
        p = try frontend.analyzeResolvedIn(temp, &probe_parsed, .{ .types = state.types.items.view(), .nominal_types = state.types.origins.items.view(), .native_modules = state.native_modules.view(), .stores = partial_stores, .base_index = &state.types.base_index }, .{ .aliases = type_aliases, .constant_imports = prepared.signature.constant_imports, .imports = f_bindings, .functions = state.functions.view(), .verified_functions = state.verifiedFunctions(), .store_initializers = state.initializers.items, .generator_modules = if (prepared.bindings.generator_imports.len != 0) state.generator_modules.items else &.{}, .generator_imports = prepared.bindings.generator_imports });
    }

    if (p.value == .diagnostic) {
        var d = p.value.diagnostic;

        if (d.span.start >= prepared.source.len) d.span = .{ .start = 0, .end = 0 };

        return Zx.diagnostic(state, prepared.source, d);
    }

    const prev_types = state.types.items.count();
    const map = state.types.appendAnalyzed(temp, temp, p.value.ir.types, p.nominal_types, prev_types) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else state.fail(.{ .offset = 0, .line = 1, .column = 1 }, "failed to merge local state types");

    if (state.types.items.count() > prev_types) state.types.base_index.invalidate();

    const out = try temp.alloc(ProbeTypes, specs.len);
    const view = state.types.items.view();
    var memo: ?@FieldType(init_rule.Input, "CheckMemo") = null;

    for (specs, out) |spec, *dst| {
        const loc = zx.source.locate(prepared.source, @intCast(spec.offset));
        const rloc: rx.ast.Location = .{ .offset = @intCast(spec.offset), .line = loc.line, .column = loc.column };
        const vn = try std.fmt.allocPrint(temp, "__ls_val_{d}", .{spec.slot});
        const vt = findSymType(p.value.ir.symbols.names, p.value.ir.symbols.types, vn, map).?;
        var kt: ?zx.ir.TypeId = null;
        var dts: []zx.ir.TypeId = &.{};

        if (spec.is_memo) {
            if (memo == null) memo = try memoRequest(temp, p.value.ir);

            memo.?.target_name = vn;

            const res = init_rule.executeCanonical(temp, .{ .CheckMemo = memo.? }) catch |err| return Preparation.mapFacadeError(err);

            if (res.Flag) return state.reject(rloc, "contract", "useMemo factory must be pure and cannot call capabilities");

            if (!spec.is_keyed and spec.dep_count > 0) {
                dts = try temp.alloc(zx.ir.TypeId, @intCast(spec.dep_count));

                for (0..@intCast(spec.dep_count)) |di| {
                    const dn = try std.fmt.allocPrint(temp, "__ls_dep_{d}_{d}", .{ spec.slot, di });
                    const dt = findSymType(p.value.ir.symbols.names, p.value.ir.symbols.types, dn, map).?;

                    if (!try checkType(temp, view, dt, .comparable_dep)) {
                        return state.reject(rloc, "contract", "useMemo inferred dependency must have a comparable type (scalar, string, enum, or optional), or pass { key, capacity }");
                    }

                    dts[di] = dt;
                }
            }
        }

        if (spec.is_keyed) {
            const kn = try std.fmt.allocPrint(temp, "__ls_key_{d}", .{spec.slot});
            kt = findSymType(p.value.ir.symbols.names, p.value.ir.symbols.types, kn, map);
        }

        dst.* = .{ .val_type = vt, .key_type = kt, .dep_types = dts };
    }

    return out;
}

fn callEdges(temp: std.mem.Allocator, fns: zx.ir.FunctionTable) !struct { starts: []u32, counts: []u32, ids: []u32 } {
    const starts, const counts = .{ try temp.alloc(u32, fns.count()), try temp.alloc(u32, fns.count()) };
    var ids: std.ArrayList(u32) = .empty;

    for (fns.expressions, starts, counts) |exprs, *start, *count| {
        start.* = @intCast(ids.items.len);

        for (exprs.kinds, exprs.lhs) |kind, lhs| if (kind == .Call) try ids.append(temp, exprs.extra[lhs]);

        count.* = @intCast(ids.items.len - start.*);
    }

    return .{ .starts = starts, .counts = counts, .ids = ids.items };
}

fn memoRequest(temp: std.mem.Allocator, prog: zx.ir.Program) !@FieldType(init_rule.Input, "CheckMemo") {
    const fns, const exprs, const ctrl, const root = .{ prog.functions, prog.expressions, prog.body.control, prog.body.block() };
    const edges = try callEdges(temp, fns);
    const flags = try temp.alloc(bool, fns.count());

    for (flags, fns.stores, fns.contracts) |*flag, stores, contracts| flag.* = stores.count() != 0 or contracts.kinds.len != 0;

    return .{
        .target_name = "", .root_first = @intCast(root.first), .root_count = @intCast(root.len),
        .stmt_kinds = std.mem.sliceAsBytes(ctrl.statement_kinds), .stmt_payloads = ctrl.statement_payloads,
        .destructure_values = ctrl.destructure_values, .evaluations = ctrl.evaluations, .constant_values = ctrl.constant_values,
        .constant_symbols = ctrl.constant_symbols, .symbol_names = prog.symbols.names,
        .destructure_tag = @intFromEnum(StmtKind.Destructure), .evaluate_tag = @intFromEnum(StmtKind.Evaluate), .constant_tag = @intFromEnum(StmtKind.Constant),
        .store_get_tag = @intFromEnum(ExprKind.StoreGet), .call_tag = @intFromEnum(ExprKind.Call),
        .expr_kinds = std.mem.sliceAsBytes(exprs.kinds), .expr_lhs = exprs.lhs, .expr_extra = exprs.extra,
        .fn_callee_starts = edges.starts, .fn_callee_counts = edges.counts, .fn_callee_ids = edges.ids,
        .fn_has_stores_or_contracts = flags, .fn_externals = fns.externals, .ext_io = fns.external.io, .ext_proc = fns.external.process,
    };
}

pub fn initRequest(state: *State, prog: zx.ir.Program, edges: anytype, check_ref: bool) @FieldType(init_rule.Input, "CheckInit") {
    const fns, const exprs, const tid = .{ state.functions.view(), prog.expressions, @backingInt(prog.output_type) };

    return .{
        .check_ref_kind = check_ref, .output_type = tid, .output_kind = state.types.items.kinds.items[tid],
        .has_stores_or_contracts = prog.stores.count() != 0 or prog.contracts.kinds.len != 0,
        .expr_kinds = std.mem.sliceAsBytes(exprs.kinds), .expr_lhs = exprs.lhs, .expr_extra = exprs.extra, .call_tag = @intFromEnum(ExprKind.Call),
        .fn_callee_starts = edges.starts, .fn_callee_counts = edges.counts, .fn_callee_ids = edges.ids,
        .fn_externals = fns.externals, .ext_io = fns.external.io, .ext_proc = fns.external.process,
    };
}

fn checkType(temp: std.mem.Allocator, view: zx.ir.TypeTable, tid: zx.ir.TypeId, mode: enum(u8) { disallowed_value, map_key, comparable_dep }) State.Error!bool {
    const res = init_rule.executeCanonical(temp, .{ .CheckType = .{
        .mode = @intFromEnum(mode),
        .type_id = @backingInt(tid),
        .kinds = view.kinds,
        .first = view.first,
        .second = view.second,
        .children = view.children,
        .field_types = view.field_types,
        .member_names = view.names,
    } }) catch |err| return Preparation.mapFacadeError(err);

    return res.Flag;
}

fn findSymType(names: []const []const u8, types: []const u32, target: []const u8, map: []const zx.ir.TypeId) ?zx.ir.TypeId {
    for (names, types) |nm, tid| if (std.mem.eql(u8, nm, target)) return map[tid];

    return null;
}

fn compilePureInit(temp: std.mem.Allocator, state: *State, path: []const u8, init_source: []const u8, expected: zx.ir.TypeId, aliases: []const zx.ir.Export, consts: []const zx.ir.Constant, funcs: []const frontend.project.FunctionImport, rloc: rx.ast.Location) State.Error!zx.ir.Program {
    var parsed = try frontend.parseExpressionInput(temp, init_source, path);

    defer parsed.deinit();

    if (parsed.diagnostic() != null) return state.reject(rloc, "contract", "Local state initializer must be pure");

    const p = try frontend.expressions.compileInput(state.allocator, &parsed, .{ .types = state.types.items.view(), .borrow_types = true, .type_storage = &state.types.items, .type_allocator = state.allocator, .native_modules = state.native_modules.view(), .borrow_native_modules = true, .aliases = aliases, .constants = consts, .function_imports = funcs, .functions = state.functions.view(), .expected = expected, .scratch_backing = temp }, false);

    if (p.value == .diagnostic) return state.reject(rloc, "contract", "Local state initializer must be pure");

    const prog = p.value.ir;
    const edges = try callEdges(temp, state.functions.view());
    const res = init_rule.executeCanonical(temp, .{ .CheckInit = initRequest(state, prog, edges, false) }) catch |err| return Preparation.mapFacadeError(err);

    if (!res.Flag) return state.reject(rloc, "contract", "Local state initializer must be pure");

    return prog;
}

fn buildLocalProgram(state: *State, temp: std.mem.Allocator, path: []const u8, req: lru_rule.ValueInput, rloc: rx.ast.Location) State.Error!zx.ir.Program {
    const res = lru_rule.executeCanonical(state.allocator, req) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Overflow, error.IntegerOverflow, error.TableFull => return error.InternalOverflow,
        else => unreachable,
    };

    const ctrl_ptr = try state.allocator.create(zx.ir.ControlTable);

    ctrl_ptr.* = zx.columns.view(zx.ir.ControlTable, res.control);

    var prog: zx.ir.Program = .{
        .file_name = path,
        .types = state.types.items.view(),
        .functions = .{},
        .native_modules = state.native_modules.view(),
        .input_type = @fromBackingInt(req.input_type),
        .output_type = @fromBackingInt(res.output_type),
        .symbols = zx.columns.view(zx.ir.SymbolTable, res.symbols),
        .expressions = zx.columns.view(zx.ir.ExpressionTable, res.expressions),
        .body = .{ .control = ctrl_ptr, .root = @fromBackingInt(res.root) },
    };

    try validateLocalProg(temp, state, &prog, rloc);

    return prog;
}

fn validateLocalProg(temp: std.mem.Allocator, state: *State, prog: *zx.ir.Program, rloc: rx.ast.Location) State.Error!void {
    var rep: zx.Reporter = .{};

    prog.output_ownership = frontend.analyzeOwnership(temp, prog.*, &rep) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else state.reject(rloc, "ownership", rep.diagnostic.?.message);

    if (try frontend.validateIr(temp, prog.*)) |issue| return state.reject(rloc, @tagName(issue.code), issue.message);
}

fn registerLruFn(state: *State, alias: []const u8, path: []const u8, prog: zx.ir.Program) State.Error!SynthImport {
    const fn_slot = state.functions.count();
    var func = frontend.functionFromProgram(prog);

    func.file_name = try std.fmt.allocPrint(state.allocator, "{s}::{s}_{d}", .{ path, alias, fn_slot });

    try state.functions.append(state.allocator, func);

    return .{ .alias = alias, .id = @fromBackingInt(@as(u32, @intCast(fn_slot))), .input_type = prog.input_type, .output_type = prog.output_type };
}

fn internObject(state: *State, temp: std.mem.Allocator, names: []const []const u8, tids: []const u32) rx.HostError!zx.ir.TypeId {
    var rep: zx.Reporter = .{};
    var th: frontend.types = .{ .allocator = state.allocator, .scratch = temp, .reporter = &rep, .declarations = &.{}, .items = state.types.items };

    const id = th.object(.{ .names = @constCast(names), .types = @constCast(tids) }) catch |err| {
        state.types.items = th.items;

        return if (err == error.OutOfMemory) error.OutOfMemory else error.InternalOverflow;
    };

    state.types.items = th.items;

    state.types.base_index.invalidate();

    return id;
}

fn internTuple(state: *State, temp: std.mem.Allocator, children: []const u32) rx.HostError!zx.ir.TypeId {
    var rep: zx.Reporter = .{};
    var th: frontend.types = .{ .allocator = state.allocator, .scratch = temp, .reporter = &rep, .declarations = &.{}, .items = state.types.items };
    const tids: []const zx.ir.TypeId = @ptrCast(children);

    const id = th.tuple(tids) catch |err| {
        state.types.items = th.items;

        return if (err == error.OutOfMemory) error.OutOfMemory else error.InternalOverflow;
    };

    state.types.items = th.items;

    state.types.base_index.invalidate();

    return id;
}

fn internMap(state: *State, k: zx.ir.TypeId, v: zx.ir.TypeId) std.mem.Allocator.Error!zx.ir.TypeId {
    return internOneChild(state, .{ .map = .{ .key = k, .value = v } }, .map, @backingInt(k), @backingInt(v));
}

fn internOneChild(state: *State, val: zx.ir.TypeTable.Rows.Value, kind: zx.ir.TypeTable.Rows.Kind, first: u32, second: u32) std.mem.Allocator.Error!zx.ir.TypeId {
    const view = state.types.items.view();
    const k_int: u8 = @backingInt(kind);

    for (view.kinds, view.first, view.second, 0..) |tk, tf, ts, i| {
        if (tk == k_int and tf == first and ts == second) return @fromBackingInt(@as(u32, @intCast(i)));
    }

    const idx = state.types.items.count();

    state.types.items.append(state.allocator, val) catch return error.OutOfMemory;
    state.types.base_index.invalidate();

    return @fromBackingInt(@as(u32, @intCast(idx)));
}
