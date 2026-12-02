const std = @import("std");
const node = @import("../../node.zig");
const ir = @import("zx").ir;
const Lower = @import("../lower.zig");
const scope = @import("../state_value/root.zig").Scope;
const body = @import("body.zig");
const Errors = ?[]const []const u8;

pub fn lower(self: *Lower, temporary: std.mem.Allocator, id: ir.FunctionId, argument: ir.ExprId) Lower.Error!body.Result {
    const saved = scope.activate(self, .Adapter, .{ .cache = .{ .allocator = self.allocator }, .plan = .{ .flags = &.{} } });

    defer saved.restore();

    const result = try invoke(self, id, argument);

    return body.run(self, temporary, .{
        .name = "call",
        .prototype_only = true,
        .errors = knownErrors(self, id),
        .adapter = result,
    });
}

fn invoke(self: *Lower, id: ir.FunctionId, argument: ir.ExprId) Lower.Error!node.ExpressionId {
    const context = @import("context.zig");

    context.reset(self, .Adapter);

    try context.clear(self);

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
