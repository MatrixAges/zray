const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
const zx = @import("zx");
const ir = zx.ir;
const mapFacadeError = @import("project/mixed/ahead.zig").Preparation.mapFacadeError;
const Module = @import("module.zig");
const Prepared = @import("project/flow.zig");
const Flow = @import("program.zig").Flow;
const expression = @import("expression.zig");
const Self = @This();
pub const Error = rx.HostError || error{InvalidFlow};

pub const RefExitAction = struct {
    binding_name: ?[]const u8 = null,
    ref_type: zx.ir.TypeId = @fromBackingInt(0),
    dispose_fn_id: ?zx.ir.FunctionId = null,
};

allocator: std.mem.Allocator,
scratch: std.mem.Allocator,
binding_allocator: std.mem.Allocator,
type_allocator: ?std.mem.Allocator = null,
retain_metadata: bool = false,
root_return: ?*const zx.ir.Program = null,
owner: []const u8,
aliases: frontend.expressions.BindingColumns = .{},
types: zx.ir.TypeTable,
/// What the expressions extend in place while `types` views it whole.
type_storage: zx.ir.TypeStorage = .{},
native_modules: zx.ir.NativeModuleTable = .{},
shared_functions: zx.ir.FunctionTable,
verified_functions: zx.ir.FunctionTable = .{},
output_type: zx.ir.TypeId,
inputs: *const @import("module_compile.zig").Options,
results: Module.Bindings,
tasks: []const zx.ir.TypeId = &.{},
plan: *const Prepared.Plan,
compiled: Flow = .{},
captures: ?*Captures = null,
bindings: frontend.expressions.BindingStorage = .empty,
nonnull: std.ArrayList([]const u8) = .empty,
calls: std.ArrayList(Module.Call) = .empty,
next_binding: usize = 0,
unit_input: bool = false,
prepended_steps: u32 = 0,
tx_depth: u32 = 0,
context_identities: std.ArrayList([]const u8) = .empty,
context_names: std.ArrayList([]const u8) = .empty,
context_depths: std.ArrayList(u64) = .empty,
context_scope_saves: std.ArrayList(usize) = .empty,
ref_exit_stack: std.ArrayList(RefExitAction) = .empty,
isolated_ref_types: std.ArrayList(u32) = .empty,
issue: ?expression.Diagnostic = null,
pub fn root(self: *Self, sequence: Prepared.Unit) Error!u32 {
    return Prepared.lower(self, sequence);
}

pub const TaskOutput = struct {
    body: u32,
    value: ?*const zx.ir.Program = null,
    result: ?Result = null,
    pub fn name(self: *const TaskOutput) ?[]const u8 {
        return if (self.result) |binding| binding.name else null;
    }

    pub fn evaluate(self: *TaskOutput, compiler: *Self, attribute: rx.ast.Attribute, result: Result) Error!void {
        self.value = try compiler.keep(try compiler.value(attribute, result.type_id, false));
        self.result = result;
    }

    pub fn publish(self: *const TaskOutput, compiler: *Self) Error!?bool {
        const result = self.result orelse return null;

        try result.publish(compiler.binding_allocator, &compiler.bindings);

        return result.name != null;
    }
};

pub fn checkParallelCall(self: *Self, index: u32, id: u32) Error!void {
    if (self.inputs.calls.items(.setter)[index] != null) {
        return self.failAt(self.inputs.calls.items(.node)[index].location, .unsupported, "Parallel branches cannot use store setter capabilities");
    }

    if (try frontend.isParallelStateSafe(self.allocator, self.calls.items[id].callee)) return;

    return self.failAt(self.inputs.calls.items(.node)[index].location, .unsupported, "Parallel branches require pure or concurrent functions without writable State capabilities");
}

pub fn checkParallelGroup(self: *Self, first_call: usize, unit: Prepared.Unit) Error!void {
    const calls_slice = self.calls.items[first_call..];

    if (self.tx_depth == 0 and calls_slice.len < 2) return;

    const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxCheckParallelRoots", "rx_check_parallel_roots");
    var arena = std.heap.ArenaAllocator.init(self.scratch);

    defer arena.deinit();

    const branches = try arena.allocator().alloc(std.meta.Elem(@FieldType(rule.ValueInput, "branches")), calls_slice.len);

    for (calls_slice, branches) |c, *dst| dst.* = .{ .paths = c.callee.stores.paths, .readable = c.callee.stores.readable, .writable = c.callee.stores.writable };

    const res = rule.executeCanonical(arena.allocator(), .{
        .in_transaction = self.tx_depth > 0,
        .branches = branches,
        .unit_first = unit.first,
        .unit_count = unit.count,
        .plan_kinds = zx.columns.slice(@FieldType(rule.ValueInput, "plan_kinds"), self.plan.kinds),
        .plan_items = self.plan.items,
    }) catch |err| return mapFacadeError(err);

    if (!res.ok) {
        const loc = if (res.error_is_task)
            self.plan.tasks[res.error_item_idx].node.location

        else
            self.inputs.calls.items(.node)[res.error_item_idx].location;

        return self.failAt(loc, if (res.error_is_contract) .contract else .unsupported, try self.allocator.dupe(u8, res.error_message));
    }
}

pub fn failAt(self: *Self, location: rx.ast.Location, code: @FieldType(zx.Diagnostic, "code"), message: []const u8) error{InvalidFlow} {
    self.issue = .{ .location = location, .issue = .{ .code = code, .span = .{ .start = location.offset, .end = location.offset }, .message = message } };

    return error.InvalidFlow;
}

pub fn keep(self: *Self, program: zx.ir.Program) std.mem.Allocator.Error!*const zx.ir.Program {
    const result = try self.binding_allocator.create(zx.ir.Program);

    result.* = program;

    return result;
}

pub fn conditionScope(self: *Self) expression.Condition.Facts {
    return .{ .allocator = self.allocator, .bindings = self.bindings.items(.name), .facts = &self.nonnull };
}

