const std = @import("std");
const Layouts = @import("../ir.zig").Layouts;
const model = @import("root.zig").Rows;
const Self = @This();
pub const c_abi_label_prefix = "extern:c:";
pub const align_label_prefix = "align:";
pub const align_label_separator = "|align:";

kinds: []const u8 = &.{},
first: []const u32 = &.{},
second: []const u32 = &.{},
labels: []const []const u8 = &.{},
children: []const u32 = &.{},
field_types: []const u32 = &.{},
field_names: []const []const u8 = &.{},
names: []const []const u8 = &.{},
comptime {
    if (Layouts != void) @import("../columns.zig").checkLayout(Layouts.TypeColumns, Self, false);
}

pub fn count(self: Self) usize {
    return self.kinds.len;
}

pub fn borrow(comptime Target: type, table: Self) Target {
    return @import("../columns.zig").columns(Target, table);
}

pub fn get(self: Self, id: model.TypeId) model.Type {
    return self.at(@backingInt(id));
}

pub fn prefix(self: Self, len: usize) Self {
    var result = self;
    result.kinds = self.kinds[0..len];
    result.first = self.first[0..len];
    result.second = self.second[0..len];
    result.labels = self.labels[0..len];

    const ends = if (comptime Layouts != void) layout(&result, len, false) else result.seedEnds();
    result.children = self.children[0..ends.children];
    result.field_types = self.field_types[0..ends.fields];
    result.field_names = self.field_names[0..ends.fields];
    result.names = self.names[0..ends.names];

    return result;
}

pub const Ends = struct { children: usize = 0, fields: usize = 0, names: usize = 0, valid: bool = true };

fn seedEnds(self: Self) Ends {
    var ends: Ends = .{};

    for (self.kinds, self.first, self.second) |code, first, second| {
        const kind: model.Kind = @fromBackingInt(@intCast(code));
        const end = @as(usize, first) + @as(usize, second);

        switch (kind) {
            .object, .tagged_union => ends.fields = @max(ends.fields, end),
            .tuple => ends.children = @max(ends.children, end),
            .error_set, .enumeration => ends.names = @max(ends.names, end),
            .native_reference => if ((second & 1) != 0) {
                ends.names = @max(ends.names, first + 1);
            },
            else => {},
        }
    }

    return ends;
}

pub fn at(self: Self, index: usize) model.Type {
    const kind: model.Kind = @fromBackingInt(@intCast(self.kinds[index]));
    const first: usize = self.first[index];
    const second: usize = self.second[index];

    return switch (kind) {
        .scalar => .{ .scalar = @fromBackingInt(@intCast(first)) },
        .object => .{ .object = .{
            .names = self.field_names[first..][0..second],
            .types = self.field_types[first..][0..second],
            .len = second,
        } },
        .optional => .{ .optional = @fromBackingInt(@intCast(first)) },
        .list => .{ .list = @fromBackingInt(@intCast(first)) },
        .tuple => .{ .tuple = .{ .values = self.children[first..][0..second], .len = second } },
        .error_set => .{ .error_set = self.names[first..][0..second] },
        .task => .{ .task = .{ .result = @fromBackingInt(@intCast(first)), .errors = @fromBackingInt(@intCast(second)) } },
        .enumeration => .{ .enumeration = .{ .name = self.labels[index], .members = self.names[first..][0..second] } },
        .native_reference => .{ .native_reference = self.labels[index] },
        .tagged_union => .{ .tagged_union = .{ .name = self.labels[index], .variants = .{
            .names = self.field_names[first..][0..second],
            .types = self.field_types[first..][0..second],
            .len = second,
        } } },
        .map => .{ .map = .{ .key = @fromBackingInt(@intCast(first)), .value = @fromBackingInt(@intCast(second)) } },
        .set => .{ .set = @fromBackingInt(@intCast(first)) },
        .vector => .{ .vector = .{ .element = @fromBackingInt(@intCast(first)), .lanes = @intCast(second) } },
        .atomic => .{ .atomic = @fromBackingInt(@intCast(first)) },
        .aligned_slice => .{ .aligned_slice = .{ .element = @fromBackingInt(@intCast(first)), .alignment = @intCast(second) } },
        .page_region => .page_region,
        .fixed_array => .{ .fixed_array = .{ .element = @fromBackingInt(@intCast(first)), .length = @intCast(second) } },
        .type_param => .{ .type_param = .{ .ordinal = @intCast(first), .name = self.labels[index] } },
        .type_template => .{ .type_template = .{ .body = @fromBackingInt(@intCast(first)), .param_count = @intCast(second), .name = self.labels[index] } },
    };
}

