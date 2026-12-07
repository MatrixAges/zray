const std = @import("std");
const zx = @import("zx");
const Lower = @import("../lower.zig");
const failure = @import("../construction/publication.zig").failure;
const exports = @import("generated_genz_exports");
const ReserveParam = @typeInfo(@TypeOf(exports.function_context_reserve)).@"fn".param_types[1].?;
const ReserveInput = zx.facade.DerefOne(ReserveParam);
const ClearParam = @typeInfo(@TypeOf(exports.function_context_clear)).@"fn".param_types[1].?;
const ClearInput = zx.facade.DerefOne(ClearParam);
const ResetForm = enum { Body, Adapter, StateView };

pub inline fn reset(self: *Lower, comptime form: ResetForm) void {
    self.reference_storage = .empty;

    const Input = @typeInfo(@TypeOf(exports.function_context_resetValue)).@"fn".param_types[1].?;
    const Output = @typeInfo(@typeInfo(@TypeOf(exports.function_context_resetValue)).@"fn".return_type.?).error_union.payload;

    const plan = comptime blk: {
        @setEvalBranchQuota(10_000);

        const input: Input = @fromBackingInt(@backingInt(form));

        break :blk exports.function_context_resetValue(.failing, input) catch unreachable;
    };

    inline for (@typeInfo(Output).@"struct".field_names) |field| {
        if (comptime std.mem.eql(u8, field, "zx_origin")) continue;
        if (comptime @field(plan, field)) @field(self, field) = if (comptime @typeInfo(@FieldType(Lower, field)) == .optional) null else comptime std.mem.eql(u8, field, "allows_allocation");
    }
}

pub fn reserve(self: *Lower) Lower.Error!void {
    return allocate(self, self.allocator, .Own, self.program.symbols.count(), self.program.expressions.count());
}

pub fn allocate(self: *Lower, allocator: std.mem.Allocator, names: @FieldType(ReserveInput, "name_source"), symbols: usize, expressions: usize) Lower.Error!void {
    var storage: [1024]u8 = undefined;
    var fixed = std.heap.FixedBufferAllocator.init(&storage);

    const reserve_req: ReserveInput = .{
        .symbols = symbols,
        .expressions = expressions,
        .program_expressions = self.program.expressions.count(),
        .name_source = names,
    };

    const plan = exports.function_context_reserve(fixed.allocator(), zx.facade.ref(ReserveParam, &reserve_req)) catch |err| return failure(err);

    if (plan.names_count != 0) {
        self.names = try allocator.alloc([]const u8, @intCast(plan.names_count));

        if (plan.initial_name) |first| self.names[0] = first;
    }

    self.used = try allocator.alloc(bool, @intCast(plan.used_count));
    self.borrowed_symbols = try allocator.alloc(bool, @intCast(plan.used_count));
    self.mutable_symbols = try allocator.alloc(bool, @intCast(plan.used_count));
    self.cache_reads = try allocator.alloc(u64, @intCast(plan.reads_count));
}

pub fn clear(self: *Lower) Lower.Error!void {
    var storage: [1024]u8 = undefined;
    var fixed = std.heap.FixedBufferAllocator.init(&storage);
    const clear_req: ClearInput = .{ .used_count = self.used.len, .read_count = self.cache_reads.len };
    const result = exports.function_context_clear(fixed.allocator(), zx.facade.ref(ClearParam, &clear_req)) catch |err| return failure(err);

    @memset(self.used, result.used_fill);
    @memset(self.borrowed_symbols, false);
    @memset(self.mutable_symbols, false);
    @memset(self.cache_reads, result.read_fill);
}

pub fn selectPlan(self: *Lower, id: @import("zx").ir.FunctionId) void {
    const index = @backingInt(id);

    self.plan = self.plans[index];
    self.may_grow = if (index < self.growth_functions.len) self.growth_functions[index] else true;
}