pub fn value(self: *Self, attribute: rx.ast.Attribute, expected: ?zx.ir.TypeId, retain: bool) Error!zx.ir.Program {
    return self.parseAndCompile(attribute, expected, retain, null, false);
}

pub fn caseLabel(self: *Self, attribute: rx.ast.Attribute, expected: zx.ir.TypeId, union_tag_label: bool) Error!zx.ir.Program {
    return self.parseAndCompile(attribute, expected, false, null, union_tag_label);
}

pub fn valueParsed(self: *Self, parsed: *const frontend.ExpressionInput.Result, attribute: rx.ast.Attribute, expected: ?zx.ir.TypeId, retain: bool) Error!zx.ir.Program {
    return self.compileValue(parsed, attribute, expected, retain, null, false, null, null);
}

pub fn loopPredicate(self: *Self, attribute: rx.ast.Attribute, state: zx.ir.TypeId) Error!zx.ir.Program {
    return self.parseAndCompile(attribute, frontend.types.scalarId(.bool), false, state, false);
}

fn parseAndCompile(self: *Self, attribute: rx.ast.Attribute, expected: ?zx.ir.TypeId, retain: bool, loop_state: ?zx.ir.TypeId, union_tag_label: bool) Error!zx.ir.Program {
    var parsed = try expression.Attribute.parseBorrowed(self.scratch, attribute, self.owner);

    defer parsed.deinit();

    return self.compileValue(&parsed, attribute, expected, retain, loop_state, union_tag_label, null, null);
}

fn compileValue(self: *Self, parsed: *const frontend.ExpressionInput.Result, attribute: rx.ast.Attribute, expected: ?zx.ir.TypeId, retain: bool, loop_state: ?zx.ir.TypeId, union_tag_label: bool, extra: ?@import("expression.zig").Scope.Extra, positions_out: ?struct { alloc: std.mem.Allocator, out: *?[]const u32 }) Error!zx.ir.Program {
    var arena = std.heap.ArenaAllocator.init(self.scratch);
    var buffer: [std.heap.page_size_min / 8]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

    defer arena.deinit();

    const bindings: frontend.expressions.BindingColumns = if (loop_state) |state|
        .{ .names = &.{"$in"}, .types = &.{state} }

    else
        frontend.expressions.BindingColumns.view(self.bindings.slice());

    const facts = if (loop_state == null) self.nonnull.items else &.{};
    const scope = if (extra) |ex| try @import("expression.zig").Scope.selectWithExtra(scratch.allocator(), parsed, bindings, facts, ex) else try @import("expression.zig").Scope.select(scratch.allocator(), parsed, bindings, facts);
    const has_storage = viewed(self.type_storage, self.types);
    const backing = if (retain) self.allocator else self.binding_allocator;

    const compiled = try expression.compileParsed(backing, parsed, attribute, .{
        .types = self.types,
        .borrow_types = true,
        .type_storage = if (has_storage or self.type_storage.count() == 0) &self.type_storage else null,
        .type_allocator = self.typeAllocator(),
        .native_modules = self.native_modules,
        .borrow_native_modules = true,
        .alias_columns = self.aliases,
        .binding_columns = scope.bindings,
        .nonnull_bindings = facts,
        .union_tag_label = union_tag_label,
        .unit_bindings = if (loop_state == null and self.unit_input) &.{"$in"} else &.{},
        .expected = expected,
        .scratch_backing = self.scratch,
    }, true);

    if (compiled.value == .diagnostic) {
        var issue = compiled.value.diagnostic;
        issue.issue = try issue.issue.clone(self.allocator);
        self.issue = issue;

        return error.InvalidFlow;
    }

    const program = compiled.value.ir;

    self.types = program.types;

    if (loop_state == null) {
        if (positions_out) |p| {
            p.out.* = if (scope.positions) |sp| try p.alloc.dupe(u32, sp) else null;
        } else if (self.captures) |captures| try captures.observeMapped(program.expressions, scope.positions);
    }

    return program;
}

pub fn internTuple(self: *Self, elems: []const ir.TypeId, loc: rx.ast.Location) Error!ir.TypeId {
    var reporter: zx.Reporter = .{};
    var types: frontend.types = .{ .allocator = self.typeAllocator(), .reporter = &reporter, .declarations = &.{}, .items = try self.takeTypeStorage() };

    defer {
        self.type_storage, self.types = .{ types.items, types.items.view() };
    }

    return types.tuple(elems) catch |err|
        if (err == error.OutOfMemory) error.OutOfMemory else self.failAt(loc, .contract, reporter.diagnostic.?.message);
}

pub fn takeTypeStorage(self: *Self) zx.HostError!zx.ir.TypeStorage {
    try self.ensureTypeStorage();

    const storage = self.type_storage;

    self.type_storage = .{};

    return storage;
}

fn ensureTypeStorage(self: *Self) zx.HostError!void {
    if (viewed(self.type_storage, self.types)) return;

    self.type_storage = try frontend.type_table.columns(self.typeAllocator(), self.types);
    self.types = self.type_storage.view();
}

/// Whether `types` is already backed by this flow's append-only storage.
fn viewed(storage: zx.ir.TypeStorage, types: zx.ir.TypeTable) bool {
    inline for (@typeInfo(zx.ir.TypeStorage).@"struct".field_names) |name| {
        const column = @field(storage, name).items;

        if (column.ptr != @field(types, name).ptr or column.len != @field(types, name).len) return false;
    }

    return true;
}

pub const Result = struct {
    name: ?[]const u8,
    type_id: zx.ir.TypeId,
    pub fn publish(self: Result, allocator: std.mem.Allocator, outputs: *frontend.expressions.BindingStorage) std.mem.Allocator.Error!void {
        const name = self.name orelse return;

        try outputs.append(allocator, .{ .name = name, .type_id = self.type_id });
    }
};

pub fn selectedResult(self: *const Self, row: u64, visible: bool) Result {
    const binding = self.results.at(@intCast(row));

    return .{ .name = if (visible) binding.name else null, .type_id = binding.type_id };
}

