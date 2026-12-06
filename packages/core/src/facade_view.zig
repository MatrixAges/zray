const std = @import("std");
const columns = @import("columns.zig");

fn isSliceWrap(comptime Target: type, comptime Source: type) bool {
    if (comptime !columns.isHeadlessSlice(Target)) return false;

    const source = @typeInfo(Source);

    return source == .pointer and source.pointer.size == .slice and source.pointer.child == std.meta.Child(@FieldType(Target, "ptr"));
}

fn isSliceUnwrap(comptime Target: type, comptime Source: type) bool {
    if (comptime !columns.isHeadlessSlice(Source)) return false;

    const target = @typeInfo(Target);

    return target == .pointer and target.pointer.size == .slice and target.pointer.attrs.@"const" and target.pointer.child == std.meta.Child(@FieldType(Source, "ptr"));
}

pub fn canView(comptime Target: type, comptime Source: type) bool {
    @setEvalBranchQuota(100_000);

    if (Target == Source or isSliceWrap(Target, Source) or isSliceUnwrap(Target, Source)) return true;

    const t = @typeInfo(Target);
    const s = @typeInfo(Source);

    if (t == .optional and s == .optional) return canView(t.optional.child, s.optional.child);
    if (t == .@"struct" and s == .pointer and s.pointer.size == .one) return canView(Target, s.pointer.child);

    if (t == .@"struct" and s == .@"struct") {
        inline for (t.@"struct".field_names) |name| {
            if (!std.mem.eql(u8, name, "zx_origin") and (!@hasField(Source, name) or !canView(@FieldType(Target, name), @FieldType(Source, name)))) return false;
        }

        return true;
    }

    if (t == .@"union" and s == .@"union") {
        if (t.@"union".field_names.len != s.@"union".field_names.len) return false;

        inline for (t.@"union".field_names) |name| {
            if (!@hasField(Source, name) or !canView(@FieldType(Target, name), @FieldType(Source, name))) return false;
        }

        return true;
    }

    return false;
}

pub fn toView(comptime Target: type, source: anytype) Target {
    @setEvalBranchQuota(100_000);

    const Source = @TypeOf(source);

    if (Target == Source) return source;
    if (comptime isSliceWrap(Target, Source)) return columns.borrowSlice(Target, source);
    if (comptime isSliceUnwrap(Target, Source)) return columns.listSlice(Target, source);

    const t = @typeInfo(Target);

    if (t == .optional) return if (source) |value| toView(t.optional.child, value) else null;
    if (@typeInfo(Source) == .pointer and @typeInfo(Source).pointer.size == .one) return toView(Target, source.*);

    if (t == .@"union") {
        switch (source) {
            inline else => |payload, tag| return @unionInit(Target, @tagName(tag), toView(@FieldType(Target, @tagName(tag)), payload)),
        }
    }

    var result: Target = undefined;

    inline for (t.@"struct".field_names) |name| {
        @field(result, name) = if (comptime std.mem.eql(u8, name, "zx_origin")) null else toView(@FieldType(Target, name), @field(source, name));
    }

    return result;
}

pub fn Deref(comptime T: type) type {
    return if (@typeInfo(T) == .pointer) std.meta.Child(T) else T;
}

pub fn DerefOne(comptime T: type) type {
    return if (@typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one) std.meta.Child(T) else T;
}

pub fn DerefOptional(comptime T: type) type {
    return DerefOne(@typeInfo(T).optional.child);
}

pub fn DerefField(comptime S: type, comptime field: []const u8) type {
    return DerefOne(@FieldType(DerefOne(S), field));
}

pub fn DerefOptionalField(comptime S: type, comptime field: []const u8) type {
    return DerefOptional(@FieldType(DerefOne(S), field));
}

pub inline fn ref(comptime Target: type, ptr: anytype) Target {
    const t = @typeInfo(Target);

    if (t == .optional) return ref(t.optional.child, ptr);

    if (t == .pointer) {
        if (t.pointer.size == .one) return ptr;

        if (t.pointer.size == .slice) {
            const p = @typeInfo(@TypeOf(ptr));

            if (p == .pointer and p.pointer.size == .one and @typeInfo(p.pointer.child) != .array) return ptr.*;

            return ptr;
        }
    }

    return ptr.*;
}

pub inline fn val(value: anytype) DerefOne(@TypeOf(value)) {
    const info = @typeInfo(@TypeOf(value));

    return if (info == .pointer and info.pointer.size == .one) value.* else value;
}
