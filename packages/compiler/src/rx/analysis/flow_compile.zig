const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
const zx = @import("zx");
const ir = zx.ir;
const Module = @import("module.zig");
const Prepared = @import("project/flow.zig");
const Flow = @import("program.zig").Flow;
const expression = @import("expression.zig");

pub const ContextBinding = struct {
    identity: []const u8,
    name: []const u8,
    binding_depth: usize,
};

const Self = @This();
pub const Error = rx.HostError || error{InvalidFlow};

allocator: std.mem.Allocator,
scratch: std.mem.Allocator,
binding_allocator: std.mem.Allocator,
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
context_scope: std.ArrayList(ContextBinding) = .empty,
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

    return self.failAt(self.inputs.calls.items(.node)[index].location, .unsupported, "Parallel branches require pure or concurrent functions without writable Store capabilities");
}

pub fn checkParallelGroup(self: *Self, first_call: usize, unit: Prepared.Unit) Error!void {
    const calls_slice = self.calls.items[first_call..];

    if (calls_slice.len > 128) {
        const uses_state = for (calls_slice) |c| {
            if (c.callee.stores.paths.len > 0) break true;
        } else false;

        if (uses_state) {
            const loc = if (unit.count == 0)
                self.inputs.calls.items(.node)[0].location

            else switch (self.plan.kinds[@min(unit.first + 128, unit.first + unit.count - 1)]) {
                .Call => self.inputs.calls.items(.node)[self.plan.items[@min(unit.first + 128, unit.first + unit.count - 1)]].location,
                .ParallelTask => self.plan.tasks[self.plan.items[@min(unit.first + 128, unit.first + unit.count - 1)]].node.location,
                else => self.inputs.calls.items(.node)[0].location,
            };

            return self.failAt(loc, .contract, "Parallel branch count exceeds MAX_READER_SLOTS (128)");
        }
    }

    if (calls_slice.len == 0 or (self.tx_depth == 0 and calls_slice.len < 2)) return;

    if (!for (calls_slice) |c| {
        if (std.mem.indexOfScalar(bool, c.callee.stores.writable, true) != null) break true;
    } else false) return;

    const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxCheckParallelRoots", "rx_check_parallel_roots");
    var arena = std.heap.ArenaAllocator.init(self.scratch);

    defer arena.deinit();

    const branches = try arena.allocator().alloc(std.meta.Elem(@FieldType(rule.ValueInput, "branches")), calls_slice.len);

    for (calls_slice, branches) |c, *dst| dst.* = .{ .paths = c.callee.stores.paths, .readable = c.callee.stores.readable, .writable = c.callee.stores.writable };

    const res = rule.executeCanonical(arena.allocator(), .{ .in_transaction = self.tx_depth > 0, .branches = branches }) catch |err| return @import("project/mixed/ahead.zig").Preparation.mapFacadeError(@as(anyerror, err));

    if (!res.ok) {
        const idx = if (unit.count == 0) 0 else @min(unit.first + res.error_branch_idx, unit.first + unit.count - 1);

        const loc = if (unit.count == 0) self.inputs.calls.items(.node)[0].location else switch (self.plan.kinds[idx]) {
            .Call => self.inputs.calls.items(.node)[self.plan.items[idx]].location,
            .ParallelTask => self.plan.tasks[self.plan.items[idx]].node.location,
            else => self.inputs.calls.items(.node)[0].location,
        };

        return self.failAt(loc, if (std.mem.eql(u8, res.error_code, "contract")) .contract else .unsupported, try self.allocator.dupe(u8, res.error_message));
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
    var parsed = try @import("expression.zig").Attribute.parseBorrowed(self.scratch, attribute, self.owner);

    defer parsed.deinit();

    return self.compileValue(&parsed, attribute, expected, retain, null, false, null, null);
}

pub fn caseLabel(self: *Self, attribute: rx.ast.Attribute, expected: zx.ir.TypeId, union_tag_label: bool) Error!zx.ir.Program {
    var parsed = try @import("expression.zig").Attribute.parseBorrowed(self.scratch, attribute, self.owner);

    defer parsed.deinit();

    return self.compileValue(&parsed, attribute, expected, false, null, union_tag_label, null, null);
}

pub fn valueParsed(self: *Self, parsed: *const frontend.ExpressionInput.Result, attribute: rx.ast.Attribute, expected: ?zx.ir.TypeId, retain: bool) Error!zx.ir.Program {
    return self.compileValue(parsed, attribute, expected, retain, null, false, null, null);
}

pub fn loopPredicate(self: *Self, attribute: rx.ast.Attribute, state: zx.ir.TypeId) Error!zx.ir.Program {
    var parsed = try @import("expression.zig").Attribute.parseBorrowed(self.scratch, attribute, self.owner);

    defer parsed.deinit();

    return self.compileValue(&parsed, attribute, frontend.types.scalarId(.bool), false, state, false, null, null);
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
        .type_allocator = self.allocator,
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
    var types: frontend.types = .{ .allocator = self.allocator, .reporter = &reporter, .declarations = &.{}, .items = try self.takeTypeStorage() };

    const id = types.tuple(elems) catch |err| {
        self.type_storage, self.types = .{ types.items, types.items.view() };

        return if (err == error.OutOfMemory) error.OutOfMemory else self.failAt(loc, .contract, reporter.diagnostic.?.message);
    };

    self.type_storage, self.types = .{ types.items, types.items.view() };

    return id;
}

pub fn takeTypeStorage(self: *Self) zx.HostError!zx.ir.TypeStorage {
    try self.ensureTypeStorage();

    const storage = self.type_storage;

    self.type_storage = .{};

    return storage;
}

fn ensureTypeStorage(self: *Self) zx.HostError!void {
    if (viewed(self.type_storage, self.types)) return;

    self.type_storage = try frontend.type_table.columns(self.allocator, self.types);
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

pub fn metadataAllocator(self: *const Self) std.mem.Allocator {
    return if (self.retain_metadata) self.allocator else self.binding_allocator;
}

pub fn resolveContextBinding(self: *const Self, identity: []const u8) ?[]const u8 {
    var i = self.context_scope.items.len;

    while (i > 0) {
        i -= 1;

        if (std.mem.eql(u8, self.context_scope.items[i].identity, identity)) {
            return self.context_scope.items[i].name;
        }
    }

    return null;
}

pub fn pushContext(self: *Self, identity: []const u8, name: []const u8, binding_depth: usize) std.mem.Allocator.Error!void {
    try self.context_scope.append(self.binding_allocator, .{
        .identity = identity,
        .name = name,
        .binding_depth = binding_depth,
    });
}

pub fn shrinkContextScope(self: *Self, binding_len: usize) void {
    while (self.context_scope.items.len > 0) {
        const top = self.context_scope.items[self.context_scope.items.len - 1];

        if (top.binding_depth <= binding_len) break;

        _ = self.context_scope.pop();
    }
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
    const resolved, const ctx_u32, const ctx_syms = .{ try a.alloc([]const u8, ctxs.len), try a.alloc(u32, ctxs.len), try a.alloc(u32, ctxs.len) };

    for (ctxs, resolved) |req, *slot| slot.* = self.resolveContextBinding(req.identity) orelse return self.failAt(node_loc, .capability, "missing Context Provider for call");

    const extra_req = (try @import("expression.zig").Scope.resolveContexts(a, resolved, self.bindings.items(.name), self.bindings.items(.type_id), ctx_u32, ctx_syms)) orelse return self.failAt(node_loc, .capability, "missing Context Provider for call");
    const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxBuildWrappedArgIr", "rx_build_wrapped_arg_ir");
    const expr_loc = if (orig_attr) |attr| attr.value_location else node_loc;
    const backing = if (self.retain_metadata) self.allocator else self.binding_allocator;
    const expected_fields: []const []const u8 = if (meta.wrap_kind == .struct_wrap) self.types.get(expected).object.names else &.{};
    const has_existing = !orig_void and meta.wrap_kind != .direct_wrap;
    var orig_prog: ir.Program = undefined;
    var obs_pos: ?[]const u32 = null;
    var res_payload: usize = 0;
    var fresh_names: []const []const u8 = &.{};
    var fresh_types: []const u32 = &.{};

    const u_syms = if (has_existing) blk: {
        var parsed = try @import("expression.zig").Attribute.parseBorrowed(self.scratch, orig_attr.?.*, self.owner);

        defer parsed.deinit();

        orig_prog = try self.compileValue(&parsed, orig_attr.?.*, orig_in, self.retain_metadata, null, false, extra_req, .{ .alloc = a, .out = &obs_pos });

        const root_blk = @backingInt(orig_prog.body.root.?);

        res_payload = orig_prog.body.control.statement_payloads[orig_prog.body.control.block_first[root_blk] + orig_prog.body.control.block_count[root_blk] - 1];

        break :blk @as(?u32, orig_prog.body.control.results[res_payload].?);
    } else blk: {
        const sel = try @import("expression.zig").Scope.selectWithExtra(a, null, .{}, &.{}, extra_req);
        fresh_names, fresh_types, obs_pos = .{ sel.bindings.names, @ptrCast(sel.bindings.types), sel.positions };

        orig_prog.input_type = try self.internTuple(sel.bindings.types, node_loc);

        break :blk null;
    };

    const ExistingArg = zx.facade.DerefOptional(@FieldType(rule.ValueInput, "existing"));
    const res = rule.executeCanonical(backing, .{ .wrap_kind = @fromBackingInt(@backingInt(meta.wrap_kind)), .expected = @backingInt(expected), .expected_field_names = expected_fields, .span_start = expr_loc.offset, .span_end = expr_loc.offset, .ctx_sym_ids = ctx_syms, .ctx_types = ctx_u32, .existing = if (u_syms) |oe| .{ .orig_expr = oe, .expressions = zx.columns.view(@FieldType(ExistingArg, "expressions"), orig_prog.expressions) } else null, .fresh = if (has_existing) null else .{ .env_type = @backingInt(orig_prog.input_type), .names = fresh_names, .types = fresh_types } }) catch |err| return @import("project/mixed/ahead.zig").Preparation.mapFacadeError(@as(anyerror, err));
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
        const callee = try @import("project/mixed/state.zig").programView(compiler.metadataAllocator(), base.at(@backingInt(id)), id, base, options.types, options.native_modules);
        const input = options.calls.items(.input)[row];

        work.row = row;
        work.input = input;
        work.loop_condition = options.calls.items(.loop_condition)[row];
        work.invocation.function_id = id;
        work.invocation.callee = callee;
        work.invocation.store_initializers = options.store_initializers;
        work.invocation.input_omitted = input == null;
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

    pub fn argument(self: *Work, compiler: *Compiler) Compiler.Error!void {
        const attribute = self.input.?;
        const expected = self.invocation.callee.input_type;

        if (self.invocation.function_id) |fn_id| {
            if (try compiler.compileWrappedArgument(fn_id, attribute, compiler.inputs.calls.items(.node)[self.row].location, expected)) |wrapped| {
                if (self.loop_condition != null) {
                    return compiler.failAt(self.loop_condition.?.value_location, .unsupported, "Calling a function using useContext inside RX <Loop> is not supported");
                }

                self.invocation.input_omitted = false;
                self.invocation.argument = wrapped;

                return;
            }
        }

        self.invocation.argument = if (@import("project/prepare.zig").CallInputs.input(compiler.inputs.arguments, self.row)) |parsed|
            try compiler.valueParsed(parsed, attribute.*, expected, compiler.retain_metadata)

        else
            try compiler.value(attribute.*, expected, compiler.retain_metadata);
    }

    pub fn unit(self: *Work, compiler: *Compiler) Compiler.Error!void {
        const node_loc = compiler.inputs.calls.items(.node)[self.row].location;

        if (self.invocation.function_id) |fn_id| {
            if (try compiler.compileWrappedArgument(fn_id, null, node_loc, self.invocation.callee.input_type)) |wrapped| {
                if (self.loop_condition != null) {
                    return compiler.failAt(self.loop_condition.?.value_location, .unsupported, "Calling a function using useContext inside RX <Loop> is not supported");
                }

                self.invocation.input_omitted = false;
                self.invocation.argument = wrapped;

                return;
            }
        }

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

    const PurityBind = struct {
        purity: Purity = undefined,
        prefix: Functions = undefined,
        prefix_external: ExternalFunctions = undefined,
        tail: Functions = undefined,
        tail_external: ExternalFunctions = undefined,
        fn bind(self: *@This(), program: *const ir.Program, suffix: ?*const ir.FunctionTable) Purity {
            ir.FunctionTable.bind(Functions, &self.prefix, &self.prefix_external, &program.functions);

            self.purity = .{
                .functions = self.prefix,
                .suffix = if (suffix) |table| tail: {
                    ir.FunctionTable.bind(Functions, &self.tail, &self.tail_external, table);

                    break :tail self.tail;
                } else null,
                .stores = zx.columns.pointer(@FieldType(Purity, "stores"), &program.stores),
                .expressions = zx.columns.pointer(@FieldType(Purity, "expressions"), &program.expressions),
                .concurrent = true,
                .allow_state_writes = null,
            };

            return self.purity;
        }
    };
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
        var types: frontend.types = .{ .allocator = parent.allocator, .reporter = &reporter, .declarations = &.{}, .items = try parent.takeTypeStorage() };
        var captures: Captures = .{ .allocator = temp, .marked = prepared.marked, .remaining = @intCast(prepared.remaining) };
        var nested_context_scope: std.ArrayList(ContextBinding) = .empty;

        for (parent.context_scope.items) |entry_ctx| {
            try nested_context_scope.append(temp, .{
                .identity = entry_ctx.identity,
                .name = entry_ctx.name,
                .binding_depth = 0,
            });
        }

        var nested: Self = .{
            .allocator = parent.allocator,
            .scratch = parent.scratch,
            .binding_allocator = temp,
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
            .context_scope = nested_context_scope,
        };

        types.items = .{};

        _ = nested.root(branch.body) catch |err| {
            parent.issue = nested.issue;

            return err;
        };

        parent.next_binding = nested.next_binding;

        if (nested.calls.items.len != 0) {
            const CallsPayload = zx.facade.DerefOptional(@FieldType(Input, "calls"));
            const PurityElem = std.meta.Elem(@FieldType(CallsPayload, "purities"));
            const binds = try temp.alloc(PurityBind, nested.calls.items.len);
            const purities = try temp.alloc(PurityElem, nested.calls.items.len);

            for (nested.calls.items, binds, purities) |*compiled, *bind_slot, *slot| {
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
        const input_type = types.tuple(selected.types) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else fail(parent, branch, reporter.diagnostic.?);

        const environment_type = if (optional_count != 0)
            types.tuple(source_types) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else fail(parent, branch, reporter.diagnostic.?)

        else
            input_type;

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

        const suffix_ptr: ?*const ir.FunctionTable = if (lowered.function_suffix.count() != 0) blk: {
            const tail = try parent.allocator.create(ir.FunctionTable);
            tail.* = lowered.function_suffix;

            break :blk tail;
        } else null;

        var program_purity: PurityBind = .{};
        const ArgField = @FieldType(ProgramPayload, "argument");
        const ArgPayload = zx.facade.DerefOne(ArgField);
        const SpanField = @FieldType(ArgPayload, "span");
        const span_val: zx.facade.DerefOne(SpanField) = .{ .start = span.start, .end = span.end };

        const arg_val: ArgPayload = .{
            .source_types = zx.columns.storage.view([]const u32, source_types),
            .span = span_val,
            .environment_type = @backingInt(environment_type),
            .parameter_types = zx.columns.storage.view([]const u32, parameter_types),
            .result_type = @backingInt(input_type),
            .symbol_names = program.symbols.names,
        };

        const prog_val: ProgramPayload = .{
            .purity = program_purity.bind(&program, suffix_ptr),
            .result_row = parent.next_binding,
            .result_types = @ptrCast(parent.results.types),
            .argument = arg_val,
        };

        const checked = try callTask(parent.metadataAllocator(), "program", prog_val);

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
    fn fail(parent: *Self, branch: *const Branch, issue: zx.Diagnostic) Error {
        parent.issue = .{ .location = branch.node.location, .issue = issue };

        return error.InvalidFlow;
    }
    fn rejectEffects(parent: *Self, branch: *const Branch, span: zx.Span) Error {
        return fail(parent, branch, .{ .code = .unsupported, .span = span, .message = "Parallel Task requires pure or concurrent computation without writable Store capabilities" });
    }
    fn callTask(allocator: std.mem.Allocator, comptime field: []const u8, payload: @FieldType(Input, field)) Error!entry.ValueOutput {
        var req: Input = .{ .prepare = null, .calls = null, .capture = null, .program = null, .mark = null };

        @field(req, field) = payload;

        return entry.executeCanonical(allocator, req) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => error.OutOfMemory,
            error.IntegerOverflow, error.Overflow, error.TableFull => error.InternalOverflow,
            else => unreachable,
        };
    }
};
