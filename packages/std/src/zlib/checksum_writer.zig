const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;

/// Online checksumming allocating writer for direct-mode decompression.
/// Preserves full output history in `writer.buffer[0..writer.end]` for LZ77/Zstd
/// backreferences while incrementally updating `hasher` on every drain/rebase/sync
/// so checksums are computed while output chunks are hot in L1/L2 cache.
pub fn ChecksumWriter(comptime Hasher: type) type {
    return struct {
        const Self = @This();
        allocator: Allocator,
        hasher: Hasher,
        hashed_end: usize = 0,
        err: ?Allocator.Error = null,
        writer: Writer,
        const vtable: Writer.VTable = .{
            .drain = drain,
            .flush = noopFlush,
            .rebase = rebase,
        };
        pub fn init(allocator: Allocator, hasher: Hasher) Self {
            return .{
                .allocator = allocator,
                .hasher = hasher,
                .writer = .{
                    .buffer = &.{},
                    .vtable = &vtable,
                },
            };
        }
        pub fn initCapacity(allocator: Allocator, hasher: Hasher, capacity: usize) Allocator.Error!Self {
            var self = init(allocator, hasher);

            if (capacity != 0) try self.ensureTotalCapacityPrecise(capacity);

            return self;
        }
        pub fn deinit(self: *Self) void {
            if (self.writer.buffer.len != 0) {
                self.allocator.free(self.writer.buffer);
            }

            self.writer.buffer = &.{};
            self.writer.end = 0;
        }
        pub fn written(self: *const Self) []const u8 {
            return self.writer.buffer[0..self.writer.end];
        }
        pub fn sync(self: *Self) void {
            if (comptime Hasher != void) {
                if (self.writer.end > self.hashed_end) {
                    self.hasher.update(self.writer.buffer[self.hashed_end..self.writer.end]);

                    self.hashed_end = self.writer.end;
                }
            }
        }
        pub fn toOwnedSlice(self: *Self) Allocator.Error![]u8 {
            const old_memory = self.writer.buffer;
            const buffered_len = self.writer.end;

            if (old_memory.len == 0) return &.{};

            if (buffered_len == 0) {
                self.allocator.free(old_memory);

                self.writer.buffer = &.{};
                self.writer.end = 0;

                return &.{};
            }

            if (self.allocator.remap(old_memory, buffered_len)) |resized| {
                self.writer.buffer = &.{};
                self.writer.end = 0;

                return resized;
            }

            const result = try self.allocator.alloc(u8, buffered_len);

            @memcpy(result, old_memory[0..buffered_len]);
            self.allocator.free(old_memory);
            self.writer.buffer = &.{};
            self.writer.end = 0;

            return result;
        }
        pub fn ensureUnusedCapacity(self: *Self, additional_count: usize) Allocator.Error!void {
            const needed = std.math.add(usize, self.writer.end, additional_count) catch return error.OutOfMemory;

            if (self.writer.buffer.len >= needed) return;

            const better = std.ArrayList(u8).growCapacity(needed);

            return self.ensureTotalCapacityPrecise(better);
        }
        pub fn ensureTotalCapacityPrecise(self: *Self, new_capacity: usize) Allocator.Error!void {
            const old_memory = self.writer.buffer;

            if (old_memory.len >= new_capacity) return;

            if (old_memory.len != 0) {
                if (self.allocator.remap(old_memory, new_capacity)) |resized| {
                    self.writer.buffer = resized;

                    return;
                }
            }

            const new_memory = try self.allocator.alloc(u8, new_capacity);
            const saved = old_memory[0..self.writer.end];

            @memcpy(new_memory[0..saved.len], saved);

            if (old_memory.len != 0) self.allocator.free(old_memory);

            self.writer.buffer = new_memory;
        }
        fn drain(w: *Writer, data: []const []const u8, splat: usize) Writer.Error!usize {
            const self: *Self = @fieldParentPtr("writer", w);

            self.sync();

            const count = Writer.countSplat(data, splat);

            self.ensureUnusedCapacity(count) catch |e| {
                self.err = e;

                return error.WriteFailed;
            };

            for (data[0 .. data.len - 1]) |bytes| {
                @memcpy(self.writer.buffer[self.writer.end..][0..bytes.len], bytes);

                self.writer.end += bytes.len;
            }

            const pattern = data[data.len - 1];

            switch (pattern.len) {
                0 => {},
                1 => {
                    @memset(self.writer.buffer[self.writer.end..][0..splat], pattern[0]);

                    self.writer.end += splat;
                },
                else => for (0..splat) |_| {
                    @memcpy(self.writer.buffer[self.writer.end..][0..pattern.len], pattern);

                    self.writer.end += pattern.len;
                },
            }

            self.sync();

            return count;
        }
        fn rebase(w: *Writer, preserve: usize, capacity: usize) Writer.Error!void {
            const self: *Self = @fieldParentPtr("writer", w);

            self.sync();

            const preserve_total = std.math.add(usize, preserve, capacity) catch {
                self.err = error.OutOfMemory;

                return error.WriteFailed;
            };

            const end_total = std.math.add(usize, self.writer.end, capacity) catch {
                self.err = error.OutOfMemory;

                return error.WriteFailed;
            };

            const needed = @max(preserve_total, end_total);

            if (self.writer.buffer.len < needed) {
                self.ensureTotalCapacityPrecise(std.ArrayList(u8).growCapacity(needed)) catch |e| {
                    self.err = e;

                    return error.WriteFailed;
                };
            }
        }

        fn noopFlush(_: *Writer) Writer.Error!void {}
    };
}
