const std = @import("std");
const ir = @import("zx").ir;
const options = @import("parser_options");
const borrow = @import("canonical/borrow.zig");

pub fn validate(program: ir.Program) bool {
    if (comptime !options.generated_parser) return @import("seed_native_modules.zig").validate(program);

    const generated = @import("generated_native_modules");
    const Input = std.meta.Child(generated.Input);
    const Table = std.meta.Child(@FieldType(Input, "table"));
    const table = ir.TypeTable.borrow(Table, program.types);

    const input: Input = .{
        .table = &table,
        .modules = borrow.pointer(@FieldType(Input, "modules"), &program.native_modules),
    };

    var storage: [0]u8 = undefined;
    var fixed = std.heap.FixedBufferAllocator.init(&storage);
    var arena = std.heap.ArenaAllocator.init(fixed.allocator());

    defer arena.deinit();

    return generated.execute(&arena, &input) catch unreachable;
}
