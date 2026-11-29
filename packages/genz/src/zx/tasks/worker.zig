const std = @import("std");
const ir = @import("zx").ir;
const node = @import("../../node.zig");
const view = @import("../../node/view.zig");
const Lower = @import("../lower.zig");
const rows = @import("../construction/publication.zig");
const reuse = @import("../scope/reuse.zig");
const scope = @import("../functions/scope.zig");
const entry = @import("generated_execute_task_worker");

pub fn lower(self: *Lower, id: ir.ExprId, process: bool) Lower.Error!node.ExpressionId {
    if (!@import("genz_options").generated_analysis) return @import("worker_seed.zig").lower(self, id, process);

    const expression = self.program.expression(id);
    const task = expression.value.task;
    const task_type = self.program.typeOf(expression.type_id).task;
    const Input = std.meta.Child(entry.Input);
    var scratch: std.heap.ArenaAllocator = .init(self.workspace);
    var buffer: [std.heap.page_size_min]u8 = undefined;
    var memory: std.heap.BufferFirstAllocator = .init(&buffer, scratch.allocator());

    defer scratch.deinit();

    var worker = scope.inherit(self, .Task);

    try scope.reserve(&worker, scratch.allocator(), .Task);

    const names = try reuse.saveNames(self, task.captures, memory.allocator());

    defer names.restore(self);

    const ast_writer = rows.Writer.init(self);
    const writer = ast_writer.bind();

    const input: Input = .{
        .worker = @ptrCast(&worker),
        .lower = @ptrCast(self),
        .writer = @ptrCast(&writer),
        .auxiliary_base = self.task_declarations.count(),
        .captures = view.slice(@FieldType(Input, "captures"), task.captures),
        .symbol_types = self.program.symbols.types,
        .body_expr = @backingInt(task.body),
        .result_type = @backingInt(task_type.result),
        .errors = self.program.typeOf(task_type.errors).error_set,
        .process = process,
    };

    return @fromBackingInt(try execute(entry, self, &worker, memory.allocator(), &input));
}

fn Store(comptime fragment: type, comptime name: []const u8) type {
    return std.meta.Child(@FieldType(fragment.zx_pending, name));
}

fn execute(comptime fragment: type, parent: *Lower, worker: *Lower, allocator: std.mem.Allocator, input: fragment.Input) Lower.Error!u32 {
    const Binding = Store(fragment, "store_0");
    const Snapshot = Store(fragment, "store_1");

    var bindings: Binding = if (comptime @hasField(std.meta.Child(Binding), "names"))
        &.{ .symbols = &.{}, .names = &.{}, .count = 0, .keys = &.{}, .buckets = &.{} }

    else
        &.{ .symbols = &.{}, .first = 0 };

    var state: std.meta.Child(Snapshot) = undefined;

    snapshot(@TypeOf(state), worker, &state);

    var observed: Snapshot = &state;
    var host: Publisher(Binding, Snapshot) = .{ .parent = parent, .worker = worker, .store_0 = &bindings, .store_1 = &observed, .state = &state };

    return fragment.executeIn(allocator, input, &host) catch |err| return rows.failure(err);
}

fn Publisher(comptime Binding: type, comptime Snapshot: type) type {
    return struct {
        parent: *Lower,
        worker: *Lower,
        store_0: *Binding,
        store_1: *Snapshot,
        state: *std.meta.Child(Snapshot),
        pub fn commit(self: *@This(), pending: anytype) Lower.Error!void {
            if (pending.store_0) |next| {
                const names = if (comptime @hasField(std.meta.Child(Binding), "names")) sorted: {
                    self.worker.state_symbols.state = .{
                        .count = next.count,
                        .keys = .{ .items = next.keys, .storage = .plain },
                        .buckets = .{ .items = next.buckets, .storage = .plain },
                    };

                    break :sorted next.names;
                } else captured: {
                    const columns = self.parent.builder.nodes.field_columns.fields.name.values.items;

                    break :captured columns[next.first..][0..next.symbols.len];
                };

                reuse.setNames(self.parent, next.symbols, names);

                self.store_0.* = next;
            }

            if (pending.store_1 != null) snapshot(std.meta.Child(Snapshot), self.worker, self.state);
        }
    };
}

fn snapshot(comptime SnapshotType: type, worker: *const Lower, body: *SnapshotType) void {
    body.* = .{
        .uses_allocator = worker.uses_allocator,
        .uses_io = worker.uses_io,
        .uses_process = worker.uses_process,
        .used = worker.used,
        .names = worker.names,
        .references = worker.reference_storage.items,
    };
}

pub const Comparator = struct { declaration: u32, io: bool, process: bool };

