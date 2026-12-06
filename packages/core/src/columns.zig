const std = @import("std");

pub const storage = struct {
    pub fn List(comptime Table: type, comptime name: []const u8) type {
        return std.ArrayList(std.meta.Elem(@FieldType(Table, name)));
    }
    pub fn reserve(source: anytype, allocator: std.mem.Allocator, additional: usize) std.mem.Allocator.Error!void {
        inline for (@typeInfo(@TypeOf(source.*)).@"struct".field_names) |name| {
            try @field(source, name).ensureUnusedCapacity(allocator, additional);
        }
    }

    pub fn items(comptime Table: type, source: anytype) Table {
        var result: Table = .{};

        inline for (@typeInfo(@TypeOf(source.*)).@"struct".field_names) |name| {
            @field(result, name) = @field(source, name).items;
        }

        return result;
    }
    // The columns own their backing slices. Their elements keep the caller's ownership.
    pub fn finish(comptime Table: type, source: anytype, allocator: std.mem.Allocator) std.mem.Allocator.Error!Table {
        var result: Table = .{};

        errdefer {
            inline for (@typeInfo(Table).@"struct".field_names) |name| {
                allocator.free(@field(result, name));
            }

            deinit(source, allocator);
        }

        inline for (@typeInfo(@TypeOf(source.*)).@"struct".field_names) |name| {
            @field(result, name) = try @field(source, name).toOwnedSlice(allocator);
        }

        return result;
    }
    pub fn deinit(source: anytype, allocator: std.mem.Allocator) void {
        inline for (@typeInfo(@TypeOf(source.*)).@"struct".field_names) |name| {
            @field(source, name).deinit(allocator);
        }

        source.* = .{};
    }

    /// Borrows raw storage without copying. Consumers mask unused bits of narrow packed fields.
    pub fn view(comptime Target: type, source: anytype) Target {
        @setEvalBranchQuota(100_000);

        const Source = @TypeOf(source);

        if (Target == Source) return source;

        const target = @typeInfo(Target);

        if (target == .@"struct") {
            var result: Target = undefined;

            inline for (target.@"struct".field_names) |name| {
                @field(result, name) = if (comptime std.mem.eql(u8, name, "zx_origin")) null else storage.view(@FieldType(Target, name), @field(source, name));
            }

            return result;
        }

        comptime storage.compatible(Target, Source);

        if (target == .pointer) return @ptrCast(source);
        if (@typeInfo(Source) == .@"enum") return @backingInt(source);
        if (target == .int and @typeInfo(Source) == .int) return @intCast(source);

        return @as(@typeInfo(Source).@"struct".backing_integer.?, @bitCast(source));
    }
    fn compatible(comptime Target: type, comptime Source: type) void {
        if (Target == Source) return;
        if (@sizeOf(Target) != @sizeOf(Source) or @alignOf(Target) != @alignOf(Source)) @compileError("Incompatible storage representation: " ++ @typeName(Source) ++ " -> " ++ @typeName(Target));

        const target = @typeInfo(Target);
        const source = @typeInfo(Source);

        if (target == .int and source == .int and target.int.bits == source.int.bits and target.int.signedness == source.int.signedness) return;

        if (target == .pointer and source == .pointer) {
            const left = target.pointer;
            const right = source.pointer;

            if ((left.size != .slice and left.size != .one) or left.size != right.size or left.sentinel_ptr != null or right.sentinel_ptr != null or !left.attrs.@"const" or !right.attrs.@"const" or !std.meta.eql(left.attrs, right.attrs)) @compileError("Storage views require matching read-only pointers");

            return storage.compatible(left.child, right.child);
        }

        if (target == .@"struct" and source == .@"struct") {
            const names = target.@"struct".field_names;

            if (target.@"struct".layout != source.@"struct".layout or names.len != source.@"struct".field_names.len) @compileError("Incompatible storage descriptor");

            inline for (names) |name| {
                if (!@hasField(Source, name)) @compileError("Incompatible storage descriptor field");
                if (@offsetOf(Target, name) != @offsetOf(Source, name)) @compileError("Incompatible storage descriptor offset");
                if (target.@"struct".layout == .@"packed" and @bitOffsetOf(Target, name) != @bitOffsetOf(Source, name)) @compileError("Incompatible storage descriptor bit offset");

                storage.compatible(@FieldType(Target, name), @FieldType(Source, name));
            }

            return;
        }

        if (target == .int and source == .@"enum") {
            if (Target == source.@"enum".tag_type) return;
        }

        if (target == .int and target.int.signedness == .unsigned and target.int.bits == @sizeOf(Source) * 8 and source == .@"struct" and source.@"struct".layout == .@"packed") {
            const backing = @typeInfo(source.@"struct".backing_integer.?).int;

            if (backing.signedness == .unsigned and backing.bits <= target.int.bits) return;
        }

        @compileError("Incompatible storage scalar");
    }
    /// Transfers allocator-owned columns to mutable storage without copying their backing slices.
    pub fn adopt(comptime Storage: type, snapshot: anytype) Storage {
        var result: Storage = undefined;

        inline for (@typeInfo(Storage).@"struct".field_names) |name| {
            @field(result, name) = @FieldType(Storage, name).fromOwnedSlice(@constCast(@field(snapshot, name)));
        }

        return result;
    }
};

