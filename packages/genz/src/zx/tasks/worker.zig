const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const rows = @import("../construction/publication.zig");
const reuse = @import("../scope/reuse.zig");
const scope = @import("../functions/scope.zig");
const entry = @import("generated_execute_task_worker");

fn lower(self: *Lower, id: ir.ExprId, process: bool) Lower.Error!std.meta.Child(Completed(entry)) {
    const Input = Source(entry);
    var scratch: std.heap.ArenaAllocator = .init(self.workspace);
    var buffer: [std.heap.page_size_min]u8 = undefined;
    var memory: std.heap.BufferFirstAllocator = .init(&buffer, scratch.allocator());

    defer scratch.deinit();

    var worker = scope.inherit(self, .Task);

    try scope.reserve(&worker, scratch.allocator(), .Task);

    const ast_writer = rows.Writer.init(self);
    const writer = ast_writer.bind();

    const input: Input = .{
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
    return (try execute(entry, self, &worker, memory.allocator(), .{ .source = &input, .names = worker.names })).*;
}

fn Open(comptime fragment: type) type {
    return std.meta.Child(@FieldType(std.meta.Child(fragment.Input), "open"));
}

fn Source(comptime fragment: type) type {
    return std.meta.Child(@FieldType(Open(fragment), "source"));
}

fn Completed(comptime fragment: type) type {
    return std.meta.Child(@FieldType(std.meta.Child(fragment.Output), "completed"));
}

fn step(comptime fragment: type, allocator: std.mem.Allocator, input: fragment.Input) Lower.Error!fragment.Output {
    return fragment.executeIn(allocator, input) catch |err| return rows.failure(err);
}

fn buildRequest(comptime fragment: type, fields: anytype) std.meta.Child(fragment.Input) {
    const Req = std.meta.Child(fragment.Input);
    const info = @typeInfo(Req).@"struct";
    var req: Req = undefined;

    inline for (info.field_names) |name| {
        if (@hasField(@TypeOf(fields), name)) {
            @field(req, name) = @field(fields, name);
        } else {
            @field(req, name) = null;
        }
    }

    return req;
}

fn execute(comptime fragment: type, parent: *Lower, worker: *Lower, allocator: std.mem.Allocator, input: Open(fragment)) Lower.Error!Completed(fragment) {
    const open_req = buildRequest(fragment, .{ .open = &input });
    const prepared = (try step(fragment, allocator, &open_req)).prepared.?;
    const bindings = prepared.bindings;

    defer reuse.applyNames(parent, bindings.restore);

    if (comptime @hasField(std.meta.Child(@TypeOf(bindings)), "keys")) {
        worker.state_symbols.state = .{
            .count = bindings.count,
            .keys = .{ .items = bindings.keys, .storage = .plain },
            .buckets = .{ .items = bindings.buckets, .storage = .plain },
        };
    }

    for (bindings.symbols, bindings.names) |symbol, name| parent.names[symbol] = name;

    const value = @backingInt(try worker.expr(@fromBackingInt(prepared.source.body_expr)));

    const lowered = if (comptime fragment == entry)
        value

    else
        (try step(fragment, allocator, &buildRequest(fragment, .{ .open = &input, .prepared = prepared, .value = value }))).lowered.?;

    const Body = std.meta.Child(@typeInfo(@FieldType(std.meta.Child(fragment.Input), "body")).optional.child);

    const body: Body = .{
        .prepared = prepared,
        .lowered = lowered,
        .state = &.{
            .uses_allocator = worker.uses_allocator,
            .uses_io = worker.uses_io,
            .uses_process = worker.uses_process,
            .used = worker.used,
            .names = worker.names,
            .references = worker.reference_storage.items,
        },
    };

    const body_req = buildRequest(fragment, .{ .open = &input, .body = &body });
    const finished = try step(fragment, allocator, &body_req);

    return finished.completed.?;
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

    const Input = Source(fragment);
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
        .worker_writer = @ptrCast(&worker_ast),
        .conversion = zx.columns.pointer(@FieldType(Input, "conversion"), &conversion),
        .transform = id,
        .expressions = &zx.columns.borrow(std.meta.Child(@FieldType(Input, "expressions")), @as(*const ir.ExpressionTable, &self.program.expressions)),
        .facts = &facts,
        .state_active = worker.state_active,
        .child = child,
        .errors = errors,
    };

    const declaration = try execute(fragment, self, &worker, memory.allocator(), .{
        .source = &input,
        .names = worker.names,
        .used = worker.used,
    });

    return .{ .declaration = declaration, .io = worker.uses_io, .process = worker.uses_process };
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
    const Prepared = std.meta.Child(workflow.Input);
    pub const LaunchSource = @FieldType(Prepared, "source");

    pub fn emit(self: *Lower, allocator: std.mem.Allocator, source: LaunchSource) Lower.Error!std.meta.Child(workflow.Output) {
        const stack = self.stack_symbols.current();
        const process = self.entry_flags.body_process;
        const names = self.names;
        const count = stack.count;
        const keys = stack.keys.items;
        const buckets = stack.buckets.items;

        self.uses_allocator = true;
        self.uses_io = true;
        self.uses_process = self.uses_process or process;

        const worker = try lower(self, @fromBackingInt(source.task), process);

        const output = workflow.executeIn(allocator, &.{ .source = source, .worker = &.{
            .worker = worker.worker,
            .process = process,
            .symbols = worker.captures,
            .names = names,
            .count = count,
            .keys = keys,
            .buckets = buckets,
        } }) catch |err| return rows.failure(err);

        for (worker.captures) |symbol| self.used[symbol] = true;

        return output.*;
    }
    fn run(self: *Lower, id: ir.ExprId, concurrent: bool, name: ?[]const u8) Lower.Error!std.meta.Child(workflow.Output) {
        var scratch: std.heap.ArenaAllocator = .init(self.workspace);
        var buffer: [std.heap.page_size_min]u8 = undefined;
        var memory: std.heap.BufferFirstAllocator = .init(&buffer, scratch.allocator());

        defer scratch.deinit();

        const ast_writer = rows.Writer.init(self);
        const writer = ast_writer.bind();

        const input: std.meta.Child(LaunchSource) = .{
            .writer = @ptrCast(&writer),
            .task = @backingInt(id),
            .concurrent = concurrent,
            .name = name,
        };

        return emit(self, memory.allocator(), &input);
    }
};
