const std = @import("std");
const zx = @import("zx");
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const publication = @import("../construction/publication.zig");
const generated = @import("genz_options").generated_analysis;
const seed = @import("transaction_seed.zig");

pub fn active(self: *const Lower) bool {
    if (!generated) return seed.active(self);

    const entry = @import("generated_store_transaction");
    const Input = std.meta.Child(entry.Input);

    const input: Input = .{
        @fromBackingInt(@backingInt(self.program.store_mode)),
        self.program.stores.count(),
    };

    var memory = std.heap.FixedBufferAllocator.init(&.{});

    return entry.executeIn(memory.allocator(), &input) catch unreachable;
}

pub fn declaration(self: *Lower, output: *@import("../../node/blocks.zig").DeclarationSequence.Output) Lower.Error!void {
    if (!generated) return seed.declaration(self, output);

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

    const declarations = (entry.executeIn(memory.allocator(), &input) catch |err| return publication.failure(err)) orelse return;

    output.appendColumns(self.allocator, declarations, true) catch |err| return publication.failure(err);
}

pub fn initialize(self: *Lower) Lower.Error!node.Block {
    var body: std.ArrayList(node.Statement) = .empty;

    try seed.initialize(self, &body);

    return self.builder.statements(body.items);
}

pub fn finish(self: *Lower) Lower.Error!node.Block {
    if (seed.active(self) and !zx.ir.terminates(self.program.body.block())) {
        return self.builder.statements(&.{.{ .expression = try seed.commit(self) }});
    }

    return .{};
}