pub fn appendCall(self: *Self, invocation: Module.Call) std.mem.Allocator.Error!u32 {
    const index = try Flow.index(self.calls.items.len);

    try self.compiled.calls.append(self.binding_allocator, .{
        .getters = try Flow.index(invocation.getters.len),
        .publishes = invocation.out != null,
    });

    try self.calls.append(self.metadataAllocator(), invocation);

    return index;
}

pub fn typeAllocator(self: *const Self) std.mem.Allocator {
    return self.type_allocator orelse self.allocator;
}

pub fn metadataAllocator(self: *const Self) std.mem.Allocator {
    return if (self.retain_metadata) self.allocator else self.binding_allocator;
}

pub const wrap_arg_rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxBuildWrappedArgIr", "rx_build_wrapped_arg_ir");

pub fn execWrapArgOp(allocator: std.mem.Allocator, comptime field: []const u8, payload: @FieldType(wrap_arg_rule.ValueInput, field)) rx.HostError!wrap_arg_rule.ValueOutput {
    return wrap_arg_rule.executeCanonical(allocator, @unionInit(wrap_arg_rule.ValueInput, field, payload)) catch |err| return mapFacadeError(err);
}

pub fn pushContext(self: *Self, identity: []const u8, name: []const u8, binding_depth: usize) std.mem.Allocator.Error!void {
    try self.context_identities.append(self.binding_allocator, identity);
    try self.context_names.append(self.binding_allocator, name);
    try self.context_depths.append(self.binding_allocator, binding_depth);
}

pub fn pushContextScope(self: *Self) std.mem.Allocator.Error!void {
    try self.context_scope_saves.append(self.binding_allocator, self.context_identities.items.len);
}

pub fn popContextScope(self: *Self) void {
    const saved = self.context_scope_saves.pop() orelse return;
    const keep_len = @min(saved, self.context_identities.items.len);

    self.context_identities.items.len = keep_len;
    self.context_names.items.len = keep_len;
    self.context_depths.items.len = keep_len;
}

pub fn pushRefExitScope(self: *Self, act: RefExitAction) std.mem.Allocator.Error!void {
    try self.ref_exit_stack.append(self.binding_allocator, act);
}

pub fn popRefExitScope(self: *Self) RefExitAction {
    return if (self.ref_exit_stack.items.len != 0) self.ref_exit_stack.pop().? else .{};
}

pub fn buildRefDisposeCall(self: *Self, act: RefExitAction, loc: rx.ast.Location) Error!u32 {
    const bname = act.binding_name.?;
    var bpos: u32 = 0;
    var found = false;
    var i = self.bindings.len;

    while (i > 0) {
        i -= 1;

        if (std.mem.eql(u8, self.bindings.items(.name)[i], bname)) {
            bpos = @intCast(i);
            found = true;

            break;
        }
    }

    if (!found) return self.failAt(loc, .contract, "missing scoped ref binding for Provider exit");

    const env_type = try self.internTuple(&.{act.ref_type}, loc);
    const backing = self.metadataAllocator();

    const callee = try @import("project/mixed/state.zig").programView(
        backing,
        self.inputs.shared_functions.at(@backingInt(act.dispose_fn_id.?)),
        act.dispose_fn_id.?,
        self.inputs.shared_functions,
        self.types,
        self.native_modules,
    );

    const direct_arg = @backingInt(callee.input_type) == @backingInt(act.ref_type);

    const res = (try execWrapArgOp(backing, "BuildIr", .{
        .wrap_kind = if (direct_arg) .DirectWrap else .TupleWrap,
        .expected = @backingInt(callee.input_type),
        .expected_field_names = &.{},
        .span_start = loc.offset,
        .span_end = loc.offset,
        .ctx_sym_ids = &.{1},
        .ctx_types = &.{@backingInt(act.ref_type)},
        .existing = null,
        .fresh = .{
            .env_type = @backingInt(env_type),
            .names = &.{bname},
            .types = &.{@backingInt(act.ref_type)},
        },
    })).BuildIr;

    const exprs = zx.columns.view(ir.ExpressionTable, res.expressions);

    if (self.captures) |cap| try cap.observeMapped(exprs, &.{bpos});

    const ctrl_ptr = try backing.create(ir.ControlTable);

    ctrl_ptr.* = zx.columns.view(ir.ControlTable, res.control.?);

    const arg_prog: ir.Program = .{
        .file_name = self.owner,
        .types = self.types,
        .native_modules = self.native_modules,
        .input_type = env_type,
        .output_type = callee.input_type,
        .symbols = zx.columns.view(ir.SymbolTable, res.symbols.?),
        .expressions = exprs,
        .body = .{ .control = ctrl_ptr, .root = @fromBackingInt(res.root) },
    };

    return try self.appendCall(.{
        .function_id = act.dispose_fn_id.?,
        .callee = callee,
        .argument = arg_prog,
        .store_initializers = self.inputs.store_initializers,
        .input_omitted = false,
        .loop = null,
        .getters = &.{},
        .out = null,
        .callee_suffix = null,
    });
}

pub fn shrinkContextScope(self: *Self, binding_len: usize) void {
    if (self.context_depths.items.len == 0) return;

    var buf: [512]u8 = undefined;
    var local = std.heap.BufferFirstAllocator.init(&buf, self.binding_allocator);

    const keep_len: usize = @intCast((execWrapArgOp(local.allocator(), "ShrinkScope", .{
        .depths = self.context_depths.items,
        .limit = binding_len,
    }) catch unreachable).ShrinkScope);

    self.context_identities.items.len = keep_len;
    self.context_names.items.len = keep_len;
    self.context_depths.items.len = keep_len;
}

