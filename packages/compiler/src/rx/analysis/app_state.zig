const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
const zx = @import("zx");
const Store = @import("store.zig");
const extra_type = @import("app_state/extra_type.zig");
const target = @import("call/target.zig");

pub const Options = struct {
    aliases: []const zx.ir.Export = &.{},
    imported_alias_count: usize = 0,
    constants: []const zx.ir.Constant = &.{},
    owner: []const u8,
    source: []const u8,
    types: zx.ir.TypeTable = .{},
    nominal_types: @FieldType(frontend.AnalysisResult, "nominal_types") = .{},
    native_modules: zx.ir.NativeModuleTable = .{},
    shared: bool = false,
};

pub const SliceReducer = struct {
    name: []const u8,
    is_extra: bool,
    state_param: []const u8,
    payload_param: ?[]const u8,
    payload_type: ?zx.ir.TypeId,
    body_source: []const u8,
    program: zx.ir.Program,
    location: rx.ast.Location,
};

pub const Slice = struct {
    name: []const u8,
    export_name: ?[]const u8,
    identity: []const u8,
    state_type: zx.ir.TypeId,
    reducers: []SliceReducer,
};

pub const SliceSelector = struct {
    name: []const u8,
    slice_index: usize,
    param: []const u8,
    arg_param: ?[]const u8 = null,
    arg_type: ?zx.ir.TypeId = null,
    body_source: []const u8,
    program: zx.ir.Program,
    location: rx.ast.Location,
};

pub const SliceAction = struct {
    name: []const u8,
    action_type: []const u8,
    payload_type: ?zx.ir.TypeId,
    location: rx.ast.Location,
};

pub const Context = struct {
    name: []const u8,
    export_name: ?[]const u8,
    is_default: bool,
    identity: []const u8,
    value_type: zx.ir.TypeId,
    default_source: ?[]const u8,
    default_program: ?zx.ir.Program,
    location: rx.ast.Location,
};

pub const RootSliceRef = struct { local_name: []const u8, import_source: ?[]const u8 = null, import_export: ?[]const u8 = null, import_is_default: bool = false, location: rx.ast.Location };
pub const StateRoot = struct { name: []const u8, export_name: ?[]const u8 = null, is_default: bool, identity: []const u8, slice_refs: []const RootSliceRef = &.{}, slice_identities: [][]const u8 = &.{}, location: rx.ast.Location };
pub const StateRef = struct { name: []const u8, export_name: ?[]const u8 = null, is_default: bool, identity: []const u8, value_type: ?zx.ir.TypeId = null, owned: bool, sync: bool = false, is_atomic: bool = false, init_param: ?[]const u8 = null, init_param_type: ?zx.ir.TypeId = null, init_body_source: ?[]const u8 = null, init_is_block: bool = false, dispose_local: ?[]const u8 = null, dispose_source: ?[]const u8 = null, dispose_export: ?[]const u8 = null, dispose_fn_id: ?zx.ir.FunctionId = null, init_program: ?zx.ir.Program = null, dispose_program: ?zx.ir.Program = null, location: rx.ast.Location };
pub const ListenerTargetKind = enum(u8) { slice_action = 0, action_ref = 1, event_name = 2 };

pub const StateListener = struct {
    name: []const u8,
    export_name: ?[]const u8 = null,
    is_default: bool,
    identity: []const u8,
    owner_path: []const u8,
    source: []const u8,
    aliases: []const zx.ir.Export = &.{},
    imported_alias_count: usize = 0,
    constants: []const zx.ir.Constant = &.{},
    target_kind: ListenerTargetKind,
    target_root: []const u8,
    target_member: ?[]const u8 = null,
    target_import_source: ?[]const u8 = null,
    target_import_export: ?[]const u8 = null,
    target_import_is_default: bool = false,
    payload_type: ?zx.ir.TypeId = null,
    param_name: ?[]const u8 = null,
    body_source: []const u8,
    body_start: usize,
    is_block: bool,
    location: rx.ast.Location,
};

pub const Analyzed = struct {
    definition: Store.Definition,
    exports: []zx.ir.Export,
    slices: []Slice,
    selectors: []SliceSelector,
    actions: []SliceAction,
    contexts: []Context = &.{},
    roots: []StateRoot = &.{},
    refs: []StateRef = &.{},
    listeners: []StateListener = &.{},
};