pub fn validStructure(table: Self) bool {
    const rows = table.count();

    if (comptime Layouts != void) return layout(&table, rows, true).valid;
    if (table.first.len != rows or table.second.len != rows or table.labels.len != rows) return false;
    if (table.field_names.len != table.field_types.len) return false;
    if (@max(rows, table.children.len, table.field_types.len, table.names.len) > std.math.maxInt(u32)) return false;

    var child_end: usize = 0;
    var field_end: usize = 0;
    var name_end: usize = 0;

    for (table.kinds, table.first, table.second, table.labels) |code, first, second, label| {
        const kind = std.enums.fromInt(model.Kind, code) orelse return false;
        const has_c_abi_label = kind == .object and std.mem.startsWith(u8, label, c_abi_label_prefix);
        const has_align_label = kind == .object and std.mem.startsWith(u8, label, align_label_prefix);

        if (kind == .type_param or kind == .type_template) {
            if (label.len == 0) return false;
        } else if (kind != .enumeration and kind != .native_reference and kind != .tagged_union and !has_c_abi_label and !has_align_label and label.len != 0) {
            return false;
        }

        if ((has_c_abi_label or has_align_label) and !validAlignLabel(label, second)) return false;

        switch (kind) {
            .object, .tagged_union => {
                if (first != field_end or !range(first, second, table.field_types.len)) return false;

                field_end += second;
            },
            .tuple => {
                if (first != child_end or !range(first, second, table.children.len)) return false;

                child_end += second;
            },
            .error_set, .enumeration => {
                if (first != name_end or !range(first, second, table.names.len)) return false;

                name_end += second;
            },
            .scalar => if (first >= @typeInfo(model.Scalar).@"enum".field_names.len or second != 0) return false,
            .optional, .list, .set => if (second != 0) return false,
            .vector => {
                if (first < @backingInt(model.Scalar.bool) or first > @backingInt(model.Scalar.f64)) return false;

                switch (second) {
                    2, 4, 8, 16, 32, 64 => {},
                    else => return false,
                }
            },
            .native_reference => {
                if ((second & 1) != 0) {
                    if (second > 7 or first != name_end or !range(first, 1, table.names.len)) return false;

                    name_end += 1;
                } else {
                    if (!((first == 0 and (second == 0 or second == 2)) or (first == 1 and second == 0))) return false;
                }
            },
            .atomic => {
                if (first < @backingInt(model.Scalar.bool) or first > @backingInt(model.Scalar.i64) or second != 0) return false;
            },
            .aligned_slice => {
                if (first >= rows or first == @backingInt(model.Scalar.void)) return false;
                if (second < 1 or (second & (second - 1)) != 0 or second > 536_870_912) return false;
            },
            .page_region => if (first != 0 or second != 0) return false,
            .fixed_array => {
                if (first >= rows or second < 1 or second > 1_048_576) return false;
            },
            .type_param => if (first >= 4 or second != 0) return false,
            .type_template => if (first >= rows or second < 1 or second > 4) return false,
            .task, .map => {},
        }
    }

    return child_end == table.children.len and field_end == table.field_types.len and name_end == table.names.len;
}

const max_field_alignment: usize = 1 << 29;

fn validAlignLabel(label: []const u8, field_count: usize) bool {
    var pos: usize = 0;

    if (std.mem.startsWith(u8, label, align_label_prefix)) {
        pos = align_label_prefix.len;
    } else if (std.mem.startsWith(u8, label, c_abi_label_prefix)) {
        const name_start = c_abi_label_prefix.len;

        if (std.mem.indexOfPos(u8, label, name_start, align_label_separator)) |sep_pos| {
            if (sep_pos <= name_start) return false;

            pos = sep_pos + align_label_separator.len;
        } else {
            return label.len > name_start;
        }
    } else {
        return false;
    }

    if (pos >= label.len) return false;

    while (true) {
        const idx = scanDecimal(label, &pos, std.math.maxInt(usize)) orelse return false;

        if (idx >= field_count or pos >= label.len or label[pos] != '=') return false;

        pos += 1;

        const alignment = scanDecimal(label, &pos, max_field_alignment) orelse return false;

        if (alignment < 1 or (alignment & (alignment - 1)) != 0) return false;
        if (pos == label.len) return true;
        if (label[pos] != ',' or pos + 1 >= label.len) return false;

        pos += 1;
    }
}

fn scanDecimal(raw: []const u8, pos: *usize, max_value: usize) ?usize {
    const start = pos.*;
    var value: usize = 0;

    while (pos.* < raw.len and raw[pos.*] >= '0' and raw[pos.*] <= '9') : (pos.* += 1) {
        const digit: usize = raw[pos.*] - '0';

        if (value > (max_value - digit) / 10) return null;

        value = value * 10 + digit;
    }

    if (pos.* == start) return null;

    return value;
}

fn range(first: usize, len: usize, total: usize) bool {
    return first <= total and len <= total - first;
}

const generated = @import("generated_core_facade");
const view = @import("../facade_view.zig");
const RetainedParam = @typeInfo(@TypeOf(generated.type_retained_payload)).@"fn".param_types[1].?;
const RetainedInput = view.DerefOne(RetainedParam);
const FirstParam = @typeInfo(@TypeOf(generated.type_delta_first)).@"fn".param_types[1].?;
const FirstInput = view.DerefOne(FirstParam);
const OffsetsField = @typeInfo(@FieldType(FirstInput, "offsets")).optional.child;
const Offsets = view.DerefOne(OffsetsField);