pub fn compileWrappedArgument(self: *Self, id: zx.ir.FunctionId, orig_attr: ?*const rx.ast.Attribute, node_loc: rx.ast.Location, expected: zx.ir.TypeId) Error!?zx.ir.Program {
    const fn_contexts = self.inputs.fn_contexts orelse return null;
    const ctxs = fn_contexts.get(@backingInt(id)) orelse return null;

    if (ctxs.len == 0) return null;

    const meta = (self.inputs.fn_context_meta orelse return null).get(@backingInt(id)) orelse return null;
    const orig_in = meta.orig_input;
    const orig_void = @backingInt(orig_in) == @backingInt(frontend.types.scalarId(.void));

    if (!orig_void and meta.wrap_kind != .direct_wrap and orig_attr == null) return self.failAt(node_loc, .type_mismatch, "missing input argument");

    var arena = std.heap.ArenaAllocator.init(self.scratch);

    defer arena.deinit();

    const a = arena.allocator();
    const req_ids = try a.alloc([]const u8, ctxs.len);

    for (ctxs, req_ids) |req, *slot| slot.* = req.identity;

    const expr_loc = if (orig_attr) |attr| attr.value_location else node_loc;
    const backing = if (self.retain_metadata) self.allocator else self.binding_allocator;
    const expected_fields: []const []const u8 = if (meta.wrap_kind == .struct_wrap) self.types.get(expected).object.names else &.{};
    const has_existing = !orig_void and meta.wrap_kind != .direct_wrap;

    const scope_res = (try execWrapArgOp(a, "ResolveScope", .{
        .context_identities = self.context_identities.items,
        .context_names = self.context_names.items,
        .req_identities = req_ids,
        .binding_names = self.bindings.items(.name),
        .binding_types = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(self.bindings.items(.type_id))),
        .need_select_extra = !has_existing,
    })).ResolveScope;

    if (!scope_res.ok) return self.failAt(node_loc, .capability, "missing Context Provider for call");

    var orig_prog: ir.Program = undefined;
    var obs_pos: ?[]const u32 = null;
    var res_payload: usize = 0;
    var empty_syms: [0]u32 = .{};
    const ctx_syms_mut: []u32 = if (has_existing) try a.alloc(u32, ctxs.len) else &empty_syms;
    const ctx_syms: []const u32 = if (has_existing) ctx_syms_mut else scope_res.sym_ids;

    const u_syms = if (has_existing) blk: {
        var parsed = try @import("expression.zig").Attribute.parseBorrowed(self.scratch, orig_attr.?.*, self.owner);

        defer parsed.deinit();

        const extra_req: @import("expression.zig").Scope.Extra = .{
            .names = scope_res.extra_names,
            .types = std.mem.bytesAsSlice(zx.ir.TypeId, std.mem.sliceAsBytes(scope_res.extra_types)),
            .positions = scope_res.extra_positions,
            .sym_ids = ctx_syms_mut,
        };

        orig_prog = try self.compileValue(&parsed, orig_attr.?.*, orig_in, self.retain_metadata, null, false, extra_req, .{ .alloc = a, .out = &obs_pos });

        const root_blk = @backingInt(orig_prog.body.root.?);

        res_payload = orig_prog.body.control.statement_payloads[orig_prog.body.control.block_first[root_blk] + orig_prog.body.control.block_count[root_blk] - 1];

        break :blk @as(?u32, orig_prog.body.control.results[res_payload].?);
    } else blk: {
        obs_pos = scope_res.fresh_positions;
        orig_prog.input_type = try self.internTuple(std.mem.bytesAsSlice(zx.ir.TypeId, std.mem.sliceAsBytes(scope_res.fresh_types)), node_loc);

        break :blk null;
    };

    const BuildIrIn = @FieldType(wrap_arg_rule.ValueInput, "BuildIr");
    const ExistingArg = zx.facade.DerefOptional(@FieldType(BuildIrIn, "existing"));

    const res = (try execWrapArgOp(backing, "BuildIr", .{
        .wrap_kind = @fromBackingInt(@backingInt(meta.wrap_kind)),
        .expected = @backingInt(expected),
        .expected_field_names = expected_fields,
        .span_start = expr_loc.offset,
        .span_end = expr_loc.offset,
        .ctx_sym_ids = ctx_syms,
        .ctx_types = scope_res.extra_types,
        .existing = if (u_syms) |oe| .{ .orig_expr = oe, .expressions = zx.columns.view(@FieldType(ExistingArg, "expressions"), orig_prog.expressions) } else null,
        .fresh = if (has_existing) null else .{ .env_type = @backingInt(orig_prog.input_type), .names = scope_res.fresh_names, .types = scope_res.fresh_types },
    })).BuildIr;

    const exprs = zx.columns.view(ir.ExpressionTable, res.expressions);

    if (self.captures) |cap| try cap.observeMapped(exprs, obs_pos);

    const ctrl_ptr = try backing.create(ir.ControlTable);

    if (has_existing) {
        var ctrl = orig_prog.body.control.*;
        const next_res = try backing.dupe(?u32, ctrl.results);

        next_res[res_payload] = res.result_expr;
        ctrl.results = next_res;
        ctrl_ptr.* = ctrl;
    } else ctrl_ptr.* = zx.columns.view(ir.ControlTable, res.control.?);

    return .{ .file_name = self.owner, .types = self.types, .native_modules = self.native_modules, .input_type = orig_prog.input_type, .output_type = expected, .symbols = if (has_existing) orig_prog.symbols else zx.columns.view(ir.SymbolTable, res.symbols.?), .expressions = exprs, .body = .{ .control = ctrl_ptr, .root = if (has_existing) orig_prog.body.root else @fromBackingInt(res.root) } };
}

