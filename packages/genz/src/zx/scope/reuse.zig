const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const entry = @import("generated_scope_reuse");
const Input = std.meta.Child(entry.Input);
const Environment = std.meta.Child(@FieldType(Input, "matching"));

pub const Matching = struct {
    types: std.meta.Child(@FieldType(Environment, "types")),
    state_members: std.meta.Child(@FieldType(Environment, "state_members")),
    stack_members: std.meta.Child(@FieldType(Environment, "stack_members")),
    cache: std.meta.Child(@FieldType(Environment, "cache")),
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
            .types = &self.types,
            .state_members = &self.state_members,
            .stack_members = &self.stack_members,
            .symbol_types = program.symbols.types,
            .flags = std.mem.sliceAsBytes(flags),
            .selected = lowering.state_plan.selected,
            .borrowed = lowering.state_plan.borrowed,
            .state_active = lowering.state_active,
            .iteration = lowering.iteration_value != null,
            .loop_fields = lowering.loop_fields != null,
            .cache = &self.cache,
        };
    }
};

pub fn applyNames(lowering: *Lower, updates: anytype) void {
    for (updates) |update| lowering.names[@intCast(update.symbol)] = update.name;
}

pub fn publishSeed(self: *const @import("reuse/seed.zig"), lowering: *Lower, output: *std.ArrayList(node.Statement), index: usize) Lower.Error!?node.Block {
    if (!(try self.append(lowering, output, index))) return null;

    return try lowering.builder.statements(output.items);
}