pub fn lowerComparator(self: *Lower, id: u32, child: u32, errors: ?[]const []const u8) Lower.Error!Comparator {
    const zx = @import("zx");
    const fragment = @import("generated_execute_sort_worker");
    const value = self.program.expression(@fromBackingInt(id)).value.transform;
    var worker = scope.inherit(self, .Sort);

    try scope.reserve(&worker, self.allocator, .Sort);

    var scratch: std.heap.ArenaAllocator = .init(self.workspace);
    var buffer: [std.heap.page_size_min]u8 = undefined;
    var memory: std.heap.BufferFirstAllocator = .init(&buffer, scratch.allocator());

    defer scratch.deinit();

    const names = try reuse.saveNames(self, value.parameters, memory.allocator());

    defer names.restore(self);

    const Input = std.meta.Child(fragment.Input);
    const Facts = std.meta.Child(@FieldType(Input, "facts"));

    const facts: Facts = .{
        .symbol_types = self.program.symbols.types,
        .queries = zx.columns.slice(@FieldType(Facts, "queries"), self.state_plan.queries),
    };

    const ast_writer = rows.Writer.init(self);
    const worker_writer = rows.Writer.init(&worker);
    const writer = ast_writer.bind();
    const worker_ast = worker_writer.bind();

    const input: Input = .{
        .writer = @ptrCast(&writer),
        .lower = @ptrCast(self),
        .worker = @ptrCast(&worker),
        .worker_writer = @ptrCast(&worker_ast),
        .parameters = @import("../../node/view.zig").slice([]const u32, value.parameters),
        .facts = &facts,
        .state_active = worker.state_active,
        .list_type = @backingInt(self.program.expression(value.target).type_id),
        .child = child,
        .body_expr = @backingInt(value.body),
        .output_type = @backingInt(self.program.expression(value.body).type_id),
        .errors = errors,
    };

    const declaration = try execute(fragment, self, &worker, memory.allocator(), &input);

    return .{ .declaration = declaration, .io = worker.uses_io, .process = worker.uses_process };
}

pub fn Launch(comptime Slot: type) type {
    return struct {
        const State = std.meta.Child(Slot);

        state: State = .{
            .task = null,
            .worker = 0,
            .process = false,
            .symbols = &.{},
            .names = &.{},
            .count = 0,
            .keys = &.{},
            .buckets = &.{},
        },
        pub fn commit(self: *@This(), parent: *Lower, pending: Slot) Lower.Error!Slot {
            if (pending.task) |id| {
                const captures = parent.program.expression(@fromBackingInt(id)).value.task.captures;
                const stack = parent.stack_symbols.current();
                const process = parent.entry_flags.body_process;

                self.state.symbols = view.slice(@FieldType(State, "symbols"), captures);
                self.state.names = parent.names;
                self.state.count = stack.count;
                self.state.keys = stack.keys.items;
                self.state.buckets = stack.buckets.items;
                self.state.process = process;
                parent.uses_allocator = true;
                parent.uses_io = true;
                parent.uses_process = parent.uses_process or process;
                self.state.worker = @backingInt(try lower(parent, @fromBackingInt(id), process));
            } else {
                for (self.state.symbols) |symbol| parent.used[symbol] = true;
            }

            return &self.state;
        }
    };
}

pub const TaskStart = struct {
    pub fn start(self: *Lower, id: ir.ExprId, concurrent: bool) Lower.Error!node.ExpressionId {
        if (comptime !@import("genz_options").generated_analysis) return @import("root_seed.zig").start(self, id, concurrent);

        return @fromBackingInt((try run(self, id, concurrent, null)).expression);
    }

    pub fn bind(self: *Lower, name: []const u8, id: ir.ExprId, concurrent: bool) Lower.Error!node.Block {
        if (comptime !@import("genz_options").generated_analysis) return @import("root_seed.zig").bindBlock(self, name, id, concurrent);

        return rows.unpackSpan((try run(self, id, concurrent, name)).span);
    }

    const workflow = @import("generated_execute_task_start");
    const Slot = Store(workflow, "store_0");

    const Host = struct {
        lowering: *Lower,
        launch: Launch(Slot) = .{},
        store_0: *Slot,
        pub fn commit(self: *@This(), pending: anytype) Lower.Error!void {
            if (pending.store_0) |request| self.store_0.* = try self.launch.commit(self.lowering, request);
        }
    };

    fn run(self: *Lower, id: ir.ExprId, concurrent: bool, name: ?[]const u8) Lower.Error!std.meta.Child(workflow.Output) {
        var scratch: std.heap.ArenaAllocator = .init(self.workspace);
        var buffer: [std.heap.page_size_min]u8 = undefined;
        var memory: std.heap.BufferFirstAllocator = .init(&buffer, scratch.allocator());

        defer scratch.deinit();

        const ast_writer = rows.Writer.init(self);
        const writer = ast_writer.bind();

        const input: std.meta.Child(workflow.Input) = .{
            .writer = @ptrCast(&writer),
            .task = @backingInt(id),
            .concurrent = concurrent,
            .name = name,
        };

        var slot: Slot = undefined;
        var host: Host = .{ .lowering = self, .store_0 = &slot };
        slot = &host.launch.state;
        const output = workflow.executeIn(memory.allocator(), &input, &host) catch |err| return rows.failure(err);

        return output.*;
    }
};
