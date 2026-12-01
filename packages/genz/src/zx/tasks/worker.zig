const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const rows = @import("../construction/publication.zig");
const reuse = @import("../scope/reuse.zig");
const scope = @import("../functions/scope.zig");
const entry = @import("generated_execute_task_worker");

fn lower(self: *Lower, id: ir.ExprId, process: bool) Lower.Error!std.meta.Child(entry.Output) {
    const Input = std.meta.Child(entry.Input);
    var scratch: std.heap.ArenaAllocator = .init(self.workspace);
    var buffer: [std.heap.page_size_min]u8 = undefined;
    var memory: std.heap.BufferFirstAllocator = .init(&buffer, scratch.allocator());

    defer scratch.deinit();

    var worker = scope.inherit(self, .Task);

    try scope.reserve(&worker, scratch.allocator(), .Task);

    const ast_writer = rows.Writer.init(self);
    const writer = ast_writer.bind();

    const input: Input = .{
        .worker = @ptrCast(&worker),
        .lower = @ptrCast(self),
        .writer = @ptrCast(&writer),
        .auxiliary_base = self.task_declarations.count(),
        .task = @backingInt(id),
        .expressions = &zx.columns.borrow(std.meta.Child(@FieldType(Input, "expressions")), @as(*const ir.ExpressionTable, &self.program.expressions)),
        .types = &zx.columns.borrow(std.meta.Child(@FieldType(Input, "types")), @as(*const ir.TypeTable, &self.program.types)),
        .symbol_types = self.program.symbols.types,
        .process = process,
    };

    // Capture IDs borrow the parent program. The result descriptor lives in scratch.
    return (try execute(entry, self, &worker, memory.allocator(), &input)).*;
}

fn Store(comptime fragment: type, comptime name: []const u8) type {
    return std.meta.Child(@FieldType(fragment.zx_pending, name));
}

fn execute(comptime fragment: type, parent: *Lower, worker: *Lower, allocator: std.mem.Allocator, input: fragment.Input) Lower.Error!fragment.Output {
    const Snapshot = Store(fragment, "store_0");
    const Binding = Store(fragment, "store_1");
    var bindings: Binding = &std.mem.zeroes(std.meta.Child(Binding));
    var state: std.meta.Child(Snapshot) = undefined;

    snapshot(@TypeOf(state), worker, &state);

    var observed: Snapshot = &state;
    var host: Publisher(Binding, Snapshot) = .{ .parent = parent, .worker = worker, .store_0 = &observed, .store_1 = &bindings, .state = &state };

    defer reuse.applyNames(parent, bindings.restore);

    return fragment.executeIn(allocator, input, &host) catch |err| return rows.failure(err);
}

fn Publisher(comptime Binding: type, comptime Snapshot: type) type {
    return struct {
        parent: *Lower,
        worker: *Lower,
        store_0: *Snapshot,
        store_1: *Binding,
        state: *std.meta.Child(Snapshot),
        pub fn commit(self: *@This(), pending: anytype) Lower.Error!void {
            if (pending.store_1) |next| {
                if (comptime @hasField(std.meta.Child(Binding), "keys")) {
                    self.worker.state_symbols.state = .{
                        .count = next.count,
                        .keys = .{ .items = next.keys, .storage = .plain },
                        .buckets = .{ .items = next.buckets, .storage = .plain },
                    };
                }

                for (next.symbols, next.names) |symbol, name| self.parent.names[@intCast(symbol)] = name;

                self.store_1.* = next;
            }

            if (pending.store_0 != null) snapshot(std.meta.Child(Snapshot), self.worker, self.state);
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
    const fragment = @import("generated_execute_sort_worker");
    var worker = scope.inherit(self, .Sort);

    try scope.reserve(&worker, self.allocator, .Sort);

    var scratch: std.heap.ArenaAllocator = .init(self.workspace);
    var buffer: [std.heap.page_size_min]u8 = undefined;
    var memory: std.heap.BufferFirstAllocator = .init(&buffer, scratch.allocator());

    defer scratch.deinit();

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
    const Conversion = @import("../state_value/conversion.zig").Emission;
    var conversion_types: Conversion.Types = undefined;
    var conversion_tables: Conversion.Tables = undefined;
    const conversion = Conversion.borrowSource(&worker, &worker_ast, &conversion_types, &conversion_tables);

    const input: Input = .{
        .writer = @ptrCast(&writer),
        .lower = @ptrCast(self),
        .worker = @ptrCast(&worker),
        .worker_writer = @ptrCast(&worker_ast),
        .conversion = zx.columns.pointer(@FieldType(Input, "conversion"), &conversion),
        .transform = id,
        .expressions = &zx.columns.borrow(std.meta.Child(@FieldType(Input, "expressions")), @as(*const ir.ExpressionTable, &self.program.expressions)),
        .facts = &facts,
        .state_active = worker.state_active,
        .child = child,
        .errors = errors,
    };

    const declaration = try execute(fragment, self, &worker, memory.allocator(), &input);

    return .{ .declaration = declaration, .io = worker.uses_io, .process = worker.uses_process };
}

pub fn launchIn(comptime workflow: type, lowering: *Lower, allocator: std.mem.Allocator, input: workflow.Input) Lower.Error!workflow.Output {
    const Slot = Store(workflow, "store_0");
    const has_spans = @hasField(workflow.zx_pending, "store_1");
    const Spans = if (has_spans) Store(workflow, "store_1") else void;

    const Host = struct {
        lowering: *Lower,
        launch: Launch(Slot) = .{},
        store_0: *Slot,
        store_1: *Spans,
        pub fn commit(self: *@This(), pending: workflow.zx_pending) Lower.Error!void {
            if (pending.store_0) |request| self.store_0.* = try self.launch.commit(self.lowering, request);

            if (has_spans) {
                if (pending.store_1) |spans| self.store_1.* = spans;
            }
        }
    };

    var slot: Slot = undefined;
    const empty: if (has_spans) std.meta.Child(Spans) else void = if (has_spans) .{ .last = 0, .parts = &.{} } else {};
    var spans: Spans = if (has_spans) &empty else {};
    var host: Host = .{ .lowering = lowering, .store_0 = &slot, .store_1 = &spans };
    slot = &host.launch.state;

    return workflow.executeIn(allocator, input, &host) catch |err| return rows.failure(err);
}

pub fn Launch(comptime Slot: type) type {
    return struct {
        const Record = std.meta.Child(Slot);

        state: Record = .{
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
                const stack = parent.stack_symbols.current();
                const process = parent.entry_flags.body_process;

                self.state.names = parent.names;
                self.state.count = stack.count;
                self.state.keys = stack.keys.items;
                self.state.buckets = stack.buckets.items;
                self.state.process = process;
                parent.uses_allocator = true;
                parent.uses_io = true;
                parent.uses_process = parent.uses_process or process;

                const worker = try lower(parent, @fromBackingInt(id), process);
                self.state.symbols = worker.captures;
                self.state.worker = worker.worker;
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

        const output = try launchIn(workflow, self, memory.allocator(), &input);

        return output.*;
    }
};
