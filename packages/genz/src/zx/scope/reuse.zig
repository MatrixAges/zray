const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Lower = @import("../lower.zig");
const entry = zx.facade.Operation(@import("generated_execution_genz_facade"), "LowerScopeBindings", "lower_scope_bindings");
const Input = zx.facade.DerefOne(entry.Input);
const Source = zx.facade.DerefField(Input, "Start");
const Environment = zx.facade.DerefOptionalField(Source, "matching");

pub const Matching = struct {
    types: zx.facade.DerefField(Environment, "types"),
    state_members: zx.facade.DerefField(Environment, "state_members"),
    stack_members: zx.facade.DerefField(Environment, "stack_members"),
    cache: zx.facade.DerefField(Environment, "cache"),
    pub fn view(self: *Matching, lowering: *const Lower) Environment {
        const program = &lowering.program;
        const flags = lowering.plan.flags;

        comptime std.debug.assert(@sizeOf(std.meta.Child(@TypeOf(flags))) == @sizeOf(u8));

        self.* = .{
            .types = ir.TypeTable.borrow(@TypeOf(self.types), program.types),
            .state_members = lowering.state_symbols.view(@TypeOf(self.state_members)),
            .stack_members = lowering.stack_symbols.view(@TypeOf(self.stack_members)),
            .cache = lowering.cache.view(@TypeOf(self.cache)),
        };

        return .{
            .expressions = zx.columns.pointer(@FieldType(Environment, "expressions"), &program.expressions),
            .types = zx.facade.ref(@FieldType(Environment, "types"), &self.types),
            .state_members = zx.facade.ref(@FieldType(Environment, "state_members"), &self.state_members),
            .stack_members = zx.facade.ref(@FieldType(Environment, "stack_members"), &self.stack_members),
            .symbol_types = program.symbols.types,
            .flags = std.mem.sliceAsBytes(flags),
            .selected = lowering.state_plan.selected,
            .borrowed = lowering.state_plan.borrowed,
            .unboxed = lowering.state_plan.unboxed,
            .state_active = lowering.state_active,
            .iteration = lowering.iteration_value != null,
            .loop_fields = lowering.loop_fields != null,
            .element_storage = lowering.state_plan.element_storage,
            .cache = zx.facade.ref(@FieldType(Environment, "cache"), &self.cache),
        };
    }
};

pub fn applyNames(lowering: *Lower, updates: anytype) void {
    for (updates) |update| lowering.names[@intCast(update.symbol)] = update.name;
}

pub fn applyBorrowAliases(lowering: *Lower, updates: anytype) void {
    for (updates) |update| {
        const sym: usize = @intCast(update.symbol);
        lowering.names[sym] = update.name;
        lowering.borrowed_symbols[sym] = update.borrowed;
    }
}

pub fn restoreBorrowAliases(lowering: *Lower, restore: anytype) void {
    for (restore) |item| {
        const sym: usize = @intCast(item.symbol);
        const src: usize = @intCast(item.source);

        if (lowering.used[sym]) lowering.used[src] = true;

        lowering.names[sym] = item.name;
        lowering.borrowed_symbols[sym] = item.borrowed;
    }
}

pub fn applyMutableSources(lowering: *Lower, temporary: std.mem.Allocator, sources: []const u32) ![]bool {
    const saved = try temporary.alloc(bool, sources.len);

    for (sources, 0..) |src, i| {
        if (src < lowering.mutable_symbols.len) {
            saved[i] = lowering.mutable_symbols[src];
            lowering.mutable_symbols[src] = true;
        } else {
            saved[i] = false;
        }
    }

    return saved;
}

pub fn restoreMutableSources(lowering: *Lower, sources: []const u32, saved: []const bool) void {
    var i = sources.len;

    while (i > 0) {
        i -= 1;

        const src = sources[i];

        if (src < lowering.mutable_symbols.len) lowering.mutable_symbols[src] = saved[i];
    }
}