pub fn checkLayout(comptime Layout: type, comptime Table: type, comptime ordered: bool) void {
    @setEvalBranchQuota(10_000);

    const expected = @typeInfo(Layout).@"struct".field_names;
    const actual = @typeInfo(Table).@"struct".field_names;

    if (expected.len != actual.len) @compileError("IR column count does not match the Source layout");
    if (ordered and !std.meta.eql(expected, actual)) @compileError("IR column order does not match the Source layout");

    inline for (actual) |name| {
        if (!ordered and !@hasField(Layout, name)) @compileError("IR column is absent from the Source layout: " ++ name);

        // Embedded sub-tables retain structured column sets checked recursively.
        const Native = @FieldType(Table, name);

        if (@typeInfo(Native) == .@"struct") {
            checkLayout(@import("facade_view.zig").Deref(@FieldType(Layout, name)), Native, ordered);

            continue;
        }

        // Descriptor columns retain pointers to the native table types.
        const Element = @typeInfo(std.meta.Elem(Native));

        if (Element == .pointer and Element.pointer.size == .one) continue;
        if (@FieldType(Layout, name) != Native) @compileError("Incompatible IR column representation: " ++ name);
    }
}

pub fn appendRows(target: anytype, allocator: std.mem.Allocator, source: @TypeOf(target.slice()), start: usize) std.mem.Allocator.Error!void {
    const count = source.len - start;

    if (count == 0) return;

    const first = target.len;

    try target.resize(allocator, first + count);

    const destination = target.slice();

    inline for (std.enums.values(@TypeOf(target.*).Field)) |field| {
        @memcpy(destination.items(field)[first..], source.items(field)[start..]);
    }
}

pub fn columns(comptime Target: type, value: anytype) Target {
    @setEvalBranchQuota(100_000);

    const Source = @TypeOf(value);
    const names = @typeInfo(Target).@"struct".field_names;
    const expected = @typeInfo(Source).@"struct".field_names.len + @intFromBool(@hasField(Target, "zx_origin") and !@hasField(Source, "zx_origin"));

    if (names.len != expected) @compileError("Incompatible column count");

    var result: Target = undefined;

    inline for (names) |name| {
        const Field = @FieldType(Target, name);

        if (comptime std.mem.eql(u8, name, "zx_origin") and !@hasField(Source, "zx_origin")) {
            @field(result, name) = null;
        } else {
            const source = @field(value, name);

            @field(result, name) = if (comptime isHeadlessSlice(Field))
                borrowSlice(Field, source)

            else if (@typeInfo(Field) == .@"struct")
                columns(Field, if (@typeInfo(@TypeOf(source)) == .pointer and @typeInfo(@TypeOf(source)).pointer.size == .one) source.* else source)
            else
                slice(Field, source);
        }
    }

    return result;
}

pub fn slice(comptime Target: type, source: anytype) Target {
    @setEvalBranchQuota(100_000);

    if (Target == @TypeOf(source)) return source;
    if (comptime isHeadlessSlice(Target)) return borrowSlice(Target, source);
    if (comptime isHeadlessSlice(@TypeOf(source))) return listSlice(Target, source);

    comptime compatible(Target, @TypeOf(source));

    return @ptrCast(source);
}

