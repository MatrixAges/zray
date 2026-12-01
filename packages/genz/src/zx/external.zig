const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const node = @import("../node.zig");
const Lower = @import("lower.zig");
const generated = @import("genz_options").generated_analysis;
const seed = @import("external_seed.zig");
const failure = @import("construction/publication.zig").failure;

pub fn lower(self: *Lower, function: *const ir.Signature, index: usize) Lower.Error!node.Declaration {
    if (!generated) return seed.lower(self, function, index);

    const entry = @import("generated_external_body");
    const Input = std.meta.Child(entry.Input);
    const implementation = function.external.?;
    const row = @backingInt(function.input_type);
    const output = @backingInt(function.output_type);
    const writer = @import("construction/publication.zig").Writer.init(self);

    const input: Input = .{
        .native = self.native_names[@backingInt(implementation.module)],
        .member = implementation.member,
        .allocator_argument = implementation.allocator_argument,
        .io_argument = implementation.io_argument,
        .process_argument = implementation.process_argument,
        .expand_tuple = implementation.expand_tuple,
        .fallible = implementation.fallible,
        .input_kind = self.program.types.kinds[row],
        .input_scalar = self.program.types.first[row],
        .input_count = self.program.types.second[row],
        .opaque_output = self.program.typeOf(function.output_type) == .native_reference and self.program.types.first[output] == 0,
        .writer = zx.columns.pointer(@FieldType(Input, "writer"), &writer.bind()),
    };

    var scratch = std.heap.ArenaAllocator.init(self.workspace);
    var buffer: [std.heap.page_size_min]u8 = undefined;
    var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();

    const result = entry.executeIn(memory.allocator(), &input) catch |err| return failure(err);

    self.uses_allocator = result.uses_allocator;

    var declaration = try prototype(self, function, index);

    declaration.body = @import("construction/publication.zig").unpackSpan(result.span);

    return .{ .function = declaration };
}

pub fn prototype(self: *Lower, function: *const ir.Signature, index: usize) Lower.Error!node.Function {
    if (!generated) return seed.prototype(self, function, index);

    const entry = @import("generated_external_prototype");
    const Input = std.meta.Child(entry.Input);
    const Bases = std.meta.Child(@FieldType(Input, "bases"));
    const implementation = function.external.?;
    const input_type = try self.typeExpr(function.input_type);
    const output_type = try self.typeExpr(function.output_type);
    const bases = @import("construction/publication.zig").snapshot(Bases, self);

    const input: Input = .{
        .index = @intCast(index),
        .input_type = @backingInt(input_type),
        .output_type = @backingInt(output_type),
        .io_argument = implementation.io_argument,
        .process_argument = implementation.process_argument,
        .fallible = implementation.fallible,
        .errors = implementation.errors,
        .bases = &bases,
    };

    var scratch = std.heap.ArenaAllocator.init(self.workspace);
    var buffer: [std.heap.page_size_min]u8 = undefined;
    var memory = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

    defer scratch.deinit();

    const result = entry.executeIn(memory.allocator(), &input) catch |err| return failure(err);

    return @import("construction/publication.zig").publishPrototype(self, result, true);
}
