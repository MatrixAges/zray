const std = @import("std");
const zx = @import("zx");
const Library = @import("../compiled.zig").Library;
const Graph = @import("../compiled.zig").Graph;
const GraphView = @import("../compiled/host/input.zig").GraphView.View;
const rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "SemanticCompiledContext", "semantic_compiled_context");

pub fn digest(allocator: std.mem.Allocator, libraries: []const Library) std.mem.Allocator.Error![32]u8 {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const scratch = arena.allocator();
    const Input = std.meta.Child(rule.Input);
    const LibraryInput = std.meta.Child(@typeInfo(@FieldType(Input, "library")).optional.child);
    const EntryPtr = std.meta.Elem(@typeInfo(@FieldType(Input, "entries")).optional.child);
    const Entry = std.meta.Child(EntryPtr);
    const GraphShape = std.meta.Child(@FieldType(LibraryInput, "graph"));
    const items = try scratch.alloc(EntryPtr, libraries.len);

    for (libraries, items) |*library, *slot| {
        const graph: Graph = .{
            .program = library.program,
            .exports = library.exports,
            .nominal_types = library.nominal_types,
            .store_initializers = library.store_initializers,
        };

        var view: GraphView(GraphShape) = undefined;

        view.init(&graph);

        const hash = try run(scratch, &.{
            .library = &.{
                .instance = library.instance,
                .artifact = library.artifact,
                .file = library.program.file_name,
                .stores = zx.columns.pointer(@FieldType(LibraryInput, "stores"), &library.program.stores),
                .graph = &view.input,
            },
            .entries = null,
            .base = null,
            .libraries_digest = null,
        });

        const item = try scratch.create(Entry);

        item.* = .{ .instance = library.instance, .artifact = library.artifact, .hash = hash };
        slot.* = item;
    }

    const encoded = try run(scratch, &.{ .library = null, .entries = items, .base = null, .libraries_digest = null });

    return encoded[0..32].*;
}

fn run(scratch: std.mem.Allocator, input: rule.Input) std.mem.Allocator.Error![]const u8 {
    return rule.executeIn(scratch, input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
        else => unreachable,
    };
}

pub fn combine(base: [32]u8, libraries: [32]u8) [32]u8 {
    var buffer: [2048]u8 = undefined;
    var fixed = std.heap.FixedBufferAllocator.init(&buffer);
    const encoded = rule.executeIn(fixed.allocator(), &.{ .library = null, .entries = null, .base = &base, .libraries_digest = &libraries }) catch unreachable;

    return encoded[0..32].*;
}
