const std = @import("std");
const allocator = std.heap.page_allocator;
pub const Mapping = []align(std.heap.page_size_min) u8;

const Entry = struct {
    chunk: *anyopaque,
    mapping: Mapping,
    next: ?*Entry,
};

var first: ?*Entry = null;
var mutex: std.atomic.Mutex = .unlocked;

pub fn register(chunk: *anyopaque, mapping: Mapping) !void {
    const entry = try allocator.create(Entry);

    while (!mutex.tryLock()) std.atomic.spinLoopHint();

    defer mutex.unlock();

    entry.* = .{ .chunk = chunk, .mapping = mapping, .next = first };
    first = entry;
}

pub fn lookup(chunk: *anyopaque, comptime remove: bool) ?Mapping {
    while (!mutex.tryLock()) std.atomic.spinLoopHint();

    var link = &first;

    while (link.*) |entry| : (link = &entry.next) {
        if (entry.chunk != chunk) continue;

        const mapping = entry.mapping;

        if (remove) link.* = entry.next;

        mutex.unlock();

        if (remove) allocator.destroy(entry);

        return mapping;
    }

    mutex.unlock();

    return null;
}
