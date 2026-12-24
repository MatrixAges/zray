const std = @import("std");
const builtin = @import("builtin");
const frontend = @import("frontend");
const zx = @import("zx");
const ir = zx.ir;
const root = @import("../root.zig");
const host_input = frontend.project.compiled.host_input;
const Binary = host_input.Binary;
pub const architecture: u32 = (@as(u32, @sizeOf(usize)) << 8) | switch (builtin.cpu.arch.endian()) { .little => 1, .big => 2 };

pub fn encode(allocator: std.mem.Allocator, library: *const root.Result) root.codec.Error![]u8 {
    try frontend.project.compiled.validate(allocator, library.graph());

    var temp = std.heap.ArenaAllocator.init(allocator);

    defer temp.deinit();

    const Input = Binary.encode.ValueInput;
    const Functions = @FieldType(Input, "functions");
    var exports: host_input.GraphView.ExportView(@FieldType(Input, "exports")) = undefined;

    exports.init(library.exports);

    const init_rows = zx.memory.borrowReadFields(host_input.GraphView.initializer_fields, library.store_initializers);
    var functions: Functions = undefined;
    var external: zx.facade.DerefOne(@FieldType(Functions, "external")) = undefined;

    ir.FunctionTable.bind(Functions, &functions, &external, &library.program.functions);

    const out = Binary.encode.executeCanonical(temp.allocator(), .{
        .ir_version = zx.ir_version, .architecture = architecture,
        .table = ir.TypeTable.borrow(@FieldType(Input, "table"), library.program.types),
        .origins = Binary.origins.Table.borrow(@FieldType(Input, "origins"), library.nominal_types),
        .origin_names = library.nominal_types.names,
        .natives = zx.columns.columns(@FieldType(Input, "natives"), library.program.native_modules),
        .exports = exports.input, .initializers = init_rows.bind(@FieldType(Input, "initializers")), .functions = functions,
    }) catch |err| return @import("materialize.zig").mapErr(err);

    return allocator.dupe(u8, out.bytes orelse return error.InvalidLibrary);
}

pub fn writeFile(io: std.Io, file: std.Io.File, allocator: std.mem.Allocator, library: *const root.Result) !void {
    const bytes = try encode(allocator, library);

    defer allocator.free(bytes);

    try file.writePositionalAll(io, bytes, 0);
}
