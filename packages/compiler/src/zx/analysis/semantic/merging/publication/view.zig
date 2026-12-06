const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Origins = @import("nominal_data");
const Rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "TypeMergePublication", "type_merge_publication");
pub const Input = Rule.ValueInput;
pub const Target = zx.facade.DerefOne(@FieldType(zx.facade.Operation(@import("generated_frontend_modules_facade"), "TypeMerge", "type_merge").ValueInput, "publication"));
pub const Offsets = zx.facade.DerefOne(@typeInfo(@FieldType(Target, "offsets")).optional.child);
const TextMode = @FieldType(Target, "text_mode");
const text_columns = .{ "labels", "field_names", "names" };

fn ptrOrVal(comptime T: type, value: anytype) T {
    return if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one) value else value.*;
}

pub const Options = struct {
    allocator: std.mem.Allocator,
    payload: std.mem.Allocator,
    types: *ir.TypeStorage,
    origins: ?*Origins.Storage,
    offsets: ?*const Offsets = null,
    base_labels: ?*const []const []const u8 = null,
    text_mode: TextMode = .Own,
    native_owner: ?[]const u8 = null,
    precise: bool = false,
};

const Self = @This();

options: Options,
target: Target,
pub fn init(self: *Self, options: Options) void {
    self.* = .{
        .options = options,
        .target = .{
            .offsets = if (options.offsets) |value| ptrOrVal(@typeInfo(@FieldType(Target, "offsets")).optional.child, value) else null,
            .base_labels = if (options.base_labels) |labels| labels.* else options.types.labels.items,
            .text_mode = options.text_mode,
            .native_owner = options.native_owner,
        },
    };
}

pub fn request(self: *const Self, comptime Layout: type, delta: @FieldType(Layout, "delta"), origins: @FieldType(Layout, "origins")) Layout {
    return .{
        .delta = delta,
        .origins = origins,
        .offsets = zx.columns.view(@FieldType(Layout, "offsets"), self.target.offsets),
        .base_labels = self.target.base_labels,
        .text_mode = @enumFromInt(@intFromEnum(self.target.text_mode)),
        .native_owner = self.target.native_owner,
    };
}

pub fn prepare(self: *const Self, scratch: std.mem.Allocator, table: ir.TypeTable, bindings: anytype) std.mem.Allocator.Error!Pending {
    const Table = zx.facade.DerefOne(@FieldType(Input, "delta"));
    const Bindings = zx.facade.DerefOne(@FieldType(Input, "origins"));
    const types = ir.TypeTable.borrow(Table, table);
    const nominal = zx.columns.view(Bindings, bindings);
    const input = self.request(Input, ptrOrVal(@FieldType(Input, "delta"), &types), ptrOrVal(@FieldType(Input, "origins"), &nominal));

    const plan = Rule.executeCanonical(scratch, input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
        else => unreachable,
    };

    return self.stage(plan);
}

pub fn commit(self: *const Self, plan: anytype) std.mem.Allocator.Error!void {
    var pending = try self.stage(plan);

    pending.publish();
}

pub const Pending = struct {
    options: Options,
    types: ir.TypeStorage,
    nominal: Origins.Storage,
    own_labels: bool,
    own_names: bool,
    owned_origins: usize,
    pub fn release(self: *Pending) void {
        const options = self.options;
        const payload = options.payload;
        const types = &self.types;

        inline for (text_columns) |name| {
            if (if (comptime std.mem.eql(u8, name, "names")) self.own_names else self.own_labels)
                freeText(payload, @field(types, name).items[@field(options.types, name).items.len..]);
        }

        if (options.origins) |storage| {
            inline for (.{ "owners", "members" }) |name| {
                const tail = @field(self.nominal, name).items[@field(storage, name).items.len..];

                freeText(payload, tail[0..@min(tail.len, self.owned_origins)]);
            }

            discard(&self.nominal, storage, options.allocator);
        }

        discard(types, options.types, options.allocator);
    }

    pub fn publish(self: *Pending) void {
        const options = self.options;

        if (options.origins) |storage| {
            discard(storage, &self.nominal, options.allocator);

            storage.* = self.nominal;
        }

        discard(options.types, &self.types, options.allocator);

        options.types.* = self.types;
    }
};

