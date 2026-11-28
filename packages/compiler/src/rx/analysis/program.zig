const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Module = @import("module.zig");
const Builder = @import("program/builder.zig");
const Plan = @import("program/control/plan.zig");
const Writer = @import("program/control/writer.zig");
const Statements = @import("program/statements.zig");
const Capture = @import("program/capture/source.zig");

pub const Options = struct {
    owner: []const u8,
    types: ir.TypeTable,
    input_type: ir.TypeId,
    output_type: ir.TypeId,
    captures: ?Capture.Parameters = null,
    calls: []const Module.Call,
    native_modules: ir.NativeModuleTable,
    shared_functions: ir.FunctionTable,
    store_initializers: []const @import("frontend").project.compiled.StoreInitializer = &.{},
    flow: *const Flow,
    retain_metadata: bool = false,
    split_functions: bool = false,
};

pub const Result = struct {
    program: ir.Program,
    function_suffix: ir.FunctionTable,
    store_initializers: []const @import("frontend").project.compiled.StoreInitializer,
};

pub fn lower(allocator: std.mem.Allocator, contract: Options) Builder.Error!Result {
    var builder = Builder{ .allocator = allocator, .types = contract.types, .native_modules = contract.native_modules, .base_functions = contract.shared_functions };

    defer builder.linking_scratch.deinit();
    defer builder.store_initializers.deinit();

    try builder.mergeInitializers(contract.store_initializers, .{ .count = contract.shared_functions.count() });

    builder.checked_initializers = contract.store_initializers;

    const body = try lowerBody(&builder, contract);
    const suffix = builder.functions.view();

    const functions = if (contract.split_functions)
        builder.base_functions
    else
        try @import("frontend").project.artifact.function_table.join(allocator, builder.base_functions, suffix);

    return .{ .store_initializers = builder.store_initializers.rows.items, .function_suffix = if (contract.split_functions) suffix else .{}, .program = .{
        .file_name = try allocator.dupe(u8, contract.owner),
        .types = contract.types,
        .symbols = builder.symbols.view(),
        .expressions = builder.expressions.view(),
        .input_type = contract.input_type,
        .output_type = contract.output_type,
        .body = body,
        .functions = functions,
        .stores = builder.stores.view(),
        .store_mode = .orchestration,
        .native_modules = contract.native_modules,
    } };
}

fn lowerBody(builder: *Builder, contract: Options) Builder.Error!ir.ControlBody {
    var buffer: [std.heap.page_size_min / 8]u8 = undefined;
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

    defer arena.deinit();

    const temporary = scratch.allocator();
    var writer = try Writer.init(builder.allocator, contract.flow.block_count);

    errdefer writer.columns.deinit(builder.allocator);

    const capture_count = if (contract.captures) |captures| captures.types.len else 0;

    const blocks = Plan.Blocks{
        .firsts = writer.columns.block_first.items,
        .counts = writer.columns.block_count.items,
    };

    const plan = try Plan.make(temporary, contract.flow, blocks, capture_count, @backingInt(contract.output_type) == @backingInt(ir.Scalar.void));
    const unit = plan.root();
    const row = plan.rows[unit];
    var cursor = Writer.Cursor.init(row.first);

    try writer.reserve(builder.allocator, plan.size);

    const start = zx.Span{ .start = 0, .end = 0 };

    if (contract.captures) |captures| {
        try Capture.bind(builder, &writer, &cursor, contract.input_type, captures, start);
    } else {
        const input = try builder.symbol("$in", contract.input_type, start);

        if (@backingInt(contract.input_type) != @backingInt(ir.Scalar.void)) try builder.bindings.append(builder.allocator, input);
    }

    const statements = Statements{ .builder = builder, .flow = contract.flow, .plan = plan, .writer = &writer, .calls = contract.calls, .retain_metadata = contract.retain_metadata };
    const root = try statements.lower(temporary, &cursor);

    return writer.columns.finish(builder.allocator, root);
}

pub const Flow = struct {
    const FlowRows = @This();
    pub const Kind = enum { Call, Parallel, Return, Task, Selection };
    pub const Publish = enum { None, Evaluate, Constant };
    pub const Step = struct {
        kind: Kind,
        output: Publish = .None,
        first: u32 = 0,
        count: u32 = 0,
        exhaustive: bool = false,
        value: ?*const ir.Program = null,
        name: ?[]const u8 = null,
    };
    pub const Case = struct { body: u32, value: ?*const ir.Program };
    pub const Call = struct { getters: u32, publishes: bool };
    const Unit = struct { first: u32, count: u32, block: bool };

    steps: std.MultiArrayList(Step) = .{},
    units: std.MultiArrayList(Unit) = .{},
    cases: std.MultiArrayList(Case) = .{},
    calls: std.MultiArrayList(Call) = .{},
    block_count: u32 = 0,
    pub fn reserveSteps(self: *FlowRows, allocator: std.mem.Allocator, count: u32) std.mem.Allocator.Error!u32 {
        const first = try index(self.steps.len);
        const end = std.math.add(u32, first, count) catch return error.OutOfMemory;

        try self.steps.resize(allocator, end);

        return first;
    }
    pub fn reserveCases(self: *FlowRows, allocator: std.mem.Allocator, count: u32) std.mem.Allocator.Error!u32 {
        const first = try index(self.cases.len);
        const end = std.math.add(u32, first, count) catch return error.OutOfMemory;

        try self.cases.resize(allocator, end);

        return first;
    }
    /// Child units are published before their enclosing unit so layout can read their summaries in one pass.
    pub fn unit(self: *FlowRows, allocator: std.mem.Allocator, first: u32, count: u32, block: bool) std.mem.Allocator.Error!u32 {
        const id = try index(self.units.len);

        if (id == std.math.maxInt(u32)) return error.OutOfMemory;
        try self.units.append(allocator, .{ .first = first, .count = count, .block = block });

        self.block_count += @intFromBool(block);

        return id;
    }
    pub fn index(value: usize) std.mem.Allocator.Error!u32 {
        return std.math.cast(u32, value) orelse error.OutOfMemory;
    }
};
