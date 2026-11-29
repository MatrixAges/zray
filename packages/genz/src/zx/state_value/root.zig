const std = @import("std");
const ir = @import("zx").ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const generated = @import("genz_options").generated_analysis;
pub const Analysis = @import("analysis.zig");
pub const conversion = @import("conversion.zig");
const Cache = @import("../expression_map.zig").Map(ir.ExprId);

const Seed = struct {
    lowering: *Lower,
    types: []node.ExpressionId,
    layouts: []node.ExpressionId,
    cache: ?Cache,
    active: bool,
    pub fn restore(self: Seed) void {
        self.lowering.types = self.types;
        self.lowering.layouts = self.layouts;

        if (self.cache) |cache| self.lowering.cache = cache;

        self.lowering.state_active = self.active;
    }
};

const Represented = if (generated) Scope.Frame(.Represented) else Seed;
const Borrowed = if (generated) Scope.Frame(.Borrowed) else Seed;

pub fn enter(lowering: *Lower) Lower.Error!?Represented {
    if (!Scope.applies(lowering, .Represented)) return null;
    if (generated) return try Represent.activate(lowering);

    const saved: Seed = .{ .lowering = lowering, .types = lowering.types, .layouts = lowering.layouts, .cache = lowering.cache, .active = lowering.state_active };
    var cache: Cache = .empty;
    var entries = saved.cache.?.state.iterator();

    while (entries.next()) |entry| {
        var body: std.ArrayList(node.Statement) = .empty;
        const value = try conversion.convert(lowering, &body, lowering.program.expression(entry.key_ptr.*).type_id, entry.value_ptr.*, .value);

        try cache.put(lowering.allocator, entry.key_ptr.*, try @import("../aggregate.zig").finish(lowering, &body, value));
    }

    lowering.cache = cache;
    lowering.types = lowering.state_types;
    lowering.layouts = lowering.state_layouts;
    lowering.state_active = true;

    return saved;
}

pub fn enterBorrowed(lowering: *Lower) Borrowed {
    if (generated) return Scope.activate(lowering, .Borrowed, .{ .state_active = false });

    const saved: Seed = .{ .lowering = lowering, .types = lowering.types, .layouts = lowering.layouts, .cache = null, .active = lowering.state_active };

    lowering.types = lowering.abi_types;
    lowering.layouts = lowering.abi_layouts;
    lowering.state_active = false;

    return saved;
}

pub fn selected(lowering: *const Lower, id: ir.TypeId) bool {
    return lowering.state_active and lowering.state_plan.selected[@backingInt(id)];
}

pub const Scope = struct {
    const entry = if (generated) @import("generated_lowering_scope") else struct {};
    const Form = if (generated) entry.Input else enum { Represented, Borrowed, Adapter, Value, Iteration, Projected, Deferred };
    const Plan = if (generated) @typeInfo(@typeInfo(@TypeOf(entry.executeValue)).@"fn".return_type.?).error_union.payload else void;
    const Field = if (generated) @FieldType(Plan, "first") else enum { StateActive, Cache, Plan, ValueOutput, IterationValue, LoopFields, DeferredLists };

    pub fn Frame(comptime form: Form) type {
        const fields = comptime fieldsFor(form);

        return struct {
            const Self = @This();
            pub const Values = FieldTypes(fields);
            lowering: *Lower,
            previous: Values,
            pub inline fn restore(self: Self) void {
                inline for (fields) |field| {
                    @field(self.lowering, name(field)) = @field(self.previous, name(field));
                }
            }
        };
    }

    pub inline fn activate(lowering: *Lower, comptime form: Form, next: Frame(form).Values) Frame(form) {
        var previous: Frame(form).Values = undefined;

        inline for (comptime fieldsFor(form)) |field| {
            const slot = comptime name(field);

            @field(previous, slot) = @field(lowering, slot);
            @field(lowering, slot) = @field(next, slot);
        }

        return .{ .lowering = lowering, .previous = previous };
    }

    pub inline fn applies(lowering: *const Lower, comptime form: Form) bool {
        const if_inactive = if (generated) (comptime plan(form)).if_inactive else form == .Represented;

        return !if_inactive or !lowering.state_active;
    }
    fn FieldTypes(comptime fields: []const Field) type {
        var names: [fields.len][]const u8 = undefined;
        var types: [fields.len]type = undefined;

        for (fields, &names, &types) |field, *key, *value| {
            key.* = name(field);
            value.* = @FieldType(Lower, key.*);
        }

        return @Struct(.auto, null, &names, &types, &@splat(.{}));
    }
    fn name(field: Field) []const u8 {
        return switch (field) {
            .StateActive => "state_active",
            .Cache => "cache",
            .Plan => "plan",
            .ValueOutput => "value_output",
            .IterationValue => "iteration_value",
            .LoopFields => "loop_fields",
            .DeferredLists => "deferred_lists",
        };
    }

    fn fieldsFor(comptime form: Form) []const Field {
        if (generated) {
            const grouping = comptime plan(form);

            return if (grouping.second) |second| &.{ grouping.first, second } else &.{grouping.first};
        }

        return switch (form) {
            .Represented => &.{ .Cache, .StateActive },
            .Borrowed => &.{.StateActive},
            .Adapter => &.{ .Cache, .Plan },
            .Value => &.{.ValueOutput},
            .Iteration => &.{.IterationValue},
            .Projected => &.{.LoopFields},
            .Deferred => &.{.DeferredLists},
        };
    }
    fn plan(comptime form: Form) Plan {
        var fixed = std.heap.FixedBufferAllocator.init(&.{});

        return entry.executeValue(fixed.allocator(), form) catch unreachable;
    }
};