pub fn pointer(comptime Target: type, source: anytype) Target {
    @setEvalBranchQuota(100_000);

    if (Target == @TypeOf(source)) return source;
    if (@typeInfo(Target) == .@"struct") return viewMode(Target, source, true);

    comptime compatible(Target, @TypeOf(source));

    return @ptrCast(source);
}

/// The source rows outlive the pointer table and every value borrowed through it.
pub fn pointers(comptime Target: type, allocator: std.mem.Allocator, source: anytype) std.mem.Allocator.Error!Target {
    const target = @typeInfo(Target);

    if (target != .pointer or target.pointer.size != .slice or !target.pointer.attrs.@"const") @compileError("Borrowed row pointers require a read-only slice");
    if (Target == @TypeOf(source)) return source;

    const Element = target.pointer.child;
    const element = @typeInfo(Element);
    const SourceElem = std.meta.Elem(@TypeOf(source));
    const elem_is_ptr = comptime @typeInfo(SourceElem) == .pointer;
    const rows: []const SourceElem = source;
    const result = try allocator.alloc(Element, source.len);

    if (element == .pointer and element.pointer.size == .one and element.pointer.attrs.@"const") {
        if (elem_is_ptr) {
            for (rows, result) |row, *value| value.* = pointer(Element, row);
        } else {
            for (rows, result) |*row, *value| value.* = pointer(Element, row);
        }
    } else {
        if (elem_is_ptr) {
            for (rows, result) |row, *value| value.* = try viewAlloc(Element, allocator, row, true);
        } else {
            for (rows, result) |*row, *value| value.* = try viewAlloc(Element, allocator, row, true);
        }
    }

    return result;
}

pub fn isHeadlessSlice(comptime T: type) bool {
    return @typeInfo(T) == .@"struct" and @hasField(T, "ptr") and @hasField(T, "len") and @hasField(T, "cap") and
        @FieldType(T, "len") == usize and @FieldType(T, "cap") == usize and
        @typeInfo(@FieldType(T, "ptr")) == .pointer and @typeInfo(@FieldType(T, "ptr")).pointer.size == .many;
}

pub fn zeroInit(comptime T: type, init: anytype) T {
    var result: T = undefined;
    const info = @typeInfo(T).@"struct";

    inline for (info.field_names, info.field_types, info.field_attrs) |name, Field, attrs| {
        // Apply list defaults directly because Zig cannot reflect an undefined pointer default.
        @field(result, name) = if (@hasField(@TypeOf(init), name)) @field(init, name) else if (comptime isHeadlessSlice(Field)) .{} else if (attrs.defaultValue(Field)) |value| value else if (@typeInfo(Field) == .@"struct") zeroInit(Field, .{}) else std.mem.zeroes(Field);
    }

    return result;
}

pub fn listSlice(comptime Target: type, value: anytype) Target {
    if (value.len == 0) return &.{};

    const items: []const std.meta.Child(@FieldType(@TypeOf(value), "ptr")) = value.ptr[0..value.len];

    return slice(Target, items);
}

pub fn borrowSlice(comptime Target: type, value: anytype) Target {
    const items = slice([]const std.meta.Child(@FieldType(Target, "ptr")), value);

    return .{ .ptr = if (items.len == 0) undefined else @constCast(items.ptr), .len = items.len, .cap = 0 };
}

pub fn view(comptime Target: type, value: anytype) Target {
    return viewMode(Target, value, false);
}