fn layout(table: *const Self, length: usize, validate: bool) Ends {
    const TableField = @FieldType(RetainedInput, "table");
    const borrowed = borrow(view.DerefOne(TableField), table.*);

    const request: RetainedInput = .{
        .table = if (@typeInfo(TableField) == .pointer) &borrowed else borrowed,
        .count = length,
        .validate = validate,
    };

    var storage: [1024]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&storage);
    const result = @import("../columns.zig").invoke(generated.type_retained_payload, scratch.allocator(), &request) catch unreachable;

    return .{ .children = @intCast(result.children), .fields = @intCast(result.fields), .names = @intCast(result.names), .valid = result.valid };
}

pub fn writeFirst(allocator: std.mem.Allocator, delta: *const Self, destination: []u32, child_offset: u32, field_offset: u32, name_offset: u32) std.mem.Allocator.Error!void {
    const offsets: Offsets = .{ .children = child_offset, .fields = field_offset, .names = name_offset };
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const first_request: FirstInput = .{
        .kinds = delta.kinds,
        .first = delta.first,
        .second = delta.second,
        .offsets = if (@typeInfo(OffsetsField) == .pointer) &offsets else offsets,
    };

    const rebased = generated.type_delta_first(arena.allocator(), if (@typeInfo(FirstParam) == .pointer) &first_request else first_request) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => unreachable,
    };

    @memmove(destination, rebased);
}

pub const Rows = struct {
    pub const TypeId = enum(u32) { _ };
    pub const Scalar = enum { void, bool, u8, u16, u32, u64, i32, i64, f32, f64, string };

    pub const Kind = enum(u8) {
        scalar = 0,
        object = 1,
        optional = 2,
        list = 3,
        tuple = 4,
        error_set = 5,
        task = 6,
        enumeration = 7,
        native_reference = 8,
        tagged_union = 9,
        map = 10,
        set = 11,
        vector = 12,
        atomic = 13,
        aligned_slice = 14,
        page_region = 15,
        fixed_array = 16,
        type_param = 17,
        type_template = 18,
    };

    pub const Field = struct { name: []const u8, type_id: TypeId };

    pub const Ids = struct {
        values: []const u32,
        len: usize,
        pub fn at(self: Ids, index: usize) TypeId {
            return @fromBackingInt(@intCast(self.values[index]));
        }
    };
    pub const Fields = struct {
        names: []const []const u8,
        types: []const u32,
        len: usize,
        pub fn at(self: Fields, index: usize) Field {
            return .{ .name = self.names[index], .type_id = @fromBackingInt(@intCast(self.types[index])) };
        }
    };

    pub const Type = union(Kind) {
        scalar: Scalar,
        object: Fields,
        optional: TypeId,
        list: TypeId,
        tuple: Ids,
        error_set: []const []const u8,
        task: struct { result: TypeId, errors: TypeId },
        enumeration: struct { name: []const u8, members: []const []const u8 },
        native_reference: []const u8,
        tagged_union: struct { name: []const u8, variants: Fields },
        map: struct { key: TypeId, value: TypeId },
        set: TypeId,
        vector: struct { element: TypeId, lanes: u32 },
        atomic: TypeId,
        aligned_slice: struct { element: TypeId, alignment: u32 },
        page_region,
        fixed_array: struct { element: TypeId, length: u32 },
        type_param: struct { ordinal: u32, name: []const u8 },
        type_template: struct { body: TypeId, param_count: u32, name: []const u8 },
        pub fn nominalName(self: Type) ?[]const u8 {
            return switch (self) {
                .enumeration => |value| value.name,
                .tagged_union => |value| value.name,
                .native_reference => |name| name,
                else => null,
            };
        }
    };

    pub const Value = union(Kind) {
        scalar: Scalar,
        object: Fields,
        optional: TypeId,
        list: TypeId,
        tuple: []const TypeId,
        error_set: []const []const u8,
        task: struct { result: TypeId, errors: TypeId },
        enumeration: struct { name: []const u8, members: []const []const u8 },
        native_reference: []const u8,
        tagged_union: struct { name: []const u8, variants: Fields },
        map: struct { key: TypeId, value: TypeId },
        set: TypeId,
        vector: struct { element: TypeId, lanes: u32 },
        atomic: TypeId,
        aligned_slice: struct { element: TypeId, alignment: u32 },
        page_region,
        fixed_array: struct { element: TypeId, length: u32 },
        type_param: struct { ordinal: u32, name: []const u8 },
        type_template: struct { body: TypeId, param_count: u32, name: []const u8 },
        pub fn nominalName(self: Value) ?[]const u8 {
            return switch (self) {
                .enumeration => |value| value.name,
                .tagged_union => |value| value.name,
                .native_reference => |name| name,
                else => null,
            };
        }
    };
};
