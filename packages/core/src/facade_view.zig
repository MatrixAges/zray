const std = @import("std");
const columns = @import("columns.zig");

fn isSliceWrap(comptime Target: type, comptime Source: type) bool {
    if (comptime columns.isHeadlessSlice(Target)) {
        const source = @typeInfo(Source);

        return source == .pointer and source.pointer.size == .slice and source.pointer.child == std.meta.Child(@FieldType(Target, "ptr"));
    }

    return @typeInfo(Target) == .@"struct" and @hasField(Target, "items") and @hasField(Target, "storage") and @FieldType(Target, "items") == Source;
}

pub fn canView(comptime Target: type, comptime Source: type) bool {
    @setEvalBranchQuota(100_000);

    if (Target == Source or isSliceWrap(Target, Source)) return true;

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

    return false;
}

pub fn toView(comptime Target: type, source: anytype) Target {
    @setEvalBranchQuota(100_000);

    const Source = @TypeOf(source);

    if (Target == Source) return source;
    if (comptime isSliceWrap(Target, Source)) return columns.borrowSlice(Target, source);

    const t = @typeInfo(Target);

    if (t == .optional) return if (source) |value| toView(t.optional.child, value) else null;
    if (@typeInfo(Source) == .pointer and @typeInfo(Source).pointer.size == .one) return toView(Target, source.*);

    var result: Target = undefined;

    inline for (t.@"struct".field_names) |name| {
        @field(result, name) = if (comptime std.mem.eql(u8, name, "zx_origin")) null else toView(@FieldType(Target, name), @field(source, name));
    }

    return result;
}

pub fn Deref(comptime T: type) type {
    return if (@typeInfo(T) == .pointer) std.meta.Child(T) else T;
}