pub const Call = struct {
    const Compiler = Self;
    const Work = @This();
    row: u32,
    invocation: Module.Call,
    input: ?*const rx.ast.Attribute,
    loop_condition: ?*const rx.ast.Attribute,
    pub fn prepare(compiler: *Compiler, row: u32, work: *Work) Compiler.Error!void {
        const options = compiler.inputs;
        const id = options.ids[row];
        const base = options.shared_functions;
        var callee = try @import("project/mixed/state.zig").programView(compiler.metadataAllocator(), base.at(@backingInt(id)), id, base, options.types, options.native_modules);

        if (options.calls.items(.dispatch)[row]) |disp| {
            if (disp.provider_ref_mode == .value) {
                callee.input_type = disp.provider_ref_type.?;
                callee.output_type = disp.provider_ref_type.?;
            }
        }

        if (callee.mut_mask != 0) {
            const loc = options.calls.items(.node)[row].location;
            const raw_name = options.calls.items(.name_source)[row].value;
            const msg = try @import("call/target.zig").mutMessage(compiler.allocator, raw_name);

            return compiler.failAt(loc, .contract, msg);
        }

        const input = options.calls.items(.input)[row];
        var pctx_match: bool = false;

        for (options.pctx_providers) |pp| {
            if (pp.call_idx == row) {
                pctx_match = true;

                break;
            }
        }

        const eff_input = input orelse if (pctx_match) options.calls.items(.dispatch)[row].?.provider_args else null;

        work.row = row;
        work.input = eff_input;
        work.loop_condition = options.calls.items(.loop_condition)[row];
        work.invocation.function_id = id;
        work.invocation.callee = callee;
        work.invocation.store_initializers = options.store_initializers;
        work.invocation.input_omitted = eff_input == null;
        work.invocation.loop = null;
        work.invocation.getters = options.calls.items(.getters)[row];
        work.invocation.callee_suffix = null;
    }

    pub fn lowerLoop(self: *Work, compiler: *Compiler, field: ?u32) Compiler.Error!void {
        const input_type = self.invocation.callee.input_type;

        if (field) |index| {
            self.invocation.loop = .{ .field = index };

            return;
        }

        self.invocation.loop = .{
            .predicate = try compiler.keep(try compiler.loopPredicate(self.loop_condition.?.*, input_type)),
        };
    }

    pub fn rejectLoop(self: *const Work, compiler: *Compiler) Compiler.Error {
        return compiler.failAt(self.loop_condition.?.value_location, .type_mismatch, "Loop requires the same non-void input and output type for its Call");
    }

    pub fn bindGetters(self: *const Work, compiler: *Compiler) Compiler.Error!void {
        const getters = self.invocation.getters;

        if (getters.len == 0) return;

        var buffer: [1024]u8 align(@alignOf(u64)) = undefined;
        var local = std.heap.BufferFirstAllocator.init(&buffer, compiler.binding_allocator);
        var scratch = std.heap.ArenaAllocator.init(local.allocator());

        defer scratch.deinit();

        const rows = try @import("store.zig").GetterScope.plan(scratch.allocator(), getters, null);
        const first = compiler.bindings.len;

        try compiler.bindings.resize(compiler.binding_allocator, first + getters.len);

        @memcpy(compiler.bindings.items(.name)[first..], rows.names);
        @memcpy(std.mem.sliceAsBytes(compiler.bindings.items(.type_id)[first..]), std.mem.sliceAsBytes(rows.values));
    }

    fn wrapArgument(self: *Work, compiler: *Compiler, input: ?*const rx.ast.Attribute) Compiler.Error!bool {
        const id = self.invocation.function_id orelse return false;
        const loc = compiler.inputs.calls.items(.node)[self.row].location;
        const wrapped = try compiler.compileWrappedArgument(id, input, loc, self.invocation.callee.input_type) orelse return false;

        if (self.loop_condition) |condition| {
            return compiler.failAt(condition.value_location, .unsupported, "Calling a function using useContext inside RX <Loop> is not supported");
        }

        self.invocation.input_omitted = false;
        self.invocation.argument = wrapped;

        return true;
    }
    fn tableHasTypeParam(types: ir.TypeTable) bool {
        return std.mem.indexOfScalar(u8, types.kinds, @intFromEnum(ir.TypeTable.Rows.Kind.type_param)) != null;
    }
    fn typeHasTypeParam(temp: std.mem.Allocator, types: ir.TypeTable, root_id: u32) std.mem.Allocator.Error!bool {
        if (!tableHasTypeParam(types)) return false;

        var stack: std.ArrayList(u32) = .empty;
        var seen: std.ArrayList(u32) = .empty;

        defer stack.deinit(temp);
        defer seen.deinit(temp);

        try stack.append(temp, root_id);

        while (stack.pop()) |cur| {
            if (cur >= types.kinds.len) continue;
            if (std.mem.indexOfScalar(u32, seen.items, cur) != null) continue;
            try seen.append(temp, cur);

            const kind: ir.TypeTable.Rows.Kind = @fromBackingInt(types.kinds[cur]);
            const first = types.first[cur];
            const second = types.second[cur];

            switch (kind) {
                .type_param => return true,
                .optional, .list, .set, .vector, .atomic, .aligned_slice, .fixed_array => try stack.append(temp, first),
                .map, .task => try stack.appendSlice(temp, &.{ first, second }),
                .tuple => for (0..second) |k| {
                    if (first + k < types.children.len) try stack.append(temp, types.children[first + k]);
                },
                .object, .tagged_union => for (0..second) |k| {
                    if (first + k < types.field_types.len) {
                        const cid = types.field_types[first + k];

                        if (kind != .tagged_union or cid != 0) try stack.append(temp, cid);
                    }
                },
                else => {},
            }
        }

        return false;
    }

    fn expectedOutputType(compiler: *const Compiler) std.mem.Allocator.Error!?u32 {
        if (compiler.next_binding >= compiler.results.types.len) return null;

        const raw = @backingInt(compiler.results.types[compiler.next_binding]);

        if (raw == @backingInt(frontend.types.scalarId(.void))) return null;
        if (try typeHasTypeParam(compiler.scratch, compiler.types, raw)) return null;

        return raw;
    }
    fn resolveGenericCall(self: *Work, compiler: *Compiler, arg_type: u32, loc: rx.ast.Location) Compiler.Error!struct { input_type: ir.TypeId, output_type: ir.TypeId } {
        const expected_out = try expectedOutputType(compiler);
        var storage = try compiler.takeTypeStorage();

        defer {
            compiler.type_storage = storage;
            compiler.types = storage.view();
        }

        const resolved = try frontend.project.monomorphize.resolveCallSignature(
            compiler.typeAllocator(),
            compiler.scratch,
            &storage,
            @backingInt(self.invocation.callee.input_type),
            @backingInt(self.invocation.callee.output_type),
            arg_type,
            expected_out,
        );

        return switch (resolved) {
            .diagnostic => |diag| compiler.failAt(loc, diag.code, diag.message),
            .concrete => |conc| .{
                .input_type = @fromBackingInt(conc.input_type),
                .output_type = @fromBackingInt(conc.output_type),
            },
        };
    }

    pub fn argument(self: *Work, compiler: *Compiler) Compiler.Error!void {
        const attribute = self.input.?;
        const input_generic = try typeHasTypeParam(compiler.scratch, compiler.types, @backingInt(self.invocation.callee.input_type));
        const output_generic = try typeHasTypeParam(compiler.scratch, compiler.types, @backingInt(self.invocation.callee.output_type));

        if (!input_generic and !output_generic) {
            if (try self.wrapArgument(compiler, attribute)) return;

            const expected = self.invocation.callee.input_type;

            self.invocation.argument = if (@import("project/prepare.zig").CallInputs.input(compiler.inputs.arguments, self.row)) |parsed|
                try compiler.valueParsed(parsed, attribute.*, expected, compiler.retain_metadata)

            else
                try compiler.value(attribute.*, expected, compiler.retain_metadata);

            return;
        }

        const parsed_opt = @import("project/prepare.zig").CallInputs.input(compiler.inputs.arguments, self.row);

        const initial_expected: ?ir.TypeId = if (input_generic) blk: {
            const in_row = compiler.types.get(self.invocation.callee.input_type);

            break :blk if (in_row == .tuple) self.invocation.callee.input_type else null;
        } else self.invocation.callee.input_type;

        var compiled_arg = if (parsed_opt) |parsed|
            try compiler.valueParsed(parsed, attribute.*, initial_expected, compiler.retain_metadata)

        else
            try compiler.value(attribute.*, initial_expected, compiler.retain_metadata);

        const arg_type = @backingInt(compiled_arg.output_type);
        const loc = compiler.inputs.calls.items(.node)[self.row].location;
        const resolved = try self.resolveGenericCall(compiler, arg_type, loc);
        self.invocation.callee.input_type = resolved.input_type;
        self.invocation.callee.output_type = resolved.output_type;
        self.invocation.callee.types = compiler.types;

        if (arg_type != @backingInt(resolved.input_type)) {
            compiled_arg = if (parsed_opt) |parsed|
                try compiler.valueParsed(parsed, attribute.*, resolved.input_type, compiler.retain_metadata)

            else
                try compiler.value(attribute.*, resolved.input_type, compiler.retain_metadata);
        }

        self.invocation.argument = compiled_arg;
    }

    pub fn unit(self: *Work, compiler: *Compiler) Compiler.Error!void {
        const input_generic = try typeHasTypeParam(compiler.scratch, compiler.types, @backingInt(self.invocation.callee.input_type));
        const output_generic = try typeHasTypeParam(compiler.scratch, compiler.types, @backingInt(self.invocation.callee.output_type));
        const node_loc = compiler.inputs.calls.items(.node)[self.row].location;

        if (input_generic or output_generic) {
            const void_id = @backingInt(frontend.types.scalarId(.void));
            const resolved = try self.resolveGenericCall(compiler, void_id, node_loc);
            self.invocation.callee.input_type = resolved.input_type;
            self.invocation.callee.output_type = resolved.output_type;
            self.invocation.callee.types = compiler.types;
        }

        if (try self.wrapArgument(compiler, null)) return;

        self.invocation.argument = try @import("call.zig").unit(compiler.metadataAllocator(), compiler.owner, compiler.types, node_loc);
    }

    pub fn publish(self: *Work, compiler: *Compiler, outputs: *frontend.expressions.BindingStorage, result: Compiler.Result) Compiler.Error!u32 {
        try result.publish(compiler.binding_allocator, outputs);

        self.invocation.out = result.name;

        return compiler.appendCall(self.invocation);
    }
};