pub fn stage(self: *const Self, plan: anytype) std.mem.Allocator.Error!Pending {
    const options = self.options;
    const allocator = options.allocator;
    const payload = options.payload;
    const delta = zx.columns.view(ir.TypeTable, plan.delta);
    const origin_rows = zx.columns.view(Origins.Table, plan.origins);
    const text = plan.text;

    var pending: Pending = .{
        .options = options,
        .types = try reserve(ir.TypeStorage, options.types, delta, allocator, options.precise, !options.precise),
        .nominal = if (options.origins) |storage| storage.* else .{},
        .own_labels = text.own_labels,
        .own_names = text.own_names,
        .owned_origins = @intCast(text.owned_origins),
    };

    errdefer pending.release();

    if (options.origins) |storage| pending.nominal = try reserve(Origins.Storage, storage, origin_rows, allocator, false, false);

    inline for (.{ "kinds", "first", "second", "children", "field_types" }) |name| {
        @field(pending.types, name).appendSliceAssumeCapacity(@field(delta, name));
    }

    inline for (text_columns) |name| {
        const own = if (comptime std.mem.eql(u8, name, "names")) text.own_names else text.own_labels;

        try appendText(&@field(pending.types, name), @field(delta, name), payload, own);
    }

    if (options.origins != null) {
        const nominal = &pending.nominal;
        const labels = pending.types.labels.items[options.types.labels.items.len..];

        nominal.ids.appendSliceAssumeCapacity(origin_rows.ids);
        nominal.kinds.appendSliceAssumeCapacity(origin_rows.kinds);

        try appendOriginText(&nominal.owners, origin_rows.owners, payload, pending.owned_origins != 0, text.owner);
        try appendOriginText(&nominal.members, origin_rows.members, payload, pending.owned_origins != 0, text.member);

        if (plan.label_rows.len == 0) {
            nominal.names.appendSliceAssumeCapacity(origin_rows.names);
        } else {
            for (plan.label_rows, origin_rows.names) |label_row, name| {
                nominal.names.appendAssumeCapacity(if (label_row) |row| labels[row] else name);
            }
        }
    }

    return pending;
}

// Keep the original allocation available until every column and string is ready.
fn reserve(comptime Storage: type, original: *const Storage, rows: anytype, allocator: std.mem.Allocator, precise: bool, limited: bool) std.mem.Allocator.Error!Storage {
    var staged = original.*;

    errdefer discard(&staged, original, allocator);

    inline for (@typeInfo(Storage).@"struct".field_names) |name| {
        const column = &@field(staged, name);
        const required = std.math.add(usize, column.items.len, @field(rows, name).len) catch return error.OutOfMemory;

        if (limited and required > std.math.maxInt(u32)) return error.OutOfMemory;

        if (required > column.capacity) {
            const prefix = column.items;
            var grown: @TypeOf(column.*) = .empty;

            if (precise) {
                try grown.ensureTotalCapacityPrecise(allocator, required);
            } else {
                try grown.ensureTotalCapacity(allocator, required);
            }

            grown.appendSliceAssumeCapacity(prefix);

            column.* = grown;
        }
    }

    return staged;
}

fn discard(storage: anytype, retained: *const std.meta.Child(@TypeOf(storage)), allocator: std.mem.Allocator) void {
    inline for (@typeInfo(std.meta.Child(@TypeOf(storage))).@"struct".field_names) |name| {
        const column = &@field(storage, name);

        if (column.capacity != @field(retained, name).capacity) column.deinit(allocator);
    }
}

fn appendText(column: *std.ArrayList([]const u8), source: []const []const u8, allocator: std.mem.Allocator, own: bool) std.mem.Allocator.Error!void {
    if (!own) {
        column.appendSliceAssumeCapacity(source);

        return;
    }

    for (source) |text| column.appendAssumeCapacity(try allocator.dupe(u8, text));
}

fn freeText(allocator: std.mem.Allocator, items: []const []const u8) void {
    for (items) |text| allocator.free(text);
}

fn appendOriginText(column: *std.ArrayList([]const u8), source: []const []const u8, allocator: std.mem.Allocator, own: bool, repeated: ?[]const u8) std.mem.Allocator.Error!void {
    if (repeated) |text| {
        const value = if (own) try allocator.dupe(u8, text) else text;

        @memset(column.addManyAsSliceAssumeCapacity(source.len), value);
    } else try appendText(column, source, allocator, own);
}

pub fn offsets(target: *const ir.TypeStorage) Offsets {
    return .{
        .children = @truncate(target.children.items.len),
        .fields = @truncate(target.field_types.items.len),
        .names = @truncate(target.names.items.len),
    };
}
