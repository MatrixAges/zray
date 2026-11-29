const std = @import("std");
const zx = @import("zx");

pub fn context(allocator: std.mem.Allocator, stateful: bool) std.mem.Allocator.Error![]u8 {
    return render(allocator, @import("generated_node_context"), stateful);
}

pub fn runner(allocator: std.mem.Allocator, stateful: bool) std.mem.Allocator.Error![]u8 {
    return render(allocator, @import("generated_node_runner"), stateful);
}

pub fn enqueue(allocator: std.mem.Allocator, stateful: bool) std.mem.Allocator.Error![]u8 {
    return render(allocator, @import("generated_node_enqueue"), stateful);
}

pub fn task(allocator: std.mem.Allocator, stateful: bool) std.mem.Allocator.Error![]u8 {
    return render(allocator, @import("generated_node_task"), stateful);
}

fn render(allocator: std.mem.Allocator, comptime entry: type, stateful: bool) std.mem.Allocator.Error![]u8 {
    const input: std.meta.Child(entry.Input) = .{ .stateful = stateful };

    return @import("../../render.zig").generatedChunks(allocator, entry, &input);
}

pub const napi = struct {
    pub const Error = std.mem.Allocator.Error || error{UnsupportedNodeType};

    pub fn render(allocator: std.mem.Allocator, types: zx.ir.TypeTable, input_id: zx.ir.TypeId, output_id: zx.ir.TypeId) Error![]u8 {
        var arena = std.heap.ArenaAllocator.init(allocator);

        defer arena.deinit();

        const entry = @import("generated_node_napi");
        const Input = std.meta.Child(entry.Input);
        const table = zx.ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "types")), types);
        const input: Input = .{ .types = &table, .input = @backingInt(input_id), .output = @backingInt(output_id) };
        const output = zx.columns.invoke(entry.executeValue, arena.allocator(), &input) catch |err| return failure(err);

        switch (output.status) {
            .Unsupported => return error.UnsupportedNodeType,
            .Invalid => return error.OutOfMemory,
            .Ready => {},
        }

        return @import("../../render.zig").chunkBytes(allocator, output.chunks);
    }
    fn failure(err: anyerror) std.mem.Allocator.Error {
        return switch (err) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
            else => @panic("invalid N-API module AST"),
        };
    }
};