pub const Captures = struct {
    const CaptureState = @This();
    allocator: std.mem.Allocator,
    marked: []const bool,
    remaining: usize,
    pub fn observeMapped(self: *CaptureState, expressions: ir.ExpressionTable, mapping: ?[]const u32) std.mem.Allocator.Error!void {
        if (self.remaining == 0 or expressions.count() == 0) return;

        const result = ParallelTask.callTask(self.allocator, "mark", .{
            .kinds = zx.columns.slice(@FieldType(zx.facade.DerefOptional(@FieldType(ParallelTask.Input, "mark")), "kinds"), expressions.kinds),
            .lhs = expressions.lhs,
            .positions = mapping,
            .marked = self.marked,
            .remaining = self.remaining,
            .cursor = 0,
        }) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else unreachable;

        self.marked = result.marked;
        self.remaining = @intCast(result.remaining);
    }
};

pub const ParallelTask = struct {
    const Branch = @import("project/flow.zig").Task;
    const Lowering = @import("program.zig");
    const entry = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxCompileParallelTask", "rx_compile_parallel_task");
    const Input = entry.ValueInput;
    const Prepare = zx.facade.DerefOptional(@FieldType(Input, "prepare"));
    const Tables = zx.facade.DerefOne(@FieldType(Prepare, "tables"));
    const Table = zx.facade.DerefOne(@FieldType(Tables, "base"));
    const ProgramPayload = zx.facade.DerefOptional(@FieldType(Input, "program"));
    const Purity = zx.facade.DerefOne(@FieldType(ProgramPayload, "purity"));
    const Functions = zx.facade.DerefOne(@FieldType(Purity, "functions"));
    const ExternalFunctions = zx.facade.DerefOne(@FieldType(Functions, "external"));

    pub fn PurityBinder(comptime PurityType: type) type {
        const FnTable = zx.facade.DerefOne(@FieldType(PurityType, "functions"));
        const ExtTable = zx.facade.DerefOne(@FieldType(FnTable, "external"));

        return struct {
            prefix: FnTable = undefined,
            prefix_external: ExtTable = undefined,
            tail: FnTable = undefined,
            tail_external: ExtTable = undefined,
            allowed_ext_ids: ?[]const u32 = null,
            pub fn bind(self: *@This(), program: *const ir.Program, suffix: ?*const ir.FunctionTable) PurityType {
                ir.FunctionTable.bind(FnTable, &self.prefix, &self.prefix_external, &program.functions);

                return .{
                    .functions = self.prefix,
                    .suffix = if (suffix) |table| tail: {
                        ir.FunctionTable.bind(FnTable, &self.tail, &self.tail_external, table);

                        break :tail self.tail;
                    } else null,
                    .stores = zx.columns.pointer(@FieldType(PurityType, "stores"), &program.stores),
                    .expressions = zx.columns.pointer(@FieldType(PurityType, "expressions"), &program.expressions),
                    .concurrent = true,
                    .allow_state_writes = null,
                    .allowed_ext_ids = self.allowed_ext_ids,
                };
            }
        };
    }

    const PurityBind = PurityBinder(Purity);

    pub fn compile(parent: *Self, branch: *const Branch, outputs: *frontend.expressions.BindingStorage) Error!u32 {
        var arena = std.heap.ArenaAllocator.init(parent.scratch);
        var buffer: [std.heap.page_size_min / 8]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

        defer arena.deinit();

        const temp = scratch.allocator();
        const environment = frontend.expressions.BindingColumns.view(parent.bindings.slice());
        const offset = branch.node.location.offset;
        const span: zx.Span = .{ .start = offset, .end = offset };

        const prepared = try callTask(temp, "prepare", .{
            .label = .{ .parent = parent.owner, .task = branch.id.? },
            .tables = .{ .base = ir.TypeTable.borrow(Table, parent.types), .delta = ir.TypeTable.borrow(Table, .{}) },
            .names = environment.names,
            .children = @ptrCast(environment.types),
            .facts = parent.nonnull.items,
        });

        if (!prepared.admitted) return fail(parent, branch, .{ .code = .ownership, .span = .{ .start = 0, .end = 0 }, .message = "tasks cannot be placed in tuples" });

        var bindings: frontend.expressions.BindingStorage = .empty;

        try bindings.resize(temp, prepared.scope_types.len);

        @memcpy(bindings.items(.name), environment.names);
        @memcpy(bindings.items(.type_id), @as([]const ir.TypeId, @ptrCast(prepared.scope_types)));

        var reporter: zx.Reporter = .{};
        var types: frontend.types = .{ .allocator = parent.typeAllocator(), .reporter = &reporter, .declarations = &.{}, .items = try parent.takeTypeStorage() };
        var captures: Captures = .{ .allocator = temp, .marked = prepared.marked, .remaining = @intCast(prepared.remaining) };

        var nested: Self = .{
            .allocator = parent.allocator,
            .scratch = parent.scratch,
            .binding_allocator = temp,
            .type_allocator = parent.type_allocator,
            .owner = parent.owner,
            .aliases = parent.aliases,
            .types = types.items.view(),
            .type_storage = types.items,
            .native_modules = parent.native_modules,
            .shared_functions = parent.shared_functions,
            .verified_functions = parent.verified_functions,
            .output_type = parent.tasks[branch.id.?],
            .inputs = parent.inputs,
            .results = parent.results,
            .tasks = parent.tasks,
            .plan = parent.plan,
            .captures = &captures,
            .next_binding = parent.next_binding,
            .unit_input = parent.unit_input,
            .tx_depth = parent.tx_depth,
            .bindings = bindings,
        };

        types.items = .{};

        for (parent.context_identities.items, parent.context_names.items) |ctx_id, ctx_name| try nested.pushContext(ctx_id, ctx_name, 0);

        _ = nested.root(branch.body) catch |err| {
            parent.issue = nested.issue;

            return err;
        };

        parent.next_binding = nested.next_binding;

        const allowed_ext_ids: ?[]const u32 = if (nested.isolated_ref_types.items.len != 0)
            try collectIsolatedRefExts(temp, nested.types, parent.shared_functions, nested.isolated_ref_types.items)
        else
            null;

        if (nested.calls.items.len != 0) {
            const CallsPayload = zx.facade.DerefOptional(@FieldType(Input, "calls"));
            const PurityElem = std.meta.Elem(@FieldType(CallsPayload, "purities"));
            const binds = try temp.alloc(PurityBind, nested.calls.items.len);
            const purities = try temp.alloc(PurityElem, nested.calls.items.len);

            for (nested.calls.items, binds, purities) |*compiled, *bind_slot, *slot| {
                bind_slot.* = .{ .allowed_ext_ids = allowed_ext_ids };
                compiled.callee.types, compiled.argument.types = .{ nested.types, nested.types };
                slot.* = bind_slot.bind(&compiled.callee, compiled.callee_suffix);
            }

            if (!(try callTask(temp, "calls", .{ .purities = purities })).pure) return rejectEffects(parent, branch, span);
        }

        types.items = try nested.takeTypeStorage();

        const captured = try callTask(temp, "capture", .{
            .remaining = captures.remaining,
            .types = @ptrCast(environment.types),
            .parameters = @ptrCast(nested.bindings.items(.type_id)),
            .marked = captures.marked,
        });

        const positions: []const u32 = if (captured.layout) |l| l.positions else &.{};
        const source_types: []const ir.TypeId = if (captured.layout) |l| @ptrCast(l.source_types) else &.{};
        const parameter_types: []const ir.TypeId = if (captured.layout) |l| @ptrCast(l.parameter_types) else &.{};
        const optional_count: usize = if (captured.layout) |l| @intCast(l.optional_count) else 0;
        const selected: Lowering.CaptureParameters = .{ .names = environment.names, .positions = positions, .types = parameter_types };
        const input_type = try makeTuple(parent, branch, &types, selected.types);
        const environment_type = if (optional_count == 0) input_type else try makeTuple(parent, branch, &types, source_types);

        parent.type_storage = types.items;
        parent.types = parent.type_storage.view();

        const lowered = Lowering.lower(parent.allocator, .{
            .owner = prepared.owner,
            .types = parent.types,
            .input_type = input_type,
            .output_type = nested.output_type,
            .captures = selected,
            .calls = nested.calls.items,
            .native_modules = parent.native_modules,
            .shared_functions = parent.shared_functions,
            .flow = &nested.compiled,
            .split_functions = !frontend.checks_internal_ir,
        }) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;

            return fail(parent, branch, .{
                .code = if (err == error.IncompleteFlow or err == error.UnreachableFlow) .return_path else .contract,
                .span = span,
                .message = if (err == error.IncompleteFlow) "every Parallel Task path must return its output" else "Parallel Task expressions cannot be linked",
            });
        };

        var program = lowered.program;
        const suffix_ptr = if (lowered.function_suffix.count() == 0) null else try parent.allocator.create(ir.FunctionTable);

        if (suffix_ptr) |tail| tail.* = lowered.function_suffix;

        var program_purity: PurityBind = .{ .allowed_ext_ids = allowed_ext_ids };

        const checked = try callTask(parent.metadataAllocator(), "program", .{
            .purity = program_purity.bind(&program, suffix_ptr),
            .result_row = parent.next_binding,
            .result_types = @ptrCast(parent.results.types),
            .argument = .{
                .source_types = zx.columns.storage.view([]const u32, source_types),
                .span = .{ .start = span.start, .end = span.end },
                .environment_type = @backingInt(environment_type),
                .parameter_types = zx.columns.storage.view([]const u32, parameter_types),
                .result_type = @backingInt(input_type),
                .symbol_names = program.symbols.names,
            },
        });

        if (!checked.pure) return rejectEffects(parent, branch, span);

        program.output_ownership = frontend.analyzeOwnershipWithSuffix(parent.allocator, program, if (suffix_ptr) |t| t.* else .{}, &reporter) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else fail(parent, branch, reporter.diagnostic.?);

        if (frontend.checks_internal_ir) if (try frontend.validateIrExtending(parent.allocator, program, parent.verified_functions)) |issue| return fail(parent, branch, issue);

        const arg_res = checked.argument.?;
        const control_ptr = try parent.metadataAllocator().create(ir.ControlTable);
        control_ptr.* = zx.columns.view(ir.ControlTable, arg_res.control);

        const argument: ir.Program = .{
            .file_name = parent.owner,
            .types = parent.types,
            .input_type = environment_type,
            .output_type = input_type,
            .symbols = zx.columns.view(ir.SymbolTable, arg_res.symbols),
            .expressions = zx.columns.view(ir.ExpressionTable, arg_res.expressions),
            .body = .{ .control = control_ptr, .root = @fromBackingInt(arg_res.root) },
        };

        if (parent.captures) |outer| try outer.observeMapped(argument.expressions, selected.positions);

        parent.next_binding = @intCast(checked.result_row + 1);
        const result = parent.selectedResult(checked.result_row, checked.visible);

        try result.publish(parent.binding_allocator, outputs);

        return parent.appendCall(.{ .callee = program, .callee_suffix = suffix_ptr, .argument = argument, .out = result.name });
    }
    fn makeTuple(parent: *Self, branch: *const Branch, types: *frontend.types, elems: []const ir.TypeId) Error!ir.TypeId {
        return types.tuple(elems) catch |err|
            if (err == error.OutOfMemory) error.OutOfMemory else fail(parent, branch, types.reporter.diagnostic.?);
    }
    fn fail(parent: *Self, branch: *const Branch, issue: zx.Diagnostic) Error {
        parent.issue = .{ .location = branch.node.location, .issue = issue };

        return error.InvalidFlow;
    }
    fn rejectEffects(parent: *Self, branch: *const Branch, span: zx.Span) Error {
        return fail(parent, branch, .{ .code = .unsupported, .span = span, .message = "Parallel Task requires pure or concurrent computation without writable State capabilities" });
    }
    fn callTask(allocator: std.mem.Allocator, comptime field: []const u8, payload: @FieldType(Input, field)) Error!entry.ValueOutput {
        var req: Input = .{ .prepare = null, .calls = null, .capture = null, .program = null, .mark = null };

        @field(req, field) = payload;

        return entry.executeCanonical(allocator, req) catch |err| return mapFacadeError(err);
    }
    fn collectIsolatedRefExts(temp: std.mem.Allocator, types: ir.TypeTable, fns: ir.FunctionTable, targets: []const u32) std.mem.Allocator.Error![]const u32 {
        var out: std.ArrayList(u32) = .empty;

        for (0..fns.count()) |f| {
            const ext_id = fns.externals[f] orelse continue;

            if (try typeContainsAny(temp, types, fns.input_types[f], targets) or try typeContainsAny(temp, types, fns.output_types[f], targets)) {
                try out.append(temp, ext_id);
            }
        }

        return out.items;
    }
    fn typeContainsAny(temp: std.mem.Allocator, types: ir.TypeTable, root_id: u32, targets: []const u32) std.mem.Allocator.Error!bool {
        var stack: std.ArrayList(u32) = .empty;
        var seen: std.ArrayList(u32) = .empty;

        defer stack.deinit(temp);
        defer seen.deinit(temp);

        try stack.append(temp, root_id);

        while (stack.pop()) |cur| {
            for (targets) |needle| if (cur == needle) return true;
            if (cur >= types.kinds.len) continue;
            if (std.mem.indexOfScalar(u32, seen.items, cur) != null) continue;
            try seen.append(temp, cur);

            const kind: ir.TypeTable.Rows.Kind = @fromBackingInt(types.kinds[cur]);
            const first = types.first[cur];
            const second = types.second[cur];

            switch (kind) {
                .optional, .list, .set, .vector, .atomic, .aligned_slice, .fixed_array => try stack.append(temp, first),
                .map => try stack.appendSlice(temp, &.{ first, second }),
                .tuple, .tagged_union => for (0..second) |k| if (first + k < types.children.len) try stack.append(temp, types.children[first + k]),
                .object => for (0..second) |k| if (first + k < types.field_types.len) try stack.append(temp, types.field_types[first + k]),
                .type_param, .type_template => {},
                else => {},
            }
        }

        return false;
    }
};
