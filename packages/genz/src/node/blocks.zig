const Owner = @This();
const std = @import("std");
const zx = @import("zx");
const node = @import("../node.zig");
const Storage = @import("storage.zig");
const Declarations = @import("stored.zig").Declarations;
const generated = @import("genz_options").generated_analysis;
const Pair = packed struct(u64) { count: u32, start: u32 };
const Layout = struct { start: u64, count: u64, append: bool };
pub const Sequence = Spans(node.Block, "statements");
pub const DeclarationSpans = Spans(Declarations, "declaration_rows");

/// Collect committed row spans in output order.
fn Spans(comptime Span: type, comptime field: []const u8) type {
    return struct {
        const Self = @This();
        storage: *Storage,
        scratch: std.mem.Allocator,
        parts: std.ArrayList(u64) = .empty,
        last: u64 = 0,
        pub fn deinit(self: *Self) void {
            self.parts.deinit(self.scratch);
        }

        pub fn clearRetainingCapacity(self: *Self) void {
            self.parts.clearRetainingCapacity();

            self.last = 0;
        }
        pub fn append(self: *Self, span: Span) std.mem.Allocator.Error!void {
            return self.merge(&.{}, @bitCast(Pair{ .count = span.len, .start = span.start }), false);
        }
        pub fn extend(self: *Self, suffix: *const Self) std.mem.Allocator.Error!void {
            return self.merge(suffix.parts.items, suffix.last, self == suffix);
        }
        fn merge(self: *Self, parts: []const u64, last: u64, aliases: bool) std.mem.Allocator.Error!void {
            const entry = @import("generated_node_span_merge");

            const input: std.meta.Child(entry.Input) = .{
                .last = self.last,
                .parts = parts,
                .tail = last,
            };

            var fixed = std.heap.FixedBufferAllocator.init(&.{});
            const result = zx.columns.invoke(entry.executeValue, fixed.allocator(), &input) catch unreachable;

            try self.parts.ensureUnusedCapacity(self.scratch, @intCast(result.count));
            if (result.head) |span| self.parts.appendAssumeCapacity(span);
            if (result.bridge) |span| self.parts.appendAssumeCapacity(span);

            const remaining = if (aliases and result.suffix.len != 0) self.parts.items[1..][0..result.suffix.len] else result.suffix;

            self.parts.appendSliceAssumeCapacity(remaining);

            self.last = result.last;
        }
        pub fn finish(self: *Self, allocator: std.mem.Allocator) std.mem.Allocator.Error!Span {
            return self.collectSpan(allocator, true);
        }
        pub fn block(self: *Self, allocator: std.mem.Allocator) std.mem.Allocator.Error!Span {
            return self.collectSpan(allocator, false);
        }
        fn collectSpan(self: *Self, allocator: std.mem.Allocator, comptime at_tail: bool) std.mem.Allocator.Error!Span {
            const rows = &@field(self.storage, field);

            return build(Span, allocator, rows, &.{}, &.{}, self.parts.items, self.last, at_tail, null);
        }
    };
}

/// The supplied spans refer to previously committed statements.
pub fn join(allocator: std.mem.Allocator, storage: *Storage, starts: []const u32, counts: []const u32) std.mem.Allocator.Error!node.Block {
    return if (generated)
        build(node.Block, allocator, &storage.statements, starts, counts, &.{}, 0, false, null)
    else
        collectSeed(node.Block, allocator, &storage.statements, starts, counts, false);
}

pub fn joinStatementSpans(allocator: std.mem.Allocator, storage: *Storage, spans: []const u64, at_tail: bool) std.mem.Allocator.Error!node.Block {
    return build(node.Block, allocator, &storage.statements, &.{}, &.{}, spans, 0, at_tail, null);
}

/// Publish a block at the end of the statement table so a caller can append to it.
pub fn tail(allocator: std.mem.Allocator, storage: *Storage, starts: []const u32, counts: []const u32) std.mem.Allocator.Error!node.Block {
    return if (generated)
        build(node.Block, allocator, &storage.statements, starts, counts, &.{}, 0, true, null)
    else
        collectSeed(node.Block, allocator, &storage.statements, starts, counts, true);
}

pub fn appendSpans(allocator: std.mem.Allocator, storage: *Storage, request: anytype) std.mem.Allocator.Error!void {
    const count: u64 = request.count;

    if (request.declarations) {
        _ = try build(Declarations, allocator, &storage.declaration_rows, request.starts, request.counts, request.parts, request.last, false, count);
    } else {
        _ = try build(node.Block, allocator, &storage.statements, request.starts, request.counts, request.parts, request.last, false, count);
    }
}

