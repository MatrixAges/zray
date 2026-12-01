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
        if (comptime @import("genz_options").generated_analysis) unreachable;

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

pub fn emitPendingStore(self: *Lower, output: *@import("../../../node/blocks.zig").DeclarationSequence.Output) Lower.Error!void {
    if (!@import("genz_options").generated_analysis) return @import("../../store/transaction_seed.zig").declaration(self, output);

    const std = @import("std");
    const publication = @import("../../construction/publication.zig");
    const entry = @import("generated_store_pending_type");
    const Input = std.meta.Child(entry.Input);
    const Types = std.meta.Child(@FieldType(Input, "types"));

    const request: Types = .{
        .frame = @ptrCast(self),
        .ids = self.program.stores.types,
    };

    const ast_writer = publication.Writer.init(self);
    const writer = ast_writer.bind();

    const input: Input = .{
        .writer = @ptrCast(&writer),
        .types = &request,
        .name = self.pending_name,
    };

    var scratch = std.heap.ArenaAllocator.init(self.workspace);
    var buffer: [std.heap.page_size_min]u8 = undefined;
    var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();

    const span = entry.executeIn(memory.allocator(), &input) catch |err| return publication.failure(err);
    const declarations = publication.unpackSpan(span);

    try output.spans.append(.{ .start = declarations.start, .len = declarations.len });
}

pub fn emitModuleEntry(frame: *Frame) Error!void {
    return @import("../../entry/seed.zig").declarations(frame.lowering, &frame.output);
}

pub fn emitModuleValueEntry(frame: *Frame) Error!void {
    return @import("../../entry/values_seed.zig").declarations(frame.lowering, &frame.output);
}

pub fn emitModuleParallelAllocator(frame: *Frame) Error!void {
    const output = if (frame.function == null) &frame.suffix else &frame.output;

    return ParallelAllocator.append(frame.lowering, output);
}

pub fn suffixSeed(frame: *Frame) Error!void {
    if (frame.lowering.uses_parallel) try emitModuleParallelAllocator(frame);

    for (frame.comparisons.rows.items) |type_id| {
        const self = frame.lowering;

        try frame.suffix.append(self.allocator, try @import("../../comparison/seed.zig").ordering(self, type_id));
    }
}

const ParallelAllocator = struct {
    pub fn append(self: *Lower, output: *@import("../../../node/blocks.zig").DeclarationSequence.Output) Lower.Error!void {
        if (!@import("genz_options").generated_analysis) {
            const value = try @import("../../allocator_seed.zig").lower(self, false);

            return output.append(self.allocator, .{ .constant = .{ .name = "zx_parallel_allocator", .value = value } });
        }

        unreachable;
    }
};

pub fn bindNativeNames(self: *Lower, rows: []const ?u32) Error!void {
    const declarations = &self.builder.nodes.declaration_rows;
    const names = declarations.payloads.constant.fields.name.values.items;
    const aliases = try self.allocator.alloc([]const u8, rows.len);

    for (aliases, rows) |*name, row| name.* = if (row) |id| names[declarations.offsets.items[id]] else "";

    self.native_names = aliases;
}
