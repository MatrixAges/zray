const std = @import("std");
const ir = @import("zx").ir;
const Module = @import("../modules.zig");
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const borrow = @import("zx").memory;
const Frame = @import("../module/execution/frame.zig");
const ast = @import("../construction/publication.zig");
const parameter_fields = .{ .name = "name", .value = "value", .default_value = "default_value", .comptime_parameter = "comptime_parameter" };

fn prepare(function: node.Function, columns: *borrow.ReadFields(parameter_fields), parameters: anytype, result: anytype) @TypeOf(result) {
    columns.* = borrow.borrowReadFields(parameter_fields, function.parameters);
    parameters.* = columns.bind(@TypeOf(parameters.*));

    result.* = .{
        .parameters = parameters,
        .return_type = @backingInt(function.return_type),
        .abi_export = function.abi_export,
        .calling_convention = if (function.calling_convention) |id| @backingInt(id) else null,
    };

    return result;
}

pub fn Buffers(comptime Result: type) type {
    const Prototype = std.meta.Child(@typeInfo(@FieldType(Result, "regular")).optional.child);

    return struct {
        columns: [2]borrow.ReadFields(parameter_fields),
        parameters: [2]std.meta.Child(@FieldType(Prototype, "parameters")),
        prototypes: [2]Prototype,
        result: Result,
        pub fn read(self: *@This(), lower: *Lower, row: anytype) Lower.Error!*const Result {
            var selected = @import("../functions/scope.zig").inherit(lower, .Signature);

            if (row.native) {
                const signature = ir.SignatureTable.read(&selected.program.functions, row.id);
                const regular = try @import("../external.zig").prototype(&selected, &signature, row.id);
                self.result = .{ .regular = self.bind(0, regular), .value = null };
            } else {
                try selected.selectFunction(@fromBackingInt(row.id));

                self.result = .{
                    .regular = if (row.regular) self.bind(0, try selected.prototype("signature", false)) else null,
                    .value = if (row.value) self.bind(1, try selected.valuePrototype("signature")) else null,
                };
            }

            return &self.result;
        }
        fn bind(self: *@This(), index: usize, prototype: node.Function) *const Prototype {
            return prepare(prototype, &self.columns[index], &self.parameters[index], &self.prototypes[index]);
        }
    };
}

pub fn lowerUnits(self: *Lower, names: []const []const u8, units: []const Module.FunctionUnit) Module.Error!@import("../../node/stored.zig").Declarations {
    const entry = @import("generated_lower_module_signatures");
    const columns = borrow.borrowReadFields(.{ .ids = "id", .regular = "regular" }, units);
    const storage = ast.Writer.init(self);
    const writer = storage.bind();
    var frame = Frame.init(self);

    defer frame.deinit();
    frame.install();

    if (!try frame.run(entry, &.{
        .writer = @ptrCast(&writer),
        .units = &columns.bind(std.meta.Child(@FieldType(std.meta.Child(entry.Input), "units"))),
        .names = names,
        .native_modules = self.program.functions.native_modules,
        .value_functions = self.value_functions,
    })) return error.InvalidFunction;

    return frame.output.spans.finish(self.allocator);
}
