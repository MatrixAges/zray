const std = @import("std");
const ir = @import("zx").ir;
const Module = @import("../modules.zig");
const Lower = @import("../lower.zig");
const zx = @import("zx");
const borrow = zx.memory;
const Frame = @import("../module/execution/frame.zig");
const ast = @import("../construction/publication.zig");
const Body = @import("../functions/body.zig");

pub fn Buffers(comptime Result: type) type {
    const Prototype = std.meta.Child(@typeInfo(@FieldType(Result, "regular")).optional.child);

    return struct {
        prototypes: [2]Prototype,
        result: Result,
        pub fn read(self: *@This(), parent: *Lower, temporary: std.mem.Allocator, row: anytype) Lower.Error!*const Result {
            var selected = @import("../functions/scope.zig").inherit(parent, .Signature);

            try selected.selectFunction(@fromBackingInt(row.id));

            self.result = .{
                .regular = if (row.regular) try self.lower(&selected, temporary, 0, false) else null,
                .value = if (row.value) try self.lower(&selected, temporary, 1, true) else null,
            };

            return &self.result;
        }
        fn lower(self: *@This(), selected: *Lower, temporary: std.mem.Allocator, index: usize, value: bool) Lower.Error!*const Prototype {
            const prototype = try Body.run(selected, temporary, .{
                .name = "signature",
                .prototype_only = true,
                .aggregate = value,
            });

            self.prototypes[index] = .{
                .columns = zx.columns.pointer(@FieldType(Prototype, "columns"), prototype.parameters),
                .return_type = prototype.return_type,
                .abi_export = false,
                .calling_convention = null,
            };

            return &self.prototypes[index];
        }
    };
}

pub fn lowerUnits(self: *Lower, names: []const []const u8, units: []const Module.FunctionUnit) Module.Error!@import("../../node/stored.zig").Declarations {
    const entry = zx.facade.Operation(@import("generated_execution_genz_facade"), "LowerModuleSignatures", "lower_module_signatures");
    const Input = std.meta.Child(entry.Input);
    const columns = borrow.borrowReadFields(.{ .ids = "id", .regular = "regular" }, units);
    const storage = ast.Writer.init(self);
    const writer = storage.bind();
    var frame = Frame.init(self);

    defer frame.deinit();
    frame.install();

    if (!try frame.run(entry, &.{
        .@"resume" = null,
        .writer = @ptrCast(&writer),
        .frame = @ptrCast(self),
        .units = &columns.bind(std.meta.Child(@FieldType(Input, "units"))),
        .names = names,
        .native_modules = self.program.functions.native_modules,
        .native_signatures = &ir.SignatureTable.borrow(std.meta.Child(@FieldType(Input, "native_signatures")), &self.program.functions),
        .value_functions = self.value_functions,
    })) return error.InvalidFunction;

    return frame.output.spans.finish(self.allocator);
}
