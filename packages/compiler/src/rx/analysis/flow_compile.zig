const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
const zx = @import("zx");
const ir = zx.ir;
const generated = @import("rx_options").generated_graph;
const Module = @import("module.zig");
const Prepared = @import("project/flow.zig");
const Flow = @import("program.zig").Flow;
const expression = @import("expression.zig");
const Self = @This();
pub const Error = std.mem.Allocator.Error || error{InvalidFlow};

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
issue: ?expression.Diagnostic = null,
pub fn root(self: *Self, sequence: Prepared.Unit) Error!u32 {
    return @import("flow_compile/traversal.zig").run(self, sequence);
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
    if (try frontend.isParallelSafe(self.allocator, self.calls.items[id].callee)) return;

    const location = self.inputs.calls.items(.node)[index].location;

    self.issue = .{ .location = location, .issue = .{ .code = .unsupported, .span = .{ .start = location.offset, .end = location.offset }, .message = "Parallel branches require pure functions without Store capabilities or native external calls" } };

    return error.InvalidFlow;
}

pub fn keep(self: *Self, program: zx.ir.Program) std.mem.Allocator.Error!*const zx.ir.Program {
    const result = try self.binding_allocator.create(zx.ir.Program);

    result.* = program;

    return result;
}

pub fn value(self: *Self, attribute: rx.ast.Attribute, expected: ?zx.ir.TypeId, retain: bool) Error!zx.ir.Program {
    var parsed = try @import("expression.zig").Attribute.parseBorrowed(self.scratch, attribute, self.owner);

    defer parsed.deinit();

    return self.valueParsed(&parsed, attribute, expected, retain);
}

pub fn valueParsed(self: *Self, parsed: *const frontend.ExpressionInput.Result, attribute: rx.ast.Attribute, expected: ?zx.ir.TypeId, retain: bool) Error!zx.ir.Program {
    return self.compileValue(parsed, attribute, expected, retain, null);
}

pub fn loopPredicate(self: *Self, attribute: rx.ast.Attribute, state: zx.ir.TypeId) Error!zx.ir.Program {
    var parsed = try @import("expression.zig").Attribute.parseBorrowed(self.scratch, attribute, self.owner);

    defer parsed.deinit();

    return self.compileValue(&parsed, attribute, frontend.types.scalarId(.bool), false, state);
}

