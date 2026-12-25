const std = @import("std");
const rows = @import("rows.zig");
const reference_rows = @import("reference_rows.zig");
pub const AtomicRows = @import("atomic_rows.zig");
pub const loadAtomicCell = AtomicRows.load;
pub const ReferenceColumn = reference_rows.Column;
pub const borrowReferenceColumn = reference_rows.Column.borrow;
pub const borrowReferenceColumnAs = reference_rows.Column.borrowAs;
pub const readReferencedBytes = reference_rows.Column.readBytes;
pub const borrowReferenceRows = reference_rows.borrowRows;
pub const readBorrowedRowText = reference_rows.borrowedText;
pub const sameBorrowedBytes = reference_rows.sameBorrowedBytes;
pub const NamedRows = rows.NamedRows;
pub const borrowNamedRows = rows.borrowNames;
pub const TextColumn = rows.TextColumn;
pub const IndirectTextColumn = rows.IndirectTextColumn;
pub const ReadColumn = rows.ReadColumn;
pub const ListColumn = rows.ListColumn;
pub const borrowProjectedText = rows.borrowProjectedText;
pub const borrowTextColumn = rows.borrowText;
pub const borrowTextSlice = rows.borrowTextSlice;
pub const borrowReadColumn = rows.borrowColumn;
pub const borrowNestedColumn = rows.borrowNested;
pub const columnFieldLayout = rows.fieldLayout;
pub const borrowOptionalU32Column = rows.borrowOptionalU32;
pub const borrowOptionalU8Column = rows.borrowOptionalU8;
pub const borrowListPath = rows.borrowListPath;
pub const borrowReferencedTextColumn = rows.borrowReferencedText;
pub const borrowReferencedTextPath = rows.borrowReferencedTextPath;
pub const borrowListColumn = rows.borrowList;
pub const borrowOptionalListColumn = rows.borrowOptionalList;
pub const borrowNestedListColumn = rows.borrowNestedList;
pub const borrowSliceColumn = rows.borrowSliceColumn;
pub const borrowSliceLengths = rows.borrowSliceLengths;
pub const requireColumnBounds = rows.requireColumnBounds;
pub const readTextColumn = rows.readText;
pub const readTextListColumn = rows.readTextList;
pub const readColumnIndex = rows.readColumnIndex;
pub const readColumnU32List = rows.readColumnU32List;
pub const readColumnU64List = rows.readColumnU64List;
pub const readColumnU32Lists = rows.readColumnU32Lists;
pub const readFixedBytes = rows.readFixedBytes;
pub const readColumnOptionalU32 = rows.readColumnOptionalU32;
pub const readColumnOptionalU8 = rows.readColumnOptionalU8;
pub const listLength = rows.listLength;
pub const optionalListLength = rows.optionalListLength;
pub const readOptionalTextListItem = rows.readOptionalTextListItem;
pub const readListText = rows.readListText;
pub const readListOptionalText = rows.readListOptionalText;
pub const borrowListBytes = rows.borrowListBytes;
pub const readListBool = rows.readListBool;
pub const readListIndex = rows.readListIndex;
pub const readListU64 = rows.readListU64;
pub const readListOptionalU32 = rows.readListOptionalU32;
pub const Scalar = rows.Scalar;
pub const readScalarKind = rows.readScalarKind;
pub const borrowScalarPayload = rows.borrowScalarPayload;
pub const readScalarFloat = rows.readScalarFloat;
pub const borrowScalarList = rows.borrowScalarList;
pub const borrowScalarListBytes = rows.borrowScalarListBytes;
pub const scalarStride = rows.scalarStride;

pub inline fn requireAllocation(success: bool) std.mem.Allocator.Error!void {
    if (!success) return error.OutOfMemory;
}

pub inline fn borrowU8Range(source: []const u8, first: u64, count: u64) error{IndexOutOfBounds}![]const u8 {
    return borrowRange(u8, source, first, count);
}

pub inline fn borrowU32Range(source: []const u32, first: u64, count: u64) error{IndexOutOfBounds}![]const u32 {
    return borrowRange(u32, source, first, count);
}

pub inline fn borrowU64Range(source: []const u64, first: u64, count: u64) error{IndexOutOfBounds}![]const u64 {
    return borrowRange(u64, source, first, count);
}

pub inline fn borrowStringRange(source: []const []const u8, first: u64, count: u64) error{IndexOutOfBounds}![]const []const u8 {
    return borrowRange([]const u8, source, first, count);
}

pub inline fn floatFromBits(bits: u64) f64 {
    return @bitCast(bits);
}

inline fn borrowRange(comptime T: type, source: []const T, first: u64, count: u64) error{IndexOutOfBounds}![]const T {
    if (first > source.len or count > source.len - first) return error.IndexOutOfBounds;

    return source[@intCast(first)..][0..@intCast(count)];
}

extern fn zxc_rt_ct_reserve_one(target_ptr: [*]const u8, target_len: usize, count: u64, out_pos: *u64) callconv(.c) bool;
extern fn zxc_rt_ct_copy_range(target_ptr: [*]const u8, target_len: usize, offset: u64, row: u64, count: u64) callconv(.c) void;

extern fn zxc_rt_ct_retain_item(
    target_ptr: [*]const u8,
    target_len: usize,
    from: u64,
    to: u64,
    texts_data: ?[*]const []const u8,
    texts_len: usize,
    has_texts: bool,
) callconv(.c) bool;

extern fn zxc_rt_ct_release_item(target_ptr: [*]const u8, target_len: usize, row: u64) callconv(.c) void;
extern fn zxc_rt_ct_advance_length(target_ptr: [*]const u8, target_len: usize, added: u64) callconv(.c) void;

pub const column_transfer = struct {
    pub const reserveOne = reserveTransferColumn;
    pub const copyRange = copyTransferRange;
    pub const retainItem = retainTransferItem;
    pub const releaseItem = releaseTransferItem;
    pub const advanceLength = advanceLengthSlot;
};

pub fn reserveTransferColumn(target: []const u8, count: u64) std.mem.Allocator.Error!u64 {
    var pos: u64 = undefined;

    try requireAllocation(zxc_rt_ct_reserve_one(target.ptr, target.len, count, &pos));

    return pos;
}

pub inline fn copyTransferRange(target: []const u8, offset: u64, row: u64, count: u64) void {
    zxc_rt_ct_copy_range(target.ptr, target.len, offset, row, count);
}

pub fn retainTransferItem(target: []const u8, from: u64, to: u64, texts: ?[]const []const u8) bool {
    const items: []const []const u8 = texts orelse &.{};
    const data = if (items.len == 0) null else items.ptr;

    return zxc_rt_ct_retain_item(target.ptr, target.len, from, to, data, items.len, texts != null);
}

pub inline fn releaseTransferItem(target: []const u8, row: u64) void {
    zxc_rt_ct_release_item(target.ptr, target.len, row);
}

pub inline fn advanceLengthSlot(target: []const u8, added: u64) void {
    zxc_rt_ct_advance_length(target.ptr, target.len, added);
}
