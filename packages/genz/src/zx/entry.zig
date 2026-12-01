const Lower = @import("lower.zig");
const node = @import("../node.zig");
const Declarations = @import("../node/blocks.zig").DeclarationSequence.Batch;

pub const Emission = struct {
    const state_value = @import("state_value/root.zig");
    pub const ViewScope = ?state_value.Scope.Frame(.Represented);
    const std = @import("std");
    const zx = @import("zx");

    pub fn body(comptime Wrapper: type, self: *Lower, output: *Declarations, temporary: std.mem.Allocator, scope: *ViewScope, request: anytype) Lower.Error!?*const Wrapper {
        self.public_value_output = request.public_value_output;
        defer self.public_value_output = false;

        var declaration = if (request.aggregate) try self.functionValue(request.name) else try self.function(request.name, request.exported);

        declaration.function.exported = true;

        try output.append(self.allocator, declaration);

        return if (request.wrapper) try wrapper(Wrapper, self, temporary, scope, declaration.function, request.state) else null;
    }

    fn wrapper(comptime Wrapper: type, self: *Lower, temporary: std.mem.Allocator, scope: *ViewScope, inner: node.Function, view: bool) Lower.Error!*const Wrapper {
        const result = try temporary.create(Wrapper);

        if (view) {
            scope.* = try state_value.enter(self);

            @import("functions/context.zig").reset(self, .StateView);
        }

        const errors = if (view) self.builder.nodes.get(inner.return_type).error_union else null;

        result.* = .{
            .name = inner.name,
            .parameters = try fields(std.meta.Child(@FieldType(Wrapper, "parameters")), temporary, inner.parameters),
            .return_type = @backingInt(inner.return_type),
            .inlined = inner.inlined,
            .errors = if (errors) |value| value.errors else null,
            .inferred = if (errors) |value| value.inferred else false,
        };

        return result;
    }
    fn fields(comptime Fields: type, allocator: std.mem.Allocator, original: []const node.Field) Lower.Error!*const Fields {
        const mapping = .{ .name = "name", .value = "value", .default_value = "default_value", .comptime_parameter = "comptime_parameter" };
        const columns = try allocator.create(zx.memory.ReadFields(mapping));
        columns.* = zx.memory.borrowReadFields(mapping, original);
        const view = try allocator.create(Fields);
        view.* = columns.bind(Fields);

        return view;
    }
};

pub const Policy = struct {
    const std = @import("std");
    const zx = @import("zx");
    const ir = zx.ir;

    pub fn select(input: std.meta.Child(@import("generated_public_entry_policy").Input)) std.meta.Child(@import("generated_public_entry_policy").Output) {
        const entry = @import("generated_public_entry_policy");
        var empty = std.heap.FixedBufferAllocator.init(&.{});
        const output = zx.columns.invoke(entry.executeValue, empty.allocator(), &input) catch unreachable;

        return zx.columns.view(std.meta.Child(entry.Output), output);
    }
    pub fn allocator(tasks: bool) bool {
        const entry = @import("generated_public_entry_base");
        const input: std.meta.Child(entry.Input) = .{ .tasks = tasks };
        var empty = std.heap.FixedBufferAllocator.init(&.{});
        const output = zx.columns.invoke(entry.executeValue, empty.allocator(), &input) catch unreachable;

        return output.forward;
    }
    pub fn forwardReference(self: *Lower) Lower.Error!?u32 {
        const entry = @import("generated_public_entry_forward");
        const Input = std.meta.Child(entry.Input);
        const Functions = std.meta.Child(@FieldType(Input, "functions"));
        const Facts = std.meta.Child(@FieldType(Input, "ownership"));
        const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Facts, "types")), self.program.types);

        const functions: Functions = .{
            .input_types = self.program.functions.input_types,
            .output_types = self.program.functions.output_types,
            .stores = zx.columns.slice(@FieldType(Functions, "stores"), self.program.functions.stores),
        };

        const facts: Facts = .{
            .types = &types,
            .selected = self.state_plan.selected,
            .counts = self.slot_counts,
            .first = self.plan.slot_first,
            .transfers = self.plan.transfers,
        };

        const input: Input = .{
            .represented_output = self.state_plan.represented(self.program, self.program.output_type),
            .control = zx.columns.pointer(@FieldType(Input, "control"), self.program.body.control),
            .root = if (self.program.body.root) |id| @backingInt(id) else null,
            .expressions = &zx.columns.borrow(std.meta.Child(@FieldType(Input, "expressions")), @as(*const ir.ExpressionTable, &self.program.expressions)),
            .stores = self.program.stores.count(),
            .contracts = self.program.contracts.count(),
            .functions = &functions,
            .values = self.value_functions,
            .flags = @as([*]const u8, @ptrCast(self.plan.flags.ptr))[0..self.plan.flags.len],
            .ownership = &facts,
            .input_type = @backingInt(self.program.input_type),
            .output_type = @backingInt(self.program.output_type),
        };

        comptime std.debug.assert(@bitSizeOf(@import("uniqueness/root.zig").Flags) == @bitSizeOf(u8));

        var empty = std.heap.FixedBufferAllocator.init(&.{});
        const output = zx.columns.invoke(entry.executeValue, empty.allocator(), &input) catch unreachable;

        return if (output) |id| @backingInt(try self.requestFunction(@fromBackingInt(id), .value)) else null;
    }
};
