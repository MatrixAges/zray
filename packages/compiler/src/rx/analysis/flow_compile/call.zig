const std = @import("std");
const rx = @import("rx");
const zx = @import("zx");
const frontend = @import("frontend");
const Compiler = @import("../flow_compile.zig");
const Module = @import("../module.zig");
const Self = @This();
const generated = @import("rx_options").generated_graph;

row: u32,
invocation: Module.Call,
input: ?*const rx.ast.Attribute,
loop_condition: ?*const rx.ast.Attribute,
pub fn prepare(compiler: *Compiler, row: u32, work: *Self) Compiler.Error!void {
    const options = compiler.inputs;
    const id = options.ids[row];
    const base = options.shared_functions;
    const callee = try @import("../project/mixed/state.zig").programView(compiler.metadataAllocator(), base.at(@backingInt(id)), id, base, options.types, options.native_modules);
    const input = options.calls.items(.input)[row];

    work.row = row;
    work.input = input;
    work.loop_condition = options.calls.items(.loop_condition)[row];
    work.invocation.function_id = id;
    work.invocation.callee = callee;
    work.invocation.store_initializers = options.store_initializers;
    work.invocation.input_omitted = input == null;
    work.invocation.loop = null;
    work.invocation.getters = options.calls.items(.getters)[row];
    work.invocation.callee_suffix = null;

    if (comptime !generated) try work.seedLoop(compiler);
}

pub fn lowerLoop(self: *Self, compiler: *Compiler, field: ?u32) Compiler.Error!void {
    const input_type = self.invocation.callee.input_type;

    if (field) |index| {
        const name = compiler.types.get(input_type).object.names[index];

        if (std.zig.Token.getKeyword(name) == null) {
            self.invocation.loop = .{ .field = index };

            return;
        }
    }

    self.invocation.loop = .{
        .predicate = try compiler.keep(try compiler.loopPredicate(self.loop_condition.?.*, input_type)),
    };
}

pub fn rejectLoop(self: *const Self, compiler: *Compiler) Compiler.Error {
    const location = self.loop_condition.?.value_location;

    compiler.issue = .{ .location = location, .issue = .{
        .code = .type_mismatch,
        .span = .{ .start = location.offset, .end = location.offset },
        .message = "Loop requires the same non-void input and output type for its Call",
    } };

    return error.InvalidFlow;
}

fn seedLoop(self: *Self, compiler: *Compiler) Compiler.Error!void {
    const predicate = self.loop_condition orelse return;
    const callee = self.invocation.callee;

    if (callee.input_type != callee.output_type or callee.input_type == frontend.types.scalarId(.void)) {
        return self.rejectLoop(compiler);
    }

    const text = std.mem.trim(u8, predicate.value, " \t\r\n");
    const prefix = "$in.";

    if (std.mem.startsWith(u8, text, prefix)) {
        const name = text[prefix.len..];
        const value = compiler.types.get(callee.input_type);

        if (std.zig.isValidId(name) and value == .object) {
            const boolean = @backingInt(frontend.types.scalarId(.bool));

            for (value.object.names, value.object.types, 0..) |field, type_id, index| {
                if (type_id == boolean and std.mem.eql(u8, field, name)) {
                    self.invocation.loop = .{ .field = @intCast(index) };

                    return;
                }
            }
        }
    }

    return self.lowerLoop(compiler, null);
}

pub fn bindGetters(self: *const Self, compiler: *Compiler) Compiler.Error!void {
    try @import("../store/references.zig").Bindings.typed(&compiler.bindings, compiler.binding_allocator, self.invocation.getters);
}

pub fn argument(self: *Self, compiler: *Compiler) Compiler.Error!void {
    const attribute = self.input.?;
    const expected = self.invocation.callee.input_type;

    self.invocation.argument = if (@import("../project/prepare.zig").CallInputs.input(compiler.inputs.arguments, self.row)) |parsed|
        try compiler.valueParsed(parsed, attribute.*, expected, compiler.retain_metadata)

    else
        try compiler.value(attribute.*, expected, compiler.retain_metadata);
}

pub fn unit(self: *Self, compiler: *Compiler) Compiler.Error!void {
    self.invocation.argument = try @import("../call.zig").unit(compiler.metadataAllocator(), compiler.owner, compiler.types, compiler.inputs.calls.items(.node)[self.row].location);
}

pub fn publish(self: *Self, compiler: *Compiler, outputs: *frontend.expressions.BindingStorage, result: Compiler.Result) Compiler.Error!u32 {
    try result.publish(compiler.binding_allocator, outputs);

    self.invocation.out = result.name;

    return compiler.appendCall(self.invocation);
}
