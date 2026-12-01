const Lower = @import("../../lower.zig");
const Frame = @import("frame.zig");
const Error = Lower.Error;

pub fn emitModuleStandard(frame: *Frame) Error!void {
    const self = frame.lowering;
    const std_import = try self.builtin(.import, &.{try self.builder.string("std")});

    try frame.output.append(self.allocator, .{ .constant = .{ .name = "std", .value = std_import } });
}

pub fn emitModuleImports(frame: *Frame) Error!void {
    const self = frame.lowering;

    const selected = frame.function orelse {
        self.native_names = try @import("../../imports/seed.zig").lower(self, &frame.output);

        return;
    };

    const external = self.program.functions.native_modules[@backingInt(selected)].?;
    const modules = self.program.native_modules;
    const module = modules.at(external);
    const native_names = try self.allocator.alloc([]const u8, modules.count());

    @memset(native_names, "");

    native_names[external] = "zx_native";
    self.native_names = native_names;

    const value = try self.builtin(.import, &.{try self.builder.string(module.import_name)});

    try frame.output.append(self.allocator, .{ .constant = .{ .name = "zx_native", .value = value } });
}

pub fn emitModuleTypes(frame: *Frame) Error!void {
    return @import("../../types.zig").lower(frame.lowering, &frame.output, false);
}

pub fn emitModuleStore(frame: *Frame) Error!void {
    return emitPendingStore(frame.lowering, &frame.output);
}

pub const emitPendingStore = @import("../../store/transaction_seed.zig").declaration;

pub fn emitModuleEntry(frame: *Frame) Error!void {
    return @import("../../entry/seed.zig").declarations(frame.lowering, &frame.output);
}

pub fn emitModuleValueEntry(frame: *Frame) Error!void {
    return @import("../../entry/values_seed.zig").declarations(frame.lowering, &frame.output);
}

pub fn suffixSeed(frame: *Frame) Error!void {
    const self = frame.lowering;

    if (self.uses_parallel) {
        const output = if (frame.function == null) &frame.suffix else &frame.output;
        const value = try @import("../../allocator_seed.zig").lower(self, false);

        try output.append(self.allocator, .{ .constant = .{ .name = "zx_parallel_allocator", .value = value } });
    }

    for (frame.comparisons.rows.items) |type_id| {
        try frame.suffix.append(self.allocator, try @import("../../comparison/seed.zig").ordering(self, type_id));
    }
}
