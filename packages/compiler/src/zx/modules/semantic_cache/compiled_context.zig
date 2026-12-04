const std = @import("std");
const zx = @import("zx");
const Library = @import("../compiled.zig").Library;
const encode_value = @import("binary/encode_value.zig");
const rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "SemanticCompiledContext", "semantic_compiled_context");

const PartCollector = struct {
    allocator: std.mem.Allocator,
    parts: std.ArrayList([]const u8) = .empty,
    pub fn bytes(self: *PartCollector, value: []const u8) std.mem.Allocator.Error!void {
        try self.parts.append(self.allocator, try self.allocator.dupe(u8, value));
    }
    pub fn text(self: *PartCollector, value: []const u8) std.mem.Allocator.Error!void {
        try self.column(value);
    }
    pub fn column(self: *PartCollector, value: []const u8) std.mem.Allocator.Error!void {
        const len: u64 = value.len;

        try self.bytes(std.mem.asBytes(&len));
        try self.parts.append(self.allocator, value);
    }
};

pub fn digest(allocator: std.mem.Allocator, libraries: []const Library) std.mem.Allocator.Error![32]u8 {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const scratch = arena.allocator();
    const Input = std.meta.Child(rule.Input);
    const EntryPtr = std.meta.Elem(@typeInfo(@FieldType(Input, "libraries")).optional.child);
    const Entry = std.meta.Child(EntryPtr);
    const items = try scratch.alloc(EntryPtr, libraries.len);

    for (libraries, items) |library, *slot| {
        var collector: PartCollector = .{ .allocator = scratch };

        try encode_value.write(&collector, library);

        const item = try scratch.create(Entry);

        item.* = .{ .instance = library.instance, .artifact = library.artifact, .parts = collector.parts.items };
        slot.* = item;
    }

    const encoded = rule.executeIn(scratch, &.{ .libraries = items, .base = null, .libraries_digest = null }) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
        else => unreachable,
    };

    return encoded[0..32].*;
}

pub fn combine(base: [32]u8, libraries: [32]u8) [32]u8 {
    var buffer: [2048]u8 = undefined;
    var fixed = std.heap.FixedBufferAllocator.init(&buffer);
    const encoded = rule.executeIn(fixed.allocator(), &.{ .libraries = null, .base = &base, .libraries_digest = &libraries }) catch unreachable;

    return encoded[0..32].*;
}