pub fn viewAlloc(comptime Target: type, allocator: std.mem.Allocator, value: anytype, comptime borrowed: bool) std.mem.Allocator.Error!Target {
    @setEvalBranchQuota(100_000);

    if (Target == @TypeOf(value)) return value;

    const target = @typeInfo(Target);

    if (target == .optional and @typeInfo(@TypeOf(value)) == .optional) {
        return if (value) |payload| try viewAlloc(target.optional.child, allocator, payload, borrowed) else null;
    }

    if (target == .pointer) {
        if (target.pointer.size != .slice) {
            if (comptime target.pointer.size == .one and @typeInfo(target.pointer.child) == .@"struct" and @typeInfo(@TypeOf(value)) != .pointer) {
                const copy = try allocator.create(target.pointer.child);
                copy.* = try viewAlloc(target.pointer.child, allocator, value, borrowed);

                return copy;
            }

            return pointer(Target, value);
        }

        const source = @TypeOf(value);

        if (comptime isHeadlessSlice(source)) return listSlice(Target, value);

        const Child = target.pointer.child;
        const SourceElem = std.meta.Elem(source);
        const child_info = @typeInfo(Child);
        const source_elem_info = @typeInfo(SourceElem);

        if (comptime child_info == .@"struct" and source_elem_info == .pointer) {
            if (value.len == 0) return &.{};

            const result = try allocator.alloc(Child, value.len);

            for (value, result) |item, *slot| slot.* = try viewAlloc(Child, allocator, item, borrowed);

            return result;
        }

        if (comptime child_info == .pointer and child_info.pointer.size == .one and source_elem_info == .@"struct") {
            if (value.len == 0) return &.{};

            const Inner = child_info.pointer.child;
            const result = try allocator.alloc(Child, value.len);

            for (value, result) |item, *slot| {
                const copy = try allocator.create(Inner);
                copy.* = try viewAlloc(Inner, allocator, item, borrowed);
                slot.* = copy;
            }

            return result;
        }

        return slice(Target, value);
    }

    const source_pointer = @typeInfo(@TypeOf(value));

    if (comptime isHeadlessSlice(Target) and source_pointer == .pointer and source_pointer.pointer.size == .slice) {
        return borrowSlice(Target, value);
    }

    if (target == .@"struct") {
        const source = if (@typeInfo(@TypeOf(value)) == .pointer) value.* else value;
        var result: Target = undefined;

        inline for (target.@"struct".field_names) |name| {
            @field(result, name) = if (comptime std.mem.eql(u8, name, "zx_origin")) origin: {
                if (!borrowed or @typeInfo(@TypeOf(value)) != .pointer) break :origin null;

                const Origin = @typeInfo(@FieldType(Target, name)).optional.child;

                break :origin pointer(Origin, value);
            } else try viewAlloc(@FieldType(Target, name), allocator, @field(source, name), borrowed);
        }

        return result;
    }

    comptime compatible(Target, @TypeOf(value));

    return @fromBackingInt(@backingInt(value));
}

fn viewMode(comptime Target: type, value: anytype, comptime borrowed: bool) Target {
    @setEvalBranchQuota(100_000);

    if (Target == @TypeOf(value)) return value;

    const target = @typeInfo(Target);

    if (target == .optional and @typeInfo(@TypeOf(value)) == .optional) {
        return if (value) |payload| viewMode(target.optional.child, payload, borrowed) else null;
    }

    if (target == .pointer) {
        if (target.pointer.size != .slice) return pointer(Target, value);

        const source = @TypeOf(value);

        if (comptime isHeadlessSlice(source)) return listSlice(Target, value);

        return slice(Target, value);
    }

    const source_pointer = @typeInfo(@TypeOf(value));

    if (comptime isHeadlessSlice(Target) and source_pointer == .pointer and source_pointer.pointer.size == .slice) {
        return borrowSlice(Target, value);
    }

    if (target == .@"struct") {
        const source = if (@typeInfo(@TypeOf(value)) == .pointer) value.* else value;
        var result: Target = undefined;

        inline for (target.@"struct".field_names) |name| {
            @field(result, name) = if (comptime std.mem.eql(u8, name, "zx_origin")) origin: {
                if (!borrowed or @typeInfo(@TypeOf(value)) != .pointer) break :origin null;

                const Origin = @typeInfo(@FieldType(Target, name)).optional.child;

                break :origin pointer(Origin, value);
            } else viewMode(@FieldType(Target, name), @field(source, name), borrowed);
        }

        return result;
    }

    comptime compatible(Target, @TypeOf(value));

    return @fromBackingInt(@backingInt(value));
}

/// The source descriptor stays unchanged and outlives every use of the borrowed view.
pub fn borrow(comptime Target: type, source: anytype) Target {
    const info = @typeInfo(@TypeOf(source));

    if (info != .pointer or info.pointer.size != .one or !info.pointer.attrs.@"const") @compileError("Borrowed columns require a const descriptor pointer");

    return viewMode(Target, source, true);
}

pub fn borrowAlloc(comptime Target: type, allocator: std.mem.Allocator, source: anytype) std.mem.Allocator.Error!Target {
    const info = @typeInfo(@TypeOf(source));

    if (info != .pointer or info.pointer.size != .one or !info.pointer.attrs.@"const") @compileError("Borrowed columns require a const descriptor pointer");

    return viewAlloc(Target, allocator, source, true);
}

