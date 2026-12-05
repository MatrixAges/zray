const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Lower = @import("../lower.zig");
const Members = @import("../members.zig");

pub const Registered = struct {
    state: Members.Checkpoint,
    stack: Members.Checkpoint,
    pub fn release(self: Registered, lowering: *Lower) void {
        lowering.stack_symbols.restore(self.stack);
        lowering.state_symbols.restore(self.state);
    }
};

pub fn register(self: *Lower, statements: ir.Block) Lower.Error!Registered {
    return registerLocals(self, statements, null, false);
}

pub fn scope(self: *Lower, value: ir.ScopeRow, layout: bool) Lower.Error!Registered {
    return registerLocals(self, null, value, layout);
}

fn registerLocals(self: *Lower, block: ?ir.Block, scoped: ?ir.ScopeRow, layout: bool) Lower.Error!Registered {
    const entry = @import("generated_value_block_register");
    const Parameter = @typeInfo(@TypeOf(entry.executeState)).@"fn".param_types[1].?;
    const Input = Child(Parameter);
    const Facts = Child(@FieldType(Input, "source"));
    const Scope = Child(std.meta.Child(@FieldType(Input, "scope")));
    const Block = Child(@FieldType(Input, "block"));
    const types = ir.TypeTable.borrow(Child(@FieldType(Facts, "types")), self.program.types);
    const data = facts(self, Facts, &types);
    const before: Registered = .{ .state = self.state_symbols.checkpoint(), .stack = self.stack_symbols.checkpoint() };
    const ScopeField = @typeInfo(@FieldType(Input, "scope")).optional.child;

    const block_val: Block = .{
        .control = zx.columns.pointer(@FieldType(Block, "control"), if (block) |rows| rows.control else self.program.body.control),
        .first = if (block) |rows| rows.first else 0,
        .count = if (block) |rows| rows.len else 0,
    };

    const scope_val: ?Scope = if (scoped) |rows| .{
        .layouts = read(@FieldType(Scope, "layouts"), self.layout_types),
        .symbols = read(@FieldType(Scope, "symbols"), rows.bindings.symbols),
        .values = read(@FieldType(Scope, "values"), rows.bindings.values),
        .borrows = read(@FieldType(Scope, "borrows"), rows.bindings.borrows),
        .result = @backingInt(rows.result),
        .layout = layout,
    } else null;

    const input: Input = .{
        .source = if (@typeInfo(@FieldType(Input, "source")) == .pointer) &data else data,
        .storage = storage(self, @FieldType(Input, "storage")),
        .block = if (@typeInfo(@FieldType(Input, "block")) == .pointer) &block_val else block_val,
        .scope = if (scope_val) |*s| (if (@typeInfo(ScopeField) == .pointer) s else s.*) else null,
    };

    const value = entry.executeState(self.allocator, if (@typeInfo(Parameter) == .pointer) &input else input) catch |err| return @import("../construction/publication.zig").failure(err);

    install(&self.state_symbols, value.state_count, value.state_keys, value.state_buckets);
    install(&self.stack_symbols, value.stack_count, value.stack_keys, value.stack_buckets);

    self.input_aliases = if (value.aliases) |items| zx.columns.listSlice(std.meta.Child(@TypeOf(self.input_aliases)), items) else null;
    self.projected_symbols = if (value.projected) |items| zx.columns.listSlice(std.meta.Child(@TypeOf(self.projected_symbols)), items) else null;

    return before;
}

fn install(members: *Members, count: u64, keys: anytype, buckets: @TypeOf(keys)) void {
    const index = members.current();

    index.* = .{ .count = count, .keys = zx.columns.view(@TypeOf(index.keys), keys), .buckets = zx.columns.view(@TypeOf(index.buckets), buckets) };
}

fn read(comptime Target: type, values: anytype) Target {
    if (@typeInfo(Target) == .pointer) return zx.columns.slice(Target, values);

    return zx.columns.borrowSlice(Target, values);
}

fn storage(self: *Lower, comptime Storage: type) Storage {
    const state = self.state_symbols.current();
    const stack = self.stack_symbols.current();

    return .{
        .state_count = state.count,
        .state_keys = zx.columns.view(@FieldType(Storage, "state_keys"), state.keys),
        .state_buckets = zx.columns.view(@FieldType(Storage, "state_buckets"), state.buckets),
        .stack_count = stack.count,
        .stack_keys = zx.columns.view(@FieldType(Storage, "stack_keys"), stack.keys),
        .stack_buckets = zx.columns.view(@FieldType(Storage, "stack_buckets"), stack.buckets),
        .aliases = if (self.input_aliases) |items| read(@typeInfo(@FieldType(Storage, "aliases")).optional.child, items) else null,
        .projected = if (self.projected_symbols) |items| read(@typeInfo(@FieldType(Storage, "projected")).optional.child, items) else null,
    };
}

fn facts(self: *const Lower, comptime Facts: type, types: anytype) Facts {
    return .{
        .types = if (@typeInfo(@FieldType(Facts, "types")) == .pointer) types else types.*,
        .expressions = zx.columns.pointer(@FieldType(Facts, "expressions"), &self.program.expressions),
        .symbol_types = read(@FieldType(Facts, "symbol_types"), self.program.symbols.types),
        .names = read(@FieldType(Facts, "names"), self.program.symbols.names),
        .control = zx.columns.pointer(@FieldType(Facts, "control"), self.program.body.control),
        .queries = read(@FieldType(Facts, "queries"), self.state_plan.queries),
        .selected = read(@FieldType(Facts, "selected"), self.state_plan.selected),
        .native_modules = read(@FieldType(Facts, "native_modules"), self.program.functions.native_modules),
        .constructed_outputs = read(@FieldType(Facts, "constructed_outputs"), self.constructed_outputs),
        .value_functions = read(@FieldType(Facts, "value_functions"), self.value_functions),
        .active = self.state_active,
        .value_output = self.value_output,
        .scalar = self.entry_flags.scalar,
        .tasks = self.entry_flags.tasks,
        .output_type = @backingInt(self.program.output_type),
    };
}

fn Child(comptime Value: type) type {
    return if (@typeInfo(Value) == .pointer) std.meta.Child(Value) else Value;
}
