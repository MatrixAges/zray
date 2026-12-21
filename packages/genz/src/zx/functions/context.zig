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

pub fn ScopeGuard(comptime Setup: type) type {
    const scope = @import("scope.zig");

    return struct {
        has_symbols: bool = false,
        saved_state: @FieldType(@FieldType(Lower, "state_symbols"), "state") = undefined,
        saved_stack: @FieldType(@FieldType(Lower, "stack_symbols"), "state") = undefined,
        mutable_restore: @FieldType(Setup, "mutable_restore") = &.{},
        names_restore: ?@FieldType(@typeInfo(@FieldType(Setup, "names")).optional.child, "restore") = null,
        borrows_restore: ?@FieldType(@typeInfo(@FieldType(Setup, "borrow_aliases")).optional.child, "restore") = null,
        pub fn enter(self: *@This(), l: *Lower, _: std.mem.Allocator, s: Setup) !void {
            if (!self.has_symbols) {
                self.saved_state = l.state_symbols.current().*;
                self.saved_stack = l.stack_symbols.current().*;
                self.has_symbols = true;
            }

            if (s.in_place_loop_state) l.loop_state_in_place = true;

            if (s.storage) |st| {
                l.state_symbols.current().* = @import("../members.zig").fromSlices(st.state_count, st.state_keys, st.state_buckets);
                l.stack_symbols.current().* = @import("../members.zig").fromSlices(st.stack_count, st.stack_keys, st.stack_buckets);
            }

            if (s.names) |n| {
                self.names_restore = n.restore;

                scope.applyNames(l, n.updates);
            }

            for (s.mutable_apply) |src| l.mutable_symbols[src] = true;

            self.mutable_restore = s.mutable_restore;

            if (s.borrow_aliases) |b| {
                self.borrows_restore = b.restore;

                for (b.updates) |u| {
                    l.names[@intCast(u.symbol)] = u.name;
                    l.borrowed_symbols[@intCast(u.symbol)] = u.borrowed;
                }
            }
        }

        pub fn restore(self: *const @This(), l: *Lower) void {
            for (self.mutable_restore) |entry| l.mutable_symbols[entry.symbol] = entry.value;

            if (self.borrows_restore) |items| for (items) |it| {
                if (l.used[@intCast(it.symbol)]) l.used[@intCast(it.source)] = true;

                l.names[@intCast(it.symbol)] = it.name;
                l.borrowed_symbols[@intCast(it.symbol)] = it.borrowed;
            };

            if (self.names_restore) |items| scope.applyNames(l, items);

            if (self.has_symbols) {
                l.state_symbols.current().* = self.saved_state;
                l.stack_symbols.current().* = self.saved_stack;
            }
        }
    };
}

pub const LoopParams = struct {
    previous: [2][]const u8 = undefined,
    bound: bool = false,
    saved_state: @FieldType(@FieldType(Lower, "state_symbols"), "state") = undefined,
    saved_stack: @FieldType(@FieldType(Lower, "stack_symbols"), "state") = undefined,
    mutable: [2]bool = @splat(false),
    guard_name: ?[]const u8 = null,
    context: ?@import("../state_value/root.zig").Scope.Frame(.Iteration) = null,
    pub fn bind(self: *@This(), l: *Lower, c_id: u32, s_id: u32, b: anytype, deep: bool, iter: anytype) void {
        self.bound = true;
        self.saved_state = l.state_symbols.current().*;
        self.saved_stack = l.stack_symbols.current().*;
        self.previous = .{ b.previous_condition, b.previous_step };

        inline for (.{ c_id, s_id }, 0..) |id, i| {
            self.mutable[i] = id < l.mutable_symbols.len and l.mutable_symbols[id];

            if (id < l.mutable_symbols.len) l.mutable_symbols[id] = true;

            l.names[id] = b.name;
        }

        if (deep) self.context = @import("../state_value/root.zig").Scope.activate(l, .Iteration, .{ .iteration_value = iter });
    }

    pub fn restoreCtx(self: *@This()) void {
        if (self.context) |saved| {
            saved.restore();

            self.context = null;
        }
    }

    pub fn release(self: *@This(), l: *Lower, c_id: u32, s_id: u32) void {
        if (self.guard_name) |prev| l.names[c_id] = prev;

        self.restoreCtx();

        if (!self.bound) return;

        l.state_symbols.current().* = self.saved_state;
        l.stack_symbols.current().* = self.saved_stack;

        l.names[s_id] = self.previous[1];
        l.names[c_id] = self.previous[0];

        inline for (.{ c_id, s_id }, 0..) |id, i| if (id < l.mutable_symbols.len) {
            l.mutable_symbols[id] = self.mutable[i];
        };
    }
};
