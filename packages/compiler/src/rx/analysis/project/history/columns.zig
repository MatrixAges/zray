//! Column-wise operations over the shared tables, which store each row field in its own list. A table view has the
//! same fields as its storage, each holding that list's items.
const std = @import("std");
const zx = @import("zx");
const Source = @import("frontend").project.Source;

/// The length of every column of `Storage`.
pub fn Lengths(comptime Storage: type) type {
    return [@typeInfo(Storage).@"struct".field_names.len]usize;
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

pub const SourceColumns = struct {
    paths: zx.memory.TextColumn,
    texts: zx.memory.TextColumn,
    pub fn init(sources: []const Source) SourceColumns {
        return .{
            .paths = zx.memory.borrowTextColumn("path", sources),
            .texts = zx.memory.borrowTextColumn("source", sources),
        };
    }

    pub fn view(self: *const SourceColumns, comptime View: type) View {
        return .{ .paths = @ptrCast(&self.paths), .texts = @ptrCast(&self.texts) };
    }
};
