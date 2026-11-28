const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const data = @import("nominal_data");

pub fn append(allocator: std.mem.Allocator, items: *data.Storage, types: ir.TypeTable, first: usize, origin: data.Origin) std.mem.Allocator.Error!void {
    if (!@import("parser_options").generated_parser) {
        for (first..types.count()) |index| {
            const name = types.at(index).nominalName() orelse continue;

            try items.append(allocator, .{
                .type_id = @fromBackingInt(@intCast(index)),
                .origin = try data.copy(allocator, origin),
                .name = name,
            });
        }

        return;
    }

    std.debug.assert(first <= types.count());

    const rule = @import("generated_origin_production");
    const Input = std.meta.Child(rule.Input);

    const input: Input = .{
        .kinds = types.kinds,
        .labels = types.labels,
        .first = first,
        .origin_kind = switch (origin) {
            .source => 0,
            .native => 1,
            .external => 2,
        },
    };

    var scratch = std.heap.ArenaAllocator.init(allocator);

    defer scratch.deinit();

    const delta = zx.columns.invoke(rule.executeValue, scratch.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
        else => unreachable,
    };

    const added = delta.ids.len;

    if (added == 0) return;
    try items.ids.ensureUnusedCapacity(allocator, added);
    try items.kinds.ensureUnusedCapacity(allocator, added);
    try items.names.ensureUnusedCapacity(allocator, added);
    try items.owners.ensureUnusedCapacity(allocator, added);
    try items.members.ensureUnusedCapacity(allocator, added);

    const owned = try data.copy(allocator, origin);

    const owner = switch (owned) {
        .source, .native => |value| value,
        .external => |value| value.module,
    };

    const member = if (owned == .external) owned.external.member else "";

    items.ids.appendSliceAssumeCapacity(delta.ids);
    items.kinds.appendSliceAssumeCapacity(delta.kinds);
    items.names.appendSliceAssumeCapacity(delta.names);
    items.owners.appendNTimesAssumeCapacity(owner, added);
    items.members.appendNTimesAssumeCapacity(member, added);
}