/// Borrows an ABI descriptor for the synchronous value entry; the source outlives result references.
pub inline fn invoke(comptime function: anytype, allocator: std.mem.Allocator, source: anytype) @typeInfo(@TypeOf(function)).@"fn".return_type.? {
    const Parameter = @typeInfo(@TypeOf(function)).@"fn".param_types[1].?;
    const indirect = @typeInfo(Parameter) == .pointer;
    const Value = if (indirect) std.meta.Child(Parameter) else Parameter;
    const value = borrow(Value, source);

    return function(allocator, if (indirect) &value else value);
}

fn compatible(comptime Target: type, comptime Source: type) void {
    if (Target == Source) return;

    const target = @typeInfo(Target);
    const source = @typeInfo(Source);

    // Each independently generated ABI module declares its own nominal handle types.
    if (target == .@"opaque" or source == .@"opaque") {
        const name = @typeName(Target);

        if (target != .@"opaque" or source != .@"opaque" or
            !std.mem.startsWith(u8, name, "types.zx_type_") or !std.mem.eql(u8, name, @typeName(Source)))
        {
            @compileError("Incompatible opaque column: " ++ @typeName(Source) ++ " -> " ++ name);
        }

        return;
    }

    if (@sizeOf(Target) != @sizeOf(Source) or @alignOf(Target) != @alignOf(Source)) @compileError("Incompatible column representation: " ++ @typeName(Source) ++ " -> " ++ @typeName(Target));

    if (target == .optional and source == .optional) {
        return compatible(target.optional.child, source.optional.child);
    }

    if (target == .pointer and source == .pointer) {
        const left = target.pointer;
        const right = source.pointer;
        const mutable_opaque = left.size == .one and !left.attrs.@"const" and !right.attrs.@"const" and @typeInfo(left.child) == .@"opaque" and @typeInfo(right.child) == .@"opaque";

        if ((left.size != .slice and left.size != .one) or left.size != right.size or left.sentinel_ptr != null or right.sentinel_ptr != null or (!mutable_opaque and (!left.attrs.@"const" or !right.attrs.@"const")) or !std.meta.eql(left.attrs, right.attrs)) @compileError("Incompatible column pointer");

        return compatible(left.child, right.child);
    }

    if (target == .@"struct" and source == .@"struct") {
        const names = target.@"struct".field_names;

        if (target.@"struct".layout != source.@"struct".layout or names.len != source.@"struct".field_names.len) @compileError("Incompatible column descriptor");

        inline for (names) |name| {
            if (!@hasField(Source, name)) @compileError("Incompatible column descriptor field");
            if (@offsetOf(Target, name) != @offsetOf(Source, name)) @compileError("Incompatible column descriptor offset");

            compatible(@FieldType(Target, name), @FieldType(Source, name));
        }

        return;
    }

    if (target != .@"enum" or source != .@"enum" or target.@"enum".tag_type != source.@"enum".tag_type) {
        @compileError("Incompatible column representation: " ++ @typeName(Source) ++ " -> " ++ @typeName(Target));
    }

    const expected = source.@"enum".field_names;
    const actual = target.@"enum".field_names;

    if (expected.len != actual.len) @compileError("Incompatible column enum count");

    inline for (expected, actual) |left, right| {
        if (!std.mem.eql(u8, left, right) or @backingInt(@field(Source, left)) != @backingInt(@field(Target, right))) @compileError("Incompatible column enum mapping");
    }
}

/// Copies borrowed columns and their nested slices into the allocator. Replacements are used as supplied.
pub fn own(allocator: std.mem.Allocator, source: anytype, replacements: anytype) std.mem.Allocator.Error!@TypeOf(source) {
    @setEvalBranchQuota(100_000);

    const Table = @TypeOf(source);
    const fields = @typeInfo(Table).@"struct".field_names;
    var result: Table = undefined;
    var completed: usize = 0;

    errdefer inline for (0..fields.len) |offset| {
        const index = fields.len - 1 - offset;
        const name = fields[index];

        if (comptime !@hasField(@TypeOf(replacements), name)) {
            if (index < completed) releaseSlices(allocator, @field(result, name));
        }
    };

    inline for (fields, 0..) |name, index| {
        if (comptime @hasField(@TypeOf(replacements), name)) {
            @field(result, name) = @field(replacements, name);
        } else {
            @field(result, name) = try cloneSlices(allocator, @field(source, name));
        }

        completed = index + 1;
    }

    return result;
}