pub const Represent = struct {
    const AstWriterStorage = @import("../construction/publication.zig").Writer;
    const zx = @import("zx");
    const emission = @import("conversion.zig").Emission;

    pub fn activate(self: *Lower) Lower.Error!Scope.Frame(.Represented) {
        const cache = if (self.cache.state.count != 0) try represent(self) else Cache.empty;

        return Scope.activate(self, .Represented, .{ .cache = cache, .state_active = true });
    }
    fn represent(self: *Lower) Lower.Error!Cache {
        const entry = @import("generated_convert_represented_cache");
        const Input = std.meta.Child(entry.Input);
        var arena = std.heap.ArenaAllocator.init(self.workspace);
        var storage: [1024]u8 = undefined;
        var memory = std.heap.BufferFirstAllocator.init(&storage, arena.allocator());

        defer arena.deinit();

        const scratch = memory.allocator();
        const map = self.cache.state;

        const source: Input = .{
            .count = map.count,
            .metadata = map.metadata.items,
            .keys = map.keys.items,
            .values = map.values.items,
            .types = self.program.expressions.types,
            .queries = zx.columns.slice(@FieldType(Input, "queries"), self.state_plan.queries),
        };

        const jobs = entry.executeIn(scratch, &source) catch |err| return failure(err);
        const converted = try scratch.alloc(u32, jobs.slots.len);

        for (jobs.values, jobs.layouts, converted) |value, layout, *result| {
            const id: ?ir.TypeId = if (layout) |row| @fromBackingInt(row) else null;
            result.* = @backingInt(try emit(self, id, @fromBackingInt(value)));
        }

        return publish(self.allocator, source.keys, jobs.slots, converted);
    }
    fn publish(allocator: std.mem.Allocator, keys: []const u32, slots: []const u64, values: []const u32) Lower.Error!Cache {
        const entry = @import("generated_state_entry_publish");
        const input: std.meta.Child(entry.Input) = .{ .keys = keys, .slots = slots, .values = values };
        const output = entry.executeState(allocator, &input) catch |err| return failure(err);

        return .{ .state = zx.columns.view(@FieldType(Cache, "state"), output) };
    }
    fn emit(self: *Lower, layout: ?ir.TypeId, value: node.ExpressionId) Lower.Error!node.ExpressionId {
        const entry = @import("generated_state_entry_emit");
        const EmitCall = std.meta.Child(entry.Input);
        const EmitInput = std.meta.Child(@FieldType(EmitCall, "entry"));
        const Context = std.meta.Child(@FieldType(EmitInput, "context"));
        var scratch = std.heap.ArenaAllocator.init(self.workspace);
        var buffer: [std.heap.page_size_min]u8 = undefined;
        var buffered = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

        defer scratch.deinit();

        const allocator = buffered.allocator();
        var boundary: emission.Capture = undefined;
        const capture = emission.captureBoundary(self, &boundary);
        const common = if (layout) |id| try emission.prepareMode(self, allocator, id, value, .Value, capture) else null;

        const context: Context = .{
            .capture = capture,
            .expression_base = @intCast(self.builder.nodes.expressions.tags.items.len),
            .statement_base = @intCast(self.builder.nodes.statements.tags.items.len),
            .field_base = @intCast(self.builder.nodes.field_columns.count()),
            .serial = self.serial,
        };

        const input: EmitInput = .{ .context = &context, .conversion = if (common) |*prepared| prepared else null, .value = @backingInt(value) };
        const ast_writer = AstWriterStorage.init(self);
        const writer = ast_writer.bind();

        const call: EmitCall = .{
            .frame = @ptrCast(self),
            .writer = @ptrCast(&writer),
            .entry = &input,
        };

        const root = entry.executeIn(allocator, &call) catch |err| return failure(err);

        return @fromBackingInt(root);
    }
    fn failure(err: anyerror) Lower.Error {
        return switch (err) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
            else => @panic("invalid state entry conversion"),
        };
    }
};