fn build(comptime Span: type, allocator: std.mem.Allocator, rows: anytype, starts: []const u32, counts: []const u32, parts: []const u64, last: u64, at_tail: bool, append_count: ?u64) std.mem.Allocator.Error!Span {
    const entry = @import("generated_node_block_collect");
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    var scratch_buf: [1024]u8 = undefined;
    var fallback = std.heap.BufferFirstAllocator.init(&scratch_buf, arena.allocator());

    const input: std.meta.Child(entry.Input) = .{
        .starts = starts,
        .counts = counts,
        .parts = parts,
        .last = last,
        .at_tail = at_tail,
        .append_count = append_count,
        .sources = &.{ .tags = std.mem.sliceAsBytes(rows.tags.items), .offsets = rows.offsets.items },
    };

    const result = zx.columns.invoke(entry.executeValue, fallback.allocator(), &input) catch |err| return failure(err);

    try rows.tags.ensureUnusedCapacity(allocator, result.tags.len);
    try rows.offsets.ensureUnusedCapacity(allocator, result.offsets.len);

    const tags = rows.tags.unusedCapacitySlice()[0..result.tags.len];

    @memcpy(std.mem.sliceAsBytes(tags), result.tags);

    rows.tags.items.len += result.tags.len;

    rows.offsets.appendSliceAssumeCapacity(result.offsets);

    return .{ .start = result.start, .len = result.len };
}

fn collectSeed(comptime Span: type, allocator: std.mem.Allocator, rows: anytype, starts: []const u32, counts: []const u32, at_tail: bool) std.mem.Allocator.Error!Span {
    std.debug.assert(starts.len == counts.len);

    const start = rows.tags.items.len;
    const layout = measureSeed(starts, counts, start, at_tail);

    if (!layout.append) return .{ .start = @intCast(layout.start), .len = @intCast(layout.count) };
    if (layout.count > std.math.maxInt(u32) - start) return error.OutOfMemory;

    const length: usize = @intCast(layout.count);

    try rows.tags.ensureUnusedCapacity(allocator, length);
    try rows.offsets.ensureUnusedCapacity(allocator, length);

    const tags = rows.tags.unusedCapacitySlice()[0..length];
    const offsets = rows.offsets.unusedCapacitySlice()[0..length];
    var target: usize = 0;

    for (starts, counts) |first, count| {
        @memcpy(tags[target..][0..count], rows.tags.items[first..][0..count]);
        @memcpy(offsets[target..][0..count], rows.offsets.items[first..][0..count]);

        target += count;
    }

    rows.tags.items.len += length;
    rows.offsets.items.len += length;

    return .{ .start = @intCast(start), .len = @intCast(length) };
}

fn measureSeed(starts: []const u32, counts: []const u32, end: usize, at_tail: bool) Layout {
    var first: u64 = 0;
    var length: u64 = 0;
    var contiguous = true;

    for (starts, counts) |start, count| {
        if (count == 0) continue;

        if (length == 0) {
            first = start;
        } else if (start != first + length) {
            contiguous = false;
        }

        length += count;
    }

    if (length == 0) return .{ .start = if (at_tail) end else 0, .count = 0, .append = false };

    const borrow = contiguous and (!at_tail or first + length == end);

    return .{ .start = if (borrow) first else end, .count = length, .append = !borrow };
}

fn failure(err: anyerror) std.mem.Allocator.Error {
    return switch (err) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
        else => unreachable,
    };
}

pub const DeclarationSequence = struct {
    const Stored = @import("stored.zig").Declarations;
    const import_rows = @import("import_payloads.zig").Dense;
    const DeclarationRuns = Owner.DeclarationSpans;
    pub const Output = if (generated) Batch else std.ArrayList(node.Declaration);

    pub fn init(storage: *Storage, scratch: std.mem.Allocator) Output {
        return if (generated) .{ .spans = .{ .storage = storage, .scratch = scratch } } else .empty;
    }

    pub fn finish(output: *Output, storage: *Storage, allocator: std.mem.Allocator) std.mem.Allocator.Error!Stored {
        if (generated) return output.spans.finish(allocator);

        return storage.declarations(allocator, output.items);
    }
    pub const Batch = struct {
        spans: DeclarationRuns,
        pub fn deinit(self: *Batch) void {
            self.spans.deinit();
        }
        pub fn append(self: *Batch, allocator: std.mem.Allocator, value: node.Declaration) std.mem.Allocator.Error!void {
            const span = try self.spans.storage.declarations(allocator, &.{value});

            try self.spans.append(span);
        }
        pub fn appendColumns(self: *Batch, allocator: std.mem.Allocator, source: anytype, comptime borrow_text: bool) import_rows.Error!void {
            const storage = &self.spans.storage.declaration_rows;
            const start = storage.tags.items.len;

            if (borrow_text) {
                try import_rows.appendBorrowingText(allocator, storage, source);
            } else {
                try import_rows.append(allocator, storage, source);
            }

            try self.spans.append(.{ .start = @intCast(start), .len = @intCast(source.tags.len) });
        }
    };
};