fn compileValue(self: *Self, parsed: *const frontend.ExpressionInput.Result, attribute: rx.ast.Attribute, expected: ?zx.ir.TypeId, retain: bool, loop_state: ?zx.ir.TypeId) Error!zx.ir.Program {
    try self.ensureTypeStorage();

    var arena = std.heap.ArenaAllocator.init(self.scratch);
    var buffer: [std.heap.page_size_min / 8]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

    defer arena.deinit();

    const bindings: frontend.expressions.BindingColumns = if (loop_state) |state|
        .{ .names = &.{"$in"}, .types = &.{state} }

    else
        frontend.expressions.BindingColumns.view(self.bindings.slice());

    const facts = if (loop_state == null) self.nonnull.items else &.{};
    const scope = try @import("expression.zig").Scope.select(scratch.allocator(), parsed, bindings, facts);
    const backing = if (retain) self.allocator else self.binding_allocator;

    const compiled = try expression.compileParsed(backing, parsed, attribute, .{
        .types = self.types,
        .borrow_types = true,
        .type_storage = &self.type_storage,
        .type_allocator = self.allocator,
        .native_modules = self.native_modules,
        .borrow_native_modules = true,
        .alias_columns = self.aliases,
        .binding_columns = scope.bindings,
        .nonnull_bindings = facts,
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
        if (self.captures) |captures| captures.observeMapped(program.expressions.references, scope.positions);
    }

    return program;
}

pub fn takeTypeStorage(self: *Self) std.mem.Allocator.Error!zx.ir.TypeStorage {
    try self.ensureTypeStorage();

    const storage = self.type_storage;

    self.type_storage = .{};

    return storage;
}

fn ensureTypeStorage(self: *Self) std.mem.Allocator.Error!void {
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

pub fn call(self: *Self, row: u32, outputs: *frontend.expressions.BindingStorage) Error!u32 {
    const count = self.bindings.len;
    var work: Call = undefined;

    try Call.prepare(self, row, &work);
    try work.bindGetters(self);

    if (work.input != null) {
        try work.argument(self);
    } else {
        try work.unit(self);
    }

    self.bindings.len = count;

    return work.publish(self, outputs, self.seedResult());
}

pub const Result = struct {
    name: ?[]const u8,
    type_id: zx.ir.TypeId,
    pub fn publish(self: Result, allocator: std.mem.Allocator, outputs: *frontend.expressions.BindingStorage) std.mem.Allocator.Error!void {
        const name = self.name orelse return;

        try outputs.append(allocator, .{ .name = name, .type_id = self.type_id });
    }
};

pub fn seedResult(self: *Self) Result {
    const row = self.next_binding;

    self.next_binding += 1;

    return self.selectedResult(row, self.results.types[row] != frontend.types.scalarId(.void));
}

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

        if (comptime !generated) try work.seedLoop(compiler);
    }

    pub fn lowerLoop(self: *Work, compiler: *Compiler, field: ?u32) Compiler.Error!void {
        const input_type = self.invocation.callee.input_type;

        if (field) |index| {
            const name = compiler.types.get(input_type).object.names[index];

            if (std.zig.Token.getKeyword(name) == null) {
                self.invocation.loop = .{ .field = index };

                return;
            }
        }

        self.invocation.loop = .{
            .predicate = try compiler.keep(try compiler.loopPredicate(self.loop_condition.?.*, input_type)),
        };
    }

    pub fn rejectLoop(self: *const Work, compiler: *Compiler) Compiler.Error {
        const location = self.loop_condition.?.value_location;

        compiler.issue = .{ .location = location, .issue = .{
            .code = .type_mismatch,
            .span = .{ .start = location.offset, .end = location.offset },
            .message = "Loop requires the same non-void input and output type for its Call",
        } };

        return error.InvalidFlow;
    }

    fn seedLoop(self: *Work, compiler: *Compiler) Compiler.Error!void {
        const predicate = self.loop_condition orelse return;
        const callee = self.invocation.callee;

        if (callee.input_type != callee.output_type or callee.input_type == frontend.types.scalarId(.void)) {
            return self.rejectLoop(compiler);
        }

        const text = std.mem.trim(u8, predicate.value, " \t\r\n");
        const prefix = "$in.";

        if (std.mem.startsWith(u8, text, prefix)) {
            const name = text[prefix.len..];
            const input_shape = compiler.types.get(callee.input_type);

            if (std.zig.isValidId(name) and input_shape == .object) {
                const boolean = @backingInt(frontend.types.scalarId(.bool));

                for (input_shape.object.names, input_shape.object.types, 0..) |field, type_id, index| {
                    if (type_id == boolean and std.mem.eql(u8, field, name)) {
                        self.invocation.loop = .{ .field = @intCast(index) };

                        return;
                    }
                }
            }
        }

        return self.lowerLoop(compiler, null);
    }

    pub fn bindGetters(self: *const Work, compiler: *Compiler) Compiler.Error!void {
        try @import("store/references.zig").Bindings.typed(&compiler.bindings, compiler.binding_allocator, self.invocation.getters);
    }

    pub fn argument(self: *Work, compiler: *Compiler) Compiler.Error!void {
        const attribute = self.input.?;
        const expected = self.invocation.callee.input_type;

        self.invocation.argument = if (@import("project/prepare.zig").CallInputs.input(compiler.inputs.arguments, self.row)) |parsed|
            try compiler.valueParsed(parsed, attribute.*, expected, compiler.retain_metadata)

        else
            try compiler.value(attribute.*, expected, compiler.retain_metadata);
    }

    pub fn unit(self: *Work, compiler: *Compiler) Compiler.Error!void {
        self.invocation.argument = try @import("call.zig").unit(compiler.metadataAllocator(), compiler.owner, compiler.types, compiler.inputs.calls.items(.node)[self.row].location);
    }

    pub fn publish(self: *Work, compiler: *Compiler, outputs: *frontend.expressions.BindingStorage, result: Compiler.Result) Compiler.Error!u32 {
        try result.publish(compiler.binding_allocator, outputs);

        self.invocation.out = result.name;

        return compiler.appendCall(self.invocation);
    }
};

