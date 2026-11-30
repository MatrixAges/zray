const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Nodes = @import("../nodes.zig");

pub fn attributes(comptime Target: type, source: *const ir.FunctionView, store_mode: ir.StoreMode) Target {
    const native = source.signature.external;

    return .{
        .ownership = @fromBackingInt(@intCast(@backingInt(source.signature.output_ownership))),
        .store_mode = @fromBackingInt(@intCast(@backingInt(store_mode))),
        .root = if (source.body.root) |id| @backingInt(id) else null,
        .allocator_argument = if (native) |value| value.allocator_argument else false,
        .io_argument = if (native) |value| value.io_argument else false,
        .process_argument = if (native) |value| value.process_argument else false,
        .expand_tuple = if (native) |value| value.expand_tuple else false,
        .fallible = if (native) |value| value.fallible else false,
        .concurrent = if (native) |value| value.concurrent else false,
    };
}

pub fn typeMapping(comptime Target: type, mapping: Nodes.TypeMap) Target {
    return switch (mapping) {
        .mapped => |ids| .{ .kind = .Dense, .dense = @ptrCast(ids), .sparse = &.{}, .planned = &.{}, .first = 0, .prefix = 0, .count = 0 },
        .identity => |count| .{ .kind = .Range, .dense = &.{}, .sparse = &.{}, .planned = &.{}, .first = 0, .prefix = 0, .count = count },
    };
}

pub fn idMapping(comptime Target: type, mapping: anytype) Target {
    return switch (mapping) {
        .indexed => |ids| .{ .kind = .Sparse, .dense = &.{}, .sparse = @ptrCast(ids), .planned = &.{}, .first = 0, .prefix = 0, .count = 0 },
        .range => |range| .{ .kind = .Range, .dense = &.{}, .sparse = &.{}, .planned = &.{}, .first = range.first, .prefix = range.prefix, .count = range.count },
    };
}
