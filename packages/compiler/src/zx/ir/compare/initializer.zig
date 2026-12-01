const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const projection = @import("function.zig").Projection;
const Initializer = @import("../../modules/project.zig").SourceStoreInitializer;
const empty_control: ir.ControlTable = .{};

pub fn source(table: *const ir.FunctionTable, row: u32, initial: Initializer.Borrowed, mapping: []const u32) bool {
    const entry = @import("generated_source_ir_initializer_compare");
    const Input = std.meta.Child(entry.Input);
    const Headers = std.meta.Child(@FieldType(Input, "headers"));
    const Body = std.meta.Child(@FieldType(Input, "body"));
    const Types = std.meta.Child(@FieldType(Input, "types"));
    const Ids = std.meta.Child(@FieldType(Types, "symbols"));
    const program = initial.program;
    const headers = zx.columns.borrow(Headers, table);
    const symbols = ids(Ids, table.symbols[row].types, program.symbols.types);
    const expressions = ids(Ids, table.expressions[row].types, program.expressions.types);

    const input: Input = .{
        .headers = &headers,
        .row = row,
        .identity = initial.identity,
        .ownership = @fromBackingInt(@backingInt(program.output_ownership)),
        .input_type = @backingInt(program.input_type),
        .output_type = @backingInt(program.output_type),
        .root = if (program.body.root) |root| @backingInt(root) else null,
        .types = &.{ .symbols = &symbols, .expressions = &expressions, .mapping = mapping },
        .body = &.{
            .groups = projection.groups(@FieldType(Body, "groups"), .initializer),
            .table = std.mem.asBytes(table),
            .pointer_size = @sizeOf(*const ir.SymbolTable),
            .right = &.{
                std.mem.asBytes(&ir.FunctionStorage.empty_stores),
                std.mem.asBytes(&program.symbols),
                std.mem.asBytes(&program.expressions),
                std.mem.asBytes(if (program.body.root == null) &empty_control else program.body.control),
                std.mem.asBytes(&ir.FunctionStorage.empty_contracts),
            },
        },
    };

    var fixed = std.heap.FixedBufferAllocator.init(&.{});

    return entry.executeIn(fixed.allocator(), &input) catch unreachable;
}

fn ids(comptime Target: type, left: []const u32, right: []const u32) Target {
    return .{ .left = left, .right = right, .left_bytes = std.mem.sliceAsBytes(left), .right_bytes = std.mem.sliceAsBytes(right) };
}
