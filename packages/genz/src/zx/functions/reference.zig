const std = @import("std");
const zx = @import("zx");
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const requests = @import("requests.zig");
const Variant = requests.Variant;
const entry = @import("generated_function_reference");
const Input = std.meta.Child(entry.Input);
const Target = std.meta.Child(@FieldType(Input, "target"));

pub fn prepare(self: *const Lower, id: zx.ir.FunctionId, variant: Variant) Target {
    const module = if (self.function_modules) |modules| modules[@backingInt(id)] else null;

    return .{
        .id = @backingInt(id),
        .variant = switch (variant) {
            .regular => .Regular,
            .value => .Value,
        },
        .module = module,
        .recursive = id == self.self_function,
        .local_regular = self.local_regular_function,
    };
}

pub fn lower(self: *Lower, id: zx.ir.FunctionId, variant: Variant) Lower.Error!node.ExpressionId {
    const target = prepare(self, id, variant);

    const input: Input = .{
        .frame = @ptrCast(self),
        .writer = @ptrCast(self),
        .target = &target,
    };

    var scratch = std.heap.ArenaAllocator.init(self.workspace);
    var buffer: [std.heap.page_size_min]u8 = undefined;
    var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();

    const temporary = memory.allocator();
    const root = entry.executeIn(temporary, &input, requests.Publisher{ .lowering = self }) catch |err| return failure(err);

    return @fromBackingInt(root);
}

pub fn failure(err: anyerror) Lower.Error {
    return switch (err) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
        else => @panic("invalid function reference emission"),
    };
}