pub const Captures = struct {
    const CaptureState = @This();
    const mark = if (generated) @import("generated_rx_task_capture_mark") else void;
    const Marked = if (generated) @FieldType(@typeInfo(@TypeOf(mark.executeState)).@"fn".param_types[1].?, "marked") else []bool;

    marked: Marked,
    remaining: usize,
    pub fn init(allocator: std.mem.Allocator, types: []const zx.ir.TypeId) std.mem.Allocator.Error!CaptureState {
        if (comptime generated) {
            const rule = @import("generated_rx_task_capture_init");

            const marked = rule.executeState(allocator, .{ .items = @ptrCast(types), .storage = .plain }) catch |err| switch (@as(anyerror, err)) {
                error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
                else => unreachable,
            };

            return .{ .marked = marked, .remaining = types.len };
        }

        const marked = try allocator.alloc(bool, types.len);

        @memset(marked, false);

        return .{ .marked = marked, .remaining = types.len };
    }
    pub fn observeMapped(self: *CaptureState, references: []const u32, mapping: ?[]const u32) void {
        if (self.remaining == 0 or references.len == 0) return;

        if (comptime !generated) {
            for (references) |symbol| {
                if (symbol == 0) continue;

                const index = symbol - 1;
                const position = if (mapping) |mapped| if (index < mapped.len) mapped[index] else continue else index;

                if (position >= self.marked.len) continue;

                if (!self.marked[position]) {
                    self.marked[position] = true;
                    self.remaining -= 1;
                }

                if (self.remaining == 0) break;
            }

            return;
        }

        var empty = std.heap.FixedBufferAllocator.init(&.{});

        const result = mark.executeState(empty.allocator(), .{
            .references = .{ .items = references, .storage = .plain },
            .positions = if (mapping) |items| .{ .items = items, .storage = .plain } else null,
            .marked = self.marked,
            .remaining = self.remaining,
            .cursor = 0,
        }) catch unreachable;

        std.debug.assert(result.marked.items.ptr == self.marked.items.ptr);

        self.marked = result.marked;
        self.remaining = @intCast(result.remaining);
    }
    pub fn seedPositions(self: CaptureState, allocator: std.mem.Allocator) std.mem.Allocator.Error![]const u32 {
        const count = self.marked.len - self.remaining;
        const selected = try allocator.alloc(u32, count);
        var written: usize = 0;

        for (self.marked, 0..) |marked, index| {
            if (!marked) continue;

            selected[written] = @intCast(index);
            written += 1;
        }

        return selected;
    }
    pub const Layout = struct {
        const Expressions = @import("frontend").expressions;
        const LayoutType = @This();

        positions: []const u32 = &.{},
        source_types: []const ir.TypeId = &.{},
        parameter_types: []const ir.TypeId = &.{},
        elements: []const ir.ExprId = &.{},
        optional_count: usize = 0,
        fn seedPlan(allocator: std.mem.Allocator, types: []const ir.TypeId, captures: *const CaptureState, parameters: []const ir.TypeId) std.mem.Allocator.Error!LayoutType {
            const count = types.len - captures.remaining;

            if (count == 0) return .{};
            if (count > (std.math.maxInt(u32) - 1) / 3) return error.OutOfMemory;

            const positions = try captures.seedPositions(allocator);

            return @import("task_captures/layout/seed.zig").plan(allocator, types, positions, parameters);
        }
        pub fn scope(allocator: std.mem.Allocator, types: ir.TypeTable, bindings: Expressions.BindingColumns, facts: []const []const u8) std.mem.Allocator.Error!Expressions.BindingStorage {
            var selected: Expressions.BindingStorage = .empty;

            try selected.resize(allocator, bindings.names.len);

            @memcpy(selected.items(.name), bindings.names);

            const selected_types = selected.items(.type_id);

            if (facts.len == 0 or bindings.names.len == 0) {
                @memcpy(selected_types, bindings.types);

                return selected;
            }

            if (comptime !generated) {
                @import("task_captures/layout/seed.zig").narrow(types, bindings, facts, selected_types);

                return selected;
            }

            const rule = @import("generated_rx_task_capture_narrow");
            const Input = std.meta.Child(rule.Input);
            var arena = std.heap.ArenaAllocator.init(allocator);

            defer arena.deinit();

            var buffer: [512]u8 = undefined;
            var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

            const input: Input = .{
                .names = bindings.names,
                .types = @ptrCast(bindings.types),
                .kinds = types.kinds,
                .children = types.first,
                .facts = facts,
            };

            const narrowed = zx.columns.invoke(rule.executeValue, scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
                error.OutOfMemory => return error.OutOfMemory,
                else => unreachable,
            };

            @memcpy(selected_types, @as([]const ir.TypeId, @ptrCast(narrowed)));

            return selected;
        }
    };
};

