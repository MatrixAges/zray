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
};