pub const Value = union(enum) {
    analyzed: Analyzed,
    diagnostic: target.Diagnostic,
};

pub const Result = struct {
    arena: std.heap.ArenaAllocator,
    value: Value,
    pub fn deinit(self: *Result) void {
        self.arena.deinit();

        self.* = undefined;
    }
};

const prepare_rule = zx.facade.Operation(
    @import("generated_rx_analysis_facade"),
    "RxPrepareAppState",
    "rx_prepare_app_state",
);

pub fn analyze(allocator: std.mem.Allocator, options: Options) rx.HostError!Result {
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    const value = try analyzeIn(arena.allocator(), allocator, options);

    return .{ .arena = arena, .value = value };
}

fn locate(source: []const u8, offset: u64) rx.ast.Location {
    const pos = zx.source.locate(source, @intCast(offset));

    return .{ .offset = @intCast(offset), .line = pos.line, .column = pos.column };
}

fn fail(allocator: std.mem.Allocator, path: []const u8, location: rx.ast.Location, code: []const u8, message: []const u8) std.mem.Allocator.Error!Value {
    const failed = try target.failure(allocator, .{ .path = path, .location = location, .code = code, .message = message });

    return .{ .diagnostic = failed.diagnostic };
}

pub fn analyzeIn(allocator: std.mem.Allocator, backing: std.mem.Allocator, options: Options) rx.HostError!Value {
    const root_loc: rx.ast.Location = .{ .offset = 0, .line = 1, .column = 1 };

    const path = rx.normalizeAppStatePath(allocator, options.owner) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;

        return fail(allocator, options.owner, root_loc, "module", "State definition must have a project-relative .state.zx path");
    };

    var scratch = std.heap.ArenaAllocator.init(backing);

    defer scratch.deinit();

    const temp = scratch.allocator();
    const Req = prepare_rule.ValueInput;
    const Aliases = @FieldType(Req, "aliases");
    const alias_rows = zx.ir.Export.borrowNames(options.aliases);

    const alias_view: Aliases = .{
        .group = null,
        .rows = if (alias_rows.count == 0) null else zx.columns.pointer(@typeInfo(@FieldType(Aliases, "rows")).optional.child, &alias_rows),
        .row_count = alias_rows.count,
        .names = &.{},
        .ids = &.{},
    };

    const origins_view = @TypeOf(options.nominal_types).borrow(@FieldType(Req, "origins"), options.nominal_types);

    const req: Req = .{
        .owner = path,
        .source = options.source,
        .base = zx.ir.TypeTable.borrow(@FieldType(Req, "base"), options.types),
        .origins = origins_view,
        .aliases = alias_view,
        .shared = options.shared,
    };

    const prepared = prepare_rule.executeCanonical(temp, req) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Overflow, error.IntegerOverflow, error.TableFull => return error.InternalOverflow,
        else => unreachable,
    };

    if (prepared.diagnostic) |issue| {
        return fail(allocator, path, locate(options.source, issue.start), issue.code, issue.message);
    }

    var types = try frontend.type_table.storage(allocator, options.types);

    errdefer types.deinit(allocator);

    if (prepared.publication) |plan| try frontend.type_table.commitPlan(allocator, &types, null, plan);

    const exports = try allocator.alloc(zx.ir.Export, prepared.exports.len);

    for (prepared.exports, exports) |item, *slot| {
        slot.* = .{ .name = try allocator.dupe(u8, item.name), .type_id = @fromBackingInt(item.type_id) };
    }

    const all_aliases = try temp.alloc(zx.ir.Export, options.aliases.len + exports.len);

    @memcpy(all_aliases[0..options.aliases.len], options.aliases);
    @memcpy(all_aliases[options.aliases.len..], exports);

    const natives = try frontend.native_context.copy(allocator, options.native_modules);
    const objects = try allocator.alloc(Store.Object, prepared.slices.len);
    const slices = try allocator.alloc(Slice, prepared.slices.len);

    for (prepared.slices, objects, slices) |item, *obj_slot, *slice_slot| {
        const span = if (item.const_index) |ci| prepared.constants[@intCast(ci)].value_span else item.initial_span;

        const program = if (item.is_adapter) blk: {
            const raw: ?[]const u8 = if (item.extra_initial_span) |ex| options.source[@intCast(ex.start)..@intCast(ex.end)] else null;
            const err_off = if (item.extra_initial_span) |ex| ex.start else item.initial_span.start;

            switch (try extra_type.buildInitial(allocator, temp, backing, .{ .path = path, .raw = raw, .state_type = @as(?zx.ir.TypeId, if (item.state_type) |tid| @fromBackingInt(tid) else null), .types = &types, .natives = natives, .aliases = all_aliases, .constants = options.constants, .ids_tid = item.adapter_ids_type.?, .ent_tid = item.adapter_entities_type.? })) {
                .ok => |ir_prog| break :blk ir_prog,
                .fail => |issue| return fail(allocator, path, locate(options.source, err_off + issue.offset), issue.code, issue.message),
            }
        } else blk: {
            var parsed_expr = try frontend.parseExpression(backing, options.source[@intCast(span.start)..@intCast(span.end)], path);

            defer parsed_expr.deinit();

            if (parsed_expr.value == .diagnostic) return fail(allocator, path, locate(options.source, span.start + parsed_expr.value.diagnostic.span.start), @tagName(parsed_expr.value.diagnostic.code), parsed_expr.value.diagnostic.message);

            var compiled = try frontend.expressions.compile(allocator, parsed_expr.value.parsed, .{ .types = types.view(), .borrow_types = true, .type_storage = &types, .type_allocator = allocator, .native_modules = natives, .aliases = all_aliases, .constants = options.constants, .expected = if (item.state_type) |tid| @fromBackingInt(tid) else null, .scratch_backing = backing });

            if (compiled.value == .diagnostic) {
                const out = try fail(allocator, path, locate(options.source, span.start + compiled.value.diagnostic.span.start), @tagName(compiled.value.diagnostic.code), compiled.value.diagnostic.message);

                compiled.deinit();

                return out;
            }

            const ir_prog = compiled.value.ir;

            if (types.view().get(ir_prog.output_type) != .object) {
                compiled.deinit();

                return fail(allocator, path, locate(options.source, item.initial_span.start), "contract", "createState initialState must have an object type");
            }

            if (try frontend.validateIr(allocator, ir_prog)) |issue| {
                const out = try fail(allocator, path, locate(options.source, span.start + issue.span.start), @tagName(issue.code), issue.message);

                compiled.deinit();

                return out;
            }

            break :blk ir_prog;
        };

        const name = try allocator.dupe(u8, item.name);
        const identity = try allocator.dupe(u8, item.identity);
        const export_name = if (item.export_name) |en| try allocator.dupe(u8, en) else null;
        const reducers = try allocator.alloc(SliceReducer, @intCast(item.reducer_count));

        for (reducers, 0..) |*red_slot, idx| {
            const r = prepared.reducers[@intCast(item.first_reducer + idx)];
            const state_param = try allocator.dupe(u8, r.state_param);
            const payload_param = if (r.payload_param) |p| try allocator.dupe(u8, p) else null;
            const payload_type: ?zx.ir.TypeId = if (r.payload_type) |pt| @fromBackingInt(pt) else null;
            const body_src = if (r.adapter_op != null) "" else options.source[@intCast(r.body_span.start)..@intCast(r.body_span.end)];

            const red_program = if (r.adapter_op) |op| switch (try extra_type.buildOp(allocator, temp, path, program.output_type, payload_type, r.adapter.?, op, null, &types, natives)) {
                .ok => |ir_prog| ir_prog,
                .fail => |issue| return fail(allocator, path, locate(options.source, r.span.start), issue.code, issue.message),
            } else blk: {
                var parsed_body = try frontend.parseStateBlockInput(backing, body_src, path);

                defer parsed_body.deinit();

                if (parsed_body.diagnostic()) |issue| return fail(allocator, path, locate(options.source, r.body_span.start + issue.span.start), @tagName(issue.code), issue.message);

                var binding_buf: [2]frontend.expressions.Binding = undefined;
                binding_buf[0] = .{ .name = state_param, .type_id = program.output_type };

                const bindings = if (payload_param != null and payload_type != null) b: {
                    binding_buf[1] = .{ .name = payload_param.?, .type_id = payload_type.? };

                    break :b binding_buf[0..2];
                } else binding_buf[0..1];

                var compiled_red = try frontend.expressions.compileInput(allocator, &parsed_body, .{ .types = types.view(), .borrow_types = true, .type_storage = &types, .type_allocator = allocator, .native_modules = natives, .aliases = all_aliases, .constants = options.constants, .bindings = bindings, .draft_state = true, .expected = program.output_type, .scratch_backing = backing }, false);

                if (compiled_red.value == .diagnostic) {
                    const out = try fail(allocator, path, locate(options.source, r.body_span.start + compiled_red.value.diagnostic.span.start), @tagName(compiled_red.value.diagnostic.code), compiled_red.value.diagnostic.message);

                    compiled_red.deinit();

                    return out;
                }

                const ir_prog = compiled_red.value.ir;

                if (try frontend.validateIr(allocator, ir_prog)) |issue| {
                    const out = try fail(allocator, path, locate(options.source, r.body_span.start + issue.span.start), @tagName(issue.code), issue.message);

                    compiled_red.deinit();

                    return out;
                }

                break :blk ir_prog;
            };

            red_slot.* = .{ .name = try allocator.dupe(u8, r.name), .is_extra = r.is_extra, .state_param = state_param, .payload_param = payload_param, .payload_type = payload_type, .body_source = try allocator.dupe(u8, body_src), .program = red_program, .location = locate(options.source, r.span.start) };
        }

        obj_slot.* = .{ .name = name, .identity = identity, .initial = program };
        slice_slot.* = .{ .name = name, .export_name = export_name, .identity = identity, .state_type = program.output_type, .reducers = reducers };
    }

    const selectors = try allocator.alloc(SliceSelector, prepared.selectors.len);

    for (prepared.selectors, selectors) |sel, *sel_slot| {
        const slice_idx: usize = @intCast(sel.slice_index);
        const param_name = try allocator.dupe(u8, sel.param);
        const arg_param = if (sel.arg_param) |ap| try allocator.dupe(u8, ap) else null;
        const arg_type: ?zx.ir.TypeId = if (sel.arg_type) |at| @fromBackingInt(at) else null;
        const body_src = if (sel.adapter_op != null) "" else options.source[@intCast(sel.body_span.start)..@intCast(sel.body_span.end)];

        const sel_program = if (sel.adapter_op) |op| switch (try extra_type.buildOp(allocator, temp, path, slices[slice_idx].state_type, arg_type, sel.adapter.?, null, op, &types, natives)) {
            .ok => |ir_prog| ir_prog,
            .fail => |issue| return fail(allocator, path, locate(options.source, sel.span.start), issue.code, issue.message),
        } else blk: {
            const trimmed = std.mem.trim(u8, body_src, " \t\r\n");
            var parsed_sel = if (trimmed.len > 0 and trimmed[0] == '{') try frontend.parseStateBlockInput(backing, body_src, path) else try frontend.parseExpressionInput(backing, body_src, path);

            defer parsed_sel.deinit();

            if (parsed_sel.diagnostic()) |issue| return fail(allocator, path, locate(options.source, sel.body_span.start + issue.span.start), @tagName(issue.code), issue.message);

            var sel_binding_buf: [2]frontend.expressions.Binding = undefined;
            sel_binding_buf[0] = .{ .name = param_name, .type_id = slices[slice_idx].state_type };

            const sel_binding = if (arg_param != null and arg_type != null) b: {
                sel_binding_buf[1] = .{ .name = arg_param.?, .type_id = arg_type.? };

                break :b sel_binding_buf[0..2];
            } else sel_binding_buf[0..1];

            var compiled_sel = try frontend.expressions.compileInput(allocator, &parsed_sel, .{ .types = types.view(), .borrow_types = true, .type_storage = &types, .type_allocator = allocator, .native_modules = natives, .aliases = all_aliases, .constants = options.constants, .bindings = sel_binding, .draft_state = false, .scratch_backing = backing }, false);

            if (compiled_sel.value == .diagnostic) {
                const out = try fail(allocator, path, locate(options.source, sel.body_span.start + compiled_sel.value.diagnostic.span.start), @tagName(compiled_sel.value.diagnostic.code), compiled_sel.value.diagnostic.message);

                compiled_sel.deinit();

                return out;
            }

            const ir_prog = compiled_sel.value.ir;

            if (try frontend.validateIr(allocator, ir_prog)) |issue| {
                const out = try fail(allocator, path, locate(options.source, sel.body_span.start + issue.span.start), @tagName(issue.code), issue.message);

                compiled_sel.deinit();

                return out;
            }

            break :blk ir_prog;
        };

        sel_slot.* = .{ .name = try allocator.dupe(u8, sel.name), .slice_index = slice_idx, .param = param_name, .arg_param = arg_param, .arg_type = arg_type, .body_source = try allocator.dupe(u8, body_src), .program = sel_program, .location = locate(options.source, sel.span.start) };
    }

    const actions = try allocator.alloc(SliceAction, prepared.actions.len);

    for (prepared.actions, actions) |act, *act_slot| {
        act_slot.* = .{
            .name = try allocator.dupe(u8, act.name),
            .action_type = try allocator.dupe(u8, act.action_type),
            .payload_type = if (act.payload_type) |pt| @fromBackingInt(pt) else null,
            .location = locate(options.source, act.span.start),
        };
    }

    const contexts = try allocator.alloc(Context, prepared.contexts.len);

    for (prepared.contexts, contexts) |ctx, *ctx_slot| {
        const value_type: zx.ir.TypeId = @fromBackingInt(ctx.value_type);
        var default_source: ?[]const u8 = null;
        var default_program: ?zx.ir.Program = null;

        if (ctx.default_span) |def_span| {
            const def_src = options.source[@intCast(def_span.start)..@intCast(def_span.end)];
            var parsed_def = try frontend.parseExpressionInput(backing, def_src, path);

            defer parsed_def.deinit();

            if (parsed_def.diagnostic()) |issue| {
                return fail(allocator, path, locate(options.source, def_span.start + issue.span.start), @tagName(issue.code), issue.message);
            }

            var compiled_def = try frontend.expressions.compileInput(allocator, &parsed_def, .{
                .types = types.view(),
                .borrow_types = true,
                .type_storage = &types,
                .type_allocator = allocator,
                .native_modules = natives,
                .aliases = all_aliases,
                .constants = options.constants,
                .bindings = &.{},
                .draft_state = false,
                .expected = value_type,
                .scratch_backing = backing,
            }, false);

            if (compiled_def.value == .diagnostic) {
                const issue = compiled_def.value.diagnostic;
                const out = try fail(allocator, path, locate(options.source, def_span.start + issue.span.start), @tagName(issue.code), issue.message);

                compiled_def.deinit();

                return out;
            }

            const def_program = compiled_def.value.ir;

            if (try frontend.validateIr(allocator, def_program)) |issue| {
                const out = try fail(allocator, path, locate(options.source, def_span.start + issue.span.start), @tagName(issue.code), issue.message);

                compiled_def.deinit();

                return out;
            }

            default_source = try allocator.dupe(u8, def_src);
            default_program = def_program;
        }

        ctx_slot.* = .{
            .name = try allocator.dupe(u8, ctx.name),
            .export_name = if (ctx.export_name) |en| try allocator.dupe(u8, en) else null,
            .is_default = ctx.is_default,
            .identity = try allocator.dupe(u8, ctx.identity),
            .value_type = value_type,
            .default_source = default_source,
            .default_program = default_program,
            .location = locate(options.source, ctx.span.start),
        };
    }

    const complete = types.view();

    for (objects) |*obj| obj.initial.types = complete;

    for (slices) |*s| {
        for (s.reducers) |*r| r.program.types = complete;
    }

    for (selectors) |*s| s.program.types = complete;

    for (contexts) |*c| {
        if (c.default_program) |*prog| prog.types = complete;
    }

    const roots = try allocator.alloc(StateRoot, prepared.roots.len);

    for (prepared.roots, roots) |rt, *rt_slot| {
        const refs = try allocator.alloc(RootSliceRef, rt.slice_refs.len);

        for (rt.slice_refs, refs) |rf, *rf_slot| rf_slot.* = .{
            .local_name = try allocator.dupe(u8, rf.local_name),
            .import_source = if (rf.import_source) |s| try allocator.dupe(u8, s) else null,
            .import_export = if (rf.import_export) |e| try allocator.dupe(u8, e) else null,
            .import_is_default = rf.import_is_default,
            .location = locate(options.source, rf.span.start),
        };

        rt_slot.* = .{ .name = try allocator.dupe(u8, rt.name), .export_name = if (rt.export_name) |e| try allocator.dupe(u8, e) else null, .is_default = rt.is_default, .identity = try allocator.dupe(u8, rt.identity), .slice_refs = refs, .location = locate(options.source, rt.span.start) };
    }

    const refs_out = try allocator.alloc(StateRef, prepared.refs.len);

    for (prepared.refs, refs_out) |rf, *rf_slot| {
        const body_src: ?[]const u8 = if (rf.init_body_span) |bs| try allocator.dupe(u8, options.source[@intCast(bs.start)..@intCast(bs.end)]) else null;

        rf_slot.* = .{
            .name = try allocator.dupe(u8, rf.name),
            .export_name = if (rf.export_name) |e| try allocator.dupe(u8, e) else null,
            .is_default = rf.is_default,
            .identity = try allocator.dupe(u8, rf.identity),
            .value_type = if (rf.value_type) |vt| @fromBackingInt(vt) else null,
            .owned = rf.owned,
            .init_param = if (rf.init_param) |ip| try allocator.dupe(u8, ip) else null,
            .init_param_type = if (rf.init_param_type) |ipt| @fromBackingInt(ipt) else null,
            .init_body_source = body_src,
            .init_is_block = rf.init_is_block,
            .dispose_local = if (rf.dispose_local) |dl| try allocator.dupe(u8, dl) else null,
            .dispose_source = if (rf.dispose_source) |ds| try allocator.dupe(u8, ds) else null,
            .dispose_export = if (rf.dispose_export) |de| try allocator.dupe(u8, de) else null,
            .location = locate(options.source, rf.span.start),
        };
    }

    const listeners_out = try allocator.alloc(StateListener, prepared.listeners.len);

    if (prepared.listeners.len > 0) {
        const dup_source = try allocator.dupe(u8, options.source);
        const dup_aliases = try allocator.dupe(zx.ir.Export, all_aliases);
        const dup_consts = try allocator.dupe(zx.ir.Constant, options.constants);

        for (prepared.listeners, listeners_out) |lst, *lst_slot| {
            const body_src = try allocator.dupe(u8, options.source[@intCast(lst.body_span.start)..@intCast(lst.body_span.end)]);

            lst_slot.* = .{
                .name = try allocator.dupe(u8, lst.name),
                .export_name = if (lst.export_name) |e| try allocator.dupe(u8, e) else null,
                .is_default = lst.is_default,
                .identity = try allocator.dupe(u8, lst.identity),
                .owner_path = path,
                .source = dup_source,
                .aliases = dup_aliases,
                .imported_alias_count = options.aliases.len,
                .constants = dup_consts,
                .target_kind = @fromBackingInt(@intCast(lst.target_kind)),
                .target_root = try allocator.dupe(u8, lst.target_root),
                .target_member = if (lst.target_member) |m| try allocator.dupe(u8, m) else null,
                .target_import_source = if (lst.target_import_source) |s| try allocator.dupe(u8, s) else null,
                .target_import_export = if (lst.target_import_export) |e| try allocator.dupe(u8, e) else null,
                .target_import_is_default = lst.target_import_is_default,
                .payload_type = if (lst.payload_type) |pt| @fromBackingInt(pt) else null,
                .param_name = if (lst.param_name) |pn| try allocator.dupe(u8, pn) else null,
                .body_source = body_src,
                .body_start = @intCast(lst.body_span.start),
                .is_block = lst.is_block,
                .location = locate(options.source, lst.span.start),
            };
        }
    }

    return .{ .analyzed = .{
        .definition = .{
            .source_path = path,
            .name = try allocator.dupe(u8, prepared.definition_name),
            .version = prepared.version,
            .types = complete,
            .objects = objects,
            .default_slice = slices.len == 1 and slices[0].export_name == null,
            .contexts = contexts,
            .roots = roots,
            .refs = refs_out,
            .listeners = listeners_out,
        },
        .exports = exports,
        .slices = slices,
        .selectors = selectors,
        .actions = actions,
        .contexts = contexts,
        .roots = roots,
        .refs = refs_out,
        .listeners = listeners_out,
    } };
}
