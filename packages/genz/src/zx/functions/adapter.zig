const std = @import("std");
const ir = @import("zx").ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const scope = @import("../state_value/root.zig").Scope;
const body = @import("body.zig");
const Errors = ?[]const []const u8;

pub fn lower(self: *Lower, temporary: std.mem.Allocator, id: ir.FunctionId, argument: ir.ExprId) Lower.Error!@import("generated_lower_function_body").Output {
    const saved = scope.activate(self, .Adapter, .{ .cache = .empty, .plan = .{ .flags = &.{} } });

    defer saved.restore();

    const result = try invoke(self, id, argument);

    return body.run(self, temporary, .{
        .name = "call",
        .prototype_only = true,
        .errors = knownErrors(self, id),
        .adapter = result,
    });
}

pub fn build(self: *Lower, id: ir.FunctionId) Lower.Error!?node.Declaration {
    if (!seedEligible(self, id)) return null;

    const errors = try @import("zx").error_effects.programWith(self.allocator, self.program, self.function_errors);
    const argument = seedArgument(self, errors orelse &.{}) orelse return null;
    const saved = scope.activate(self, .Adapter, .{ .cache = .empty, .plan = .{ .flags = &.{} } });

    defer saved.restore();

    const result = try invoke(self, id, argument);
    const prelude = try @import("body.zig").Prelude.emit(self, .{ .exported = false, .io = false, .process = false });
    const references = try self.referenceBlock();
    const returned = try self.builder.statements(&.{.{ .result = result }});
    var function = try self.prototype("call", false);

    function.body = try @import("../../node/blocks.zig").join(
        self.allocator,
        self.builder.nodes,
        &.{ prelude.start, references.start, returned.start },
        &.{ prelude.len, references.len, returned.len },
    );

    return .{ .function = function };
}

fn invoke(self: *Lower, id: ir.FunctionId, argument: ir.ExprId) Lower.Error!node.ExpressionId {
    const context = @import("context.zig");

    context.reset(self, .Adapter);

    if (@import("genz_options").generated_analysis) {
        try context.clear(self);
    } else {
        @memset(self.used, false);
        @memset(self.cache_reads, 0);
    }

    self.used[0] = true;

    try self.cache.put(self.allocator, argument, try self.builder.identifier("in"));

    return @import("../invocation/execute.zig").Value.pointerInvocation(self, .{
        .function = id,
        .argument = argument,
        .stores = &.{},
    });
}

pub fn facts(self: *const Lower, id: ir.FunctionId, selection: anytype, eligibility: anytype, argument: anytype) void {
    const program = self.program;
    const table = program.expressions;
    const queries = self.state_plan.queries;

    eligibility.* = .{
        .value = self.value_functions[@backingInt(id)],
        .tasks = self.entry_flags.tasks,
        .io = self.entry_flags.io,
        .process = self.entry_flags.process,
        .stores = program.stores.count() != 0,
        .contracts = program.contracts.count() != 0,
        .input = @fromBackingInt(@backingInt(queries[@backingInt(program.input_type)])),
        .output = @fromBackingInt(@backingInt(queries[@backingInt(program.output_type)])),
    };

    argument.* = .{
        .kinds = @import("../../node/view.zig").slice(@FieldType(@TypeOf(argument.*), "kinds"), table.kinds),
        .payloads = table.payloads,
        .references = table.references,
        .errors = knownErrors(self, id) orelse &.{},
    };

    selection.* = .{ .eligibility = eligibility, .argument = argument };
}

fn knownErrors(self: *const Lower, id: ir.FunctionId) Errors {
    return if (self.function_errors) |known| known[@backingInt(id)] else null;
}

fn seedEligible(self: *const Lower, id: ir.FunctionId) bool {
    const program = self.program;

    if (!self.value_functions[@backingInt(id)] or self.entry_flags.tasks or self.entry_flags.io or self.entry_flags.process) return false;
    if (program.stores.count() != 0 or program.contracts.count() != 0) return false;

    return self.state_plan.represented(program, program.output_type) or
        self.state_plan.represented(program, program.input_type) or
        self.state_plan.inlineRows(program, program.input_type);
}

fn seedArgument(self: *const Lower, errors: []const []const u8) ?ir.ExprId {
    const table = self.program.expressions;

    for (errors) |name| {
        if (std.mem.eql(u8, name, "OutOfMemory")) break;
    } else return null;

    for (0..table.count()) |row| {
        const expression = table.at(@intCast(row));

        if (expression.value == .reference and @backingInt(expression.value.reference) == 0) return @fromBackingInt(@as(u32, @intCast(row)));
    }

    return null;
}
