//! Column-wise operations over the shared tables, which store each row field in its own list. A table view has the
//! same fields as its storage, each holding that list's items.
const std = @import("std");
const zx = @import("zx");
const Source = @import("frontend").project.Source;

/// The length of every column of `Storage`.
pub fn Lengths(comptime Storage: type) type {
    return LengthWords(Storage, usize);
}

fn LengthWords(comptime Storage: type, comptime Word: type) type {
    return [@typeInfo(Storage).@"struct".field_names.len]Word;
}

pub fn measureAs(comptime Word: type, storage: anytype) LengthWords(@TypeOf(storage.*), Word) {
    var result: LengthWords(@TypeOf(storage.*), Word) = undefined;

    inline for (@typeInfo(@TypeOf(storage.*)).@"struct".field_names, 0..) |name, index| result[index] = @field(storage, name).items.len;

    return result;
}

pub fn words(bytes: []const u8) zx.memory.ReadColumn {
    const width = @sizeOf(usize);

    return .{ .bytes = bytes, .count = bytes.len / width, .stride = width, .offset = 0 };
}

pub fn bindTransfers(columns: []zx.memory.column_transfer.Column, storage: anytype, source: anytype) void {
    inline for (@typeInfo(@TypeOf(storage.*)).@"struct".field_names, 0..) |name, index| {
        columns[index] = zx.memory.column_transfer.bind(&@field(storage, name), @field(source, name), false, true);
    }
}

/// Writes the selected ranges into reserved tails, sharing the payloads owned by the earlier analysis.
pub fn transplantSeed(allocator: std.mem.Allocator, ranges: anytype) std.mem.Allocator.Error!void {
    inline for (ranges) |range| {
        inline for (@typeInfo(@TypeOf(range.storage.*)).@"struct".field_names, 0..) |name, index| {
            try @field(range.storage, name).ensureUnusedCapacity(allocator, range.end[index] - range.start[index]);
        }
    }

    inline for (ranges) |range| {
        inline for (@typeInfo(@TypeOf(range.storage.*)).@"struct".field_names, 0..) |name, index| {
            @field(range.storage, name).appendSliceAssumeCapacity(@field(range.source, name)[range.start[index]..range.end[index]]);
        }
    }
}

pub const SourceColumns = struct {
    paths: zx.memory.TextColumn,
    texts: zx.memory.TextColumn,
    count: usize,
    pub fn init(sources: []const Source) SourceColumns {
        return .{
            .paths = zx.memory.borrowTextColumn("path", sources),
            .texts = zx.memory.borrowTextColumn("source", sources),
            .count = sources.len,
        };
    }

    pub fn view(self: *const SourceColumns, comptime View: type) View {
        return .{ .paths = @ptrCast(&self.paths), .texts = @ptrCast(&self.texts) };
    }
};