pub const ParallelTask = struct {
    const Branch = @import("project/flow.zig").Task;
    const Layout = Captures.Layout;
    const CaptureSource = @import("program/capture/source.zig");
    const Work = struct {
        parent: *Self,
        branch: *const Branch,
        outputs: *frontend.expressions.BindingStorage,
        temporary: std.mem.Allocator,
        environment: frontend.expressions.BindingColumns,
        reporter: zx.Reporter = .{},
        types: frontend.types = undefined,
        captures: Captures = undefined,
        nested: Self = undefined,
        selected: CaptureSource.Parameters = undefined,
        layout: Layout = undefined,
        input_type: zx.ir.TypeId = undefined,
        environment_type: zx.ir.TypeId = undefined,
        program: zx.ir.Program = undefined,
        suffix: ?*const zx.ir.FunctionTable = null,
        argument: zx.ir.Program = undefined,
        fn bind(self: *Work) Error!void {
            const parent = self.parent;
            const temporary = self.temporary;
            const children = self.environment.types;

            self.types = .{
                .allocator = parent.allocator,
                .reporter = &self.reporter,
                .declarations = &.{},
                .items = try parent.takeTypeStorage(),
            };

            const output_type = parent.tasks[self.branch.id.?];

            self.captures = try Captures.init(temporary, children);

            self.nested = .{
                .allocator = parent.allocator,
                .scratch = parent.scratch,
                .binding_allocator = temporary,
                .owner = parent.owner,
                .aliases = parent.aliases,
                .types = self.types.items.view(),
                .type_storage = self.types.items,
                .native_modules = parent.native_modules,
                .shared_functions = parent.shared_functions,
                .verified_functions = parent.verified_functions,
                .output_type = output_type,
                .inputs = parent.inputs,
                .results = parent.results,
                .tasks = parent.tasks,
                .plan = parent.plan,
                .captures = &self.captures,
                .next_binding = parent.next_binding,
                .unit_input = parent.unit_input,
                .bindings = try Layout.scope(temporary, self.types.items.view(), self.environment, parent.nonnull.items),
            };

            self.types.items = .{};
        }
        fn rejectCapture(self: *Work) Error {
            return self.fail(.{
                .code = .ownership,
                .span = .{ .start = 0, .end = 0 },
                .message = "tasks cannot be placed in tuples",
            });
        }
        fn span(self: *const Work) zx.Span {
            const offset = self.branch.node.location.offset;

            return .{ .start = offset, .end = offset };
        }
        fn fail(self: *Work, issue: zx.Diagnostic) Error {
            self.parent.issue = .{ .location = self.branch.node.location, .issue = issue };

            return error.InvalidFlow;
        }
        fn rejectEffects(self: *Work) Error {
            return self.fail(.{
                .code = .unsupported,
                .span = self.span(),
                .message = "Parallel Task requires pure computation without Store access or native external calls",
            });
        }
        fn diagnostic(self: *Work, err: anyerror) Error {
            return if (err == error.OutOfMemory) error.OutOfMemory else self.fail(self.reporter.diagnostic.?);
        }
        fn publish(self: *Work, result: Result) Error!u32 {
            try result.publish(self.parent.binding_allocator, self.outputs);

            return self.parent.appendCall(.{
                .callee = self.program,
                .callee_suffix = self.suffix,
                .argument = self.argument,
                .out = result.name,
            });
        }
    };
    pub fn compile(parent: *Self, branch: *const Branch, outputs: *frontend.expressions.BindingStorage) Error!u32 {
        var arena = std.heap.ArenaAllocator.init(parent.scratch);
        var buffer: [std.heap.page_size_min / 8]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

        defer arena.deinit();

        var work: Work = .{
            .parent = parent,
            .branch = branch,
            .outputs = outputs,
            .temporary = scratch.allocator(),
            .environment = frontend.expressions.BindingColumns.view(parent.bindings.slice()),
        };

        if (comptime generated) {
            const entry = @import("generated_rx_compile_parallel_task");
            const Input = std.meta.Child(entry.Input);
            const Tables = std.meta.Child(@FieldType(Input, "tables"));
            const Table = std.meta.Child(@FieldType(Tables, "base"));
            const base = ir.TypeTable.borrow(Table, parent.types);
            const delta = ir.TypeTable.borrow(Table, .{});
            const input: Input = .{ .result_types = @ptrCast(parent.results.types), .tables = &.{ .base = &base, .delta = &delta }, .children = @ptrCast(work.environment.types) };
            const Store = std.meta.Child(@FieldType(entry.zx_pending, "store_0"));
            const CaptureInput = std.meta.Child(std.meta.Child(@FieldType(std.meta.Child(Store), "capture")));

            var snapshot: std.meta.Child(Store) = .{
                .step = .CompileBody,
                .row = null,
                .visible = null,
                .result_row = 0,
                .capture = null,
                .layout = null,
                .id = 0,
            };

            var store: Store = &snapshot;

            const Host = struct {
                work: *Work,
                snapshot: *std.meta.Child(Store),
                store_0: *Store,
                capture: CaptureInput = undefined,
                pub fn commit(host: *@This(), pending: anytype) Error!void {
                    const effect = pending.store_0 orelse return;
                    const task = host.work;

                    switch (effect.step) {
                        .Bind => try task.bind(),
                        .RejectCapture => return task.rejectCapture(),
                        .ReadCaptures => {
                            task.types.items = try task.nested.takeTypeStorage();
                            const count = task.environment.types.len - task.captures.remaining;

                            if (count > (std.math.maxInt(u32) - 1) / 3) return error.OutOfMemory;

                            host.capture = .{
                                .count = count,
                                .types = @ptrCast(task.environment.types),
                                .parameters = @ptrCast(task.nested.bindings.items(.type_id)),
                                .marked = task.captures.marked.items,
                            };

                            host.snapshot.capture = if (count == 0) null else &host.capture;
                        },
                        .CompileBody => {
                            try compileBody(task);

                            host.snapshot.result_row = task.parent.next_binding;
                        },
                        .CheckCalls => try checkCalls(task),
                        .Capture => {
                            const layout: Layout = if (effect.layout) |result| .{
                                .positions = result.positions,
                                .source_types = @ptrCast(result.source_types),
                                .parameter_types = @ptrCast(result.parameter_types),
                                .optional_count = @intCast(result.optional_count),
                            } else .{};

                            try resolveCaptures(task, layout);
                        },
                        .Lower => try lowerProgram(task),
                        .CheckProgram => try checkProgram(task),
                        .Ownership => try analyzeOwnership(task),
                        .Validate => try validateProgram(task),
                        .Argument => try buildArgument(task),
                        .Publish => host.snapshot.id = try task.publish(task.parent.selectedResult(effect.row.?, effect.visible.?)),
                    }
                }
            };

            var host: Host = .{ .work = &work, .snapshot = &snapshot, .store_0 = &store };

            return entry.executeIn(scratch.allocator(), &input, &host) catch |err| switch (@as(anyerror, err)) {
                error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
                error.InvalidFlow => error.InvalidFlow,
                else => unreachable,
            };
        }

        for (work.environment.types) |id| {
            if (parent.types.at(@backingInt(id)) == .task) return work.rejectCapture();
        }

        try work.bind();
        try compileBody(&work);
        try checkCalls(&work);

        work.types.items = try work.nested.takeTypeStorage();
        const layout = try Layout.seedPlan(work.temporary, work.environment.types, &work.captures, work.nested.bindings.items(.type_id));

        try resolveCaptures(&work, layout);
        try lowerProgram(&work);
        try checkProgram(&work);
        try analyzeOwnership(&work);
        try validateProgram(&work);
        try buildArgument(&work);

        return work.publish(parent.seedResult());
    }
    fn compileBody(work: *Work) Error!void {
        _ = work.nested.root(work.branch.body) catch |err| {
            work.parent.issue = work.nested.issue;

            return err;
        };

        work.parent.next_binding = work.nested.next_binding;
    }
    fn checkCalls(work: *Work) Error!void {
        for (work.nested.calls.items) |*compiled| {
            if (compiled.getters.len != 0 or !try frontend.isParallelSafeWithSuffix(work.parent.allocator, compiled.callee, compiled.callee_suffix)) return work.rejectEffects();

            compiled.callee.types = work.nested.types;
            compiled.argument.types = work.nested.types;
        }
    }
    fn resolveCaptures(work: *Work, layout: Layout) Error!void {
        work.layout = layout;
        work.selected = .{ .names = work.environment.names, .positions = work.layout.positions, .types = work.layout.parameter_types };
        work.input_type = work.types.tuple(work.selected.types) catch |err| return work.diagnostic(err);

        work.environment_type = if (work.layout.optional_count != 0)
            work.types.tuple(work.layout.source_types) catch |err| return work.diagnostic(err)

        else
            work.input_type;

        work.parent.type_storage = work.types.items;
        work.parent.types = work.parent.type_storage.view();
    }
    fn lowerProgram(work: *Work) Error!void {
        const parent = work.parent;
        const allocator = parent.allocator;
        const owner = try std.fmt.allocPrint(allocator, "{s}#parallel-task-{d}", .{ parent.owner, work.branch.id.? });

        const lowered = @import("program.zig").lower(allocator, .{
            .owner = owner,
            .types = parent.types,
            .input_type = work.input_type,
            .output_type = work.nested.output_type,
            .captures = work.selected,
            .calls = work.nested.calls.items,
            .native_modules = parent.native_modules,
            .shared_functions = parent.shared_functions,
            .flow = &work.nested.compiled,
            .split_functions = generated and !frontend.checks_internal_ir,
        }) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;

            return work.fail(.{
                .code = if (err == error.IncompleteFlow or err == error.UnreachableFlow) .return_path else .contract,
                .span = work.span(),
                .message = if (err == error.IncompleteFlow) "every Parallel Task path must return its output" else "Parallel Task expressions cannot be linked",
            });
        };

        work.program = lowered.program;

        if (lowered.function_suffix.count() != 0) {
            const tail = try allocator.create(zx.ir.FunctionTable);

            tail.* = lowered.function_suffix;
            work.suffix = tail;
        }
    }

    fn checkProgram(work: *Work) Error!void {
        if (!try frontend.isParallelSafeWithSuffix(work.parent.allocator, work.program, work.suffix)) return work.rejectEffects();
    }
    fn analyzeOwnership(work: *Work) Error!void {
        const suffix: zx.ir.FunctionTable = if (work.suffix) |tail| tail.* else .{};
        work.program.output_ownership = frontend.analyzeOwnershipWithSuffix(work.parent.allocator, work.program, suffix, &work.reporter) catch |err| return work.diagnostic(err);
    }
    fn validateProgram(work: *Work) Error!void {
        if (comptime !frontend.checks_internal_ir) return;
        if (try frontend.validateIrExtending(work.parent.allocator, work.program, work.parent.verified_functions)) |issue| return work.fail(issue);
    }
    fn buildArgument(work: *Work) Error!void {
        const parent = work.parent;

        work.argument = try CaptureSource.argument(parent.metadataAllocator(), parent.owner, parent.types, work.environment_type, work.input_type, work.program.symbols.names, work.layout, work.span());

        if (parent.captures) |outer| outer.observeMapped(work.argument.expressions.references, work.selected.positions);
    }
};