fn cloneSlices(allocator: std.mem.Allocator, value: anytype) std.mem.Allocator.Error!@TypeOf(value) {
    const info = @typeInfo(@TypeOf(value));

    if (info == .optional) return if (value) |item| try cloneSlices(allocator, item) else null;
    if (info != .pointer or info.pointer.size != .slice) return value;

    const pointer_info = info.pointer;
    const sentinel: ?*const pointer_info.child = @ptrCast(@alignCast(pointer_info.sentinel_ptr));
    const alignment = if (pointer_info.attrs.@"align") |a| std.mem.Alignment.fromByteUnits(a) else null;
    const output = try allocator.allocWithOptions(pointer_info.child, value.len, alignment, if (sentinel) |ptr| ptr.* else null);
    const child = @typeInfo(pointer_info.child);

    if (child != .pointer and child != .optional) {
        @memcpy(output, value);

        return output;
    }

    var initialized: usize = 0;

    errdefer {
        var items = std.mem.reverseIterator(output[0..initialized]);

        while (items.next()) |item| releaseSlices(allocator, item);

        allocator.free(output);
    }

    for (value, output) |item, *slot| {
        slot.* = try cloneSlices(allocator, item);
        initialized += 1;
    }

    return output;
}

fn releaseSlices(allocator: std.mem.Allocator, value: anytype) void {
    const info = @typeInfo(@TypeOf(value));

    if (info == .optional) {
        if (value) |item| releaseSlices(allocator, item);
    } else if (info == .pointer and info.pointer.size == .slice) {
        var items = std.mem.reverseIterator(value);

        while (items.next()) |item| releaseSlices(allocator, item);

        allocator.free(value);
    }
}

/// Bridges structurally matching values across distinct generated ABI nominal types.
pub fn bridge(comptime Target: type, allocator: std.mem.Allocator, value: anytype) std.mem.Allocator.Error!Target {
    @setEvalBranchQuota(100_000);

    if (Target == @TypeOf(value)) return value;

    return switch (@typeInfo(Target)) {
        .pointer => |ptr| switch (ptr.size) {
            .one => blk: {
                if (comptime @typeInfo(ptr.child) == .@"opaque") break :blk @ptrCast(value);

                const copy = try allocator.create(ptr.child);
                const inner = if (@typeInfo(@TypeOf(value)) == .pointer) value.* else value;
                copy.* = try bridge(ptr.child, allocator, inner);

                break :blk copy;
            },
            .slice => blk: {
                if (comptime ptr.child == std.meta.Elem(@TypeOf(value))) break :blk value;
                if (value.len == 0) break :blk &.{};

                const copy = try allocator.alloc(ptr.child, value.len);

                for (copy, value) |*dst, item| dst.* = try bridge(ptr.child, allocator, item);

                break :blk copy;
            },
            else => @compileError("Unsupported bridged pointer size"),
        },
        .optional => |opt| if (value) |inner| try bridge(opt.child, allocator, inner) else null,
        .@"struct" => |info| blk: {
            const inner = if (@typeInfo(@TypeOf(value)) == .pointer) value.* else value;
            var result: Target = undefined;

            inline for (info.field_names) |name| {
                @field(result, name) = if (comptime std.mem.eql(u8, name, "zx_origin"))
                    null
                else
                    try bridge(@FieldType(Target, name), allocator, @field(inner, name));
            }

            break :blk result;
        },
        .@"enum" => @fromBackingInt(if (@typeInfo(@TypeOf(value)) == .int) value else @backingInt(value)),
        else => value,
    };
}

pub fn appendColumnsAssumeCapacity(destination: anytype, rows: anytype) void {
    const Storage = std.meta.Child(@TypeOf(destination));

    inline for (@typeInfo(Storage).@"struct".field_names) |name| {
        const column = &@field(destination, name);
        const Item = std.meta.Elem(@TypeOf(column.items));

        for (rows) |row| column.appendAssumeCapacity(view(Item, @field(row, name)));
    }
}
