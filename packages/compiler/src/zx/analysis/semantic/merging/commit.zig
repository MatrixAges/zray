const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Origins = @import("nominal_data");
const View = @import("publication/view.zig");
const Options = View.Options;
const Merge = @import("generated_type_merge");
const MergeInput = std.meta.Child(Merge.Input);
pub const Preparation = std.meta.Child(@FieldType(MergeInput, "preparation"));
pub const Error = std.mem.Allocator.Error || error{InvalidModule};
const scalars = std.enums.values(ir.Scalar);

const scalar_ids = blk: {
    var ids: [scalars.len]u32 = undefined;

    for (scalars, &ids) |scalar, *id| id.* = @backingInt(scalar);

    break :blk ids;
};

pub const scalar_rows: ir.TypeTable = .{
    .kinds = &@as([scalars.len]u8, @splat(@backingInt(std.meta.Tag(ir.Type).scalar))),
    .first = &scalar_ids,
    .second = &@as([scalars.len]u32, @splat(0)),
    .labels = &@as([scalars.len][]const u8, @splat("")),
};

pub fn initializeScalars(allocator: std.mem.Allocator, target: *ir.TypeStorage) std.mem.Allocator.Error!void {
    const ids = try target.reserveDelta(allocator, scalar_rows);

    @memcpy(ids, scalar_rows.first);
    target.publishDelta(scalar_rows);
}

pub fn copy(allocator: std.mem.Allocator, values: ir.TypeTable) std.mem.Allocator.Error!ir.TypeTable {
    const result = try storage(allocator, values);

    return result.view();
}

pub fn storage(allocator: std.mem.Allocator, table: ir.TypeTable) std.mem.Allocator.Error!ir.TypeStorage {
    return snapshot(allocator, table, true);
}

/// Borrows the text of an existing type table and owns its column storage.
pub fn columns(allocator: std.mem.Allocator, table: ir.TypeTable) std.mem.Allocator.Error!ir.TypeStorage {
    return snapshot(allocator, table, false);
}

const RegisterPlan = struct {
    temporary: std.mem.Allocator,
    preparation: *const Preparation,
    mapping_allocator: std.mem.Allocator,
};

const RegistrationResult = struct {
    status: @FieldType(std.meta.Child(Merge.Output), "status"),
    mapping: []const ir.TypeId = &.{},
};

pub fn appendTypes(allocator: std.mem.Allocator, target: *ir.TypeStorage, delta: anytype) std.mem.Allocator.Error!void {
    try append(allocator, target, null, delta, @as(Origins.Table, .{}));
}

pub fn append(allocator: std.mem.Allocator, target: *ir.TypeStorage, origins: ?*Origins.Storage, delta: anytype, bindings: anytype) std.mem.Allocator.Error!void {
    try appendWithPayload(allocator, allocator, target, origins, delta, bindings);
}

pub fn retainSuffix(allocator: std.mem.Allocator, target: *ir.TypeStorage, origins: *Origins.Storage, base_labels: *const []const []const u8, delta: anytype, bindings: anytype) std.mem.Allocator.Error!void {
    try write(.{
        .allocator = allocator,
        .payload = allocator,
        .types = target,
        .origins = origins,
        .base_labels = base_labels,
    }, zx.columns.view(ir.TypeTable, delta), bindings);
}

pub fn appendWithPayload(allocator: std.mem.Allocator, payload: std.mem.Allocator, target: *ir.TypeStorage, origins: ?*Origins.Storage, delta: anytype, bindings: anytype) std.mem.Allocator.Error!void {
    const base = View.offsets(target);

    try write(.{
        .allocator = allocator,
        .payload = payload,
        .types = target,
        .origins = origins,
        .offsets = &base,
    }, zx.columns.view(ir.TypeTable, delta), bindings);
}

pub fn appendConstructed(allocator: std.mem.Allocator, target: *ir.TypeStorage, table: ir.TypeTable, owns_names: bool) std.mem.Allocator.Error!void {
    try write(.{
        .allocator = allocator,
        .payload = allocator,
        .types = target,
        .origins = null,
        .text_mode = if (owns_names) .OwnNames else .Borrow,
    }, table, @as(Origins.Table, .{}));
}

pub fn snapshot(allocator: std.mem.Allocator, table: ir.TypeTable, comptime own_text: bool) std.mem.Allocator.Error!ir.TypeStorage {
    if (comptime !@import("parser_options").generated_parser) return snapshotSeed(allocator, table, own_text);

    var target: ir.TypeStorage = .{};

    if (table.count() == 0) return target;

    errdefer target.deinit(allocator);

    try write(.{
        .allocator = allocator,
        .payload = allocator,
        .types = &target,
        .origins = null,
        .text_mode = if (own_text) .Own else .Borrow,
        .precise = true,
    }, table, @as(Origins.Table, .{}));

    return target;
}

fn snapshotSeed(allocator: std.mem.Allocator, table: ir.TypeTable, comptime own_text: bool) std.mem.Allocator.Error!ir.TypeStorage {
    var target: ir.TypeStorage = .{};

    inline for (@typeInfo(ir.TypeStorage).@"struct".field_names) |name| {
        const source = @field(table, name);
        const is_text = std.meta.Elem(@TypeOf(source)) == []const u8;

        const column = if (comptime own_text and is_text) owned: {
            const values = try allocator.alloc([]const u8, source.len);

            for (source, values) |value, *slot| slot.* = try allocator.dupe(u8, value);

            break :owned values;
        } else try allocator.dupe(std.meta.Elem(@TypeOf(source)), source);

        @field(target, name) = @FieldType(ir.TypeStorage, name).fromOwnedSlice(column);
    }

    return target;
}

fn registerPlan(allocator: std.mem.Allocator, target: *ir.TypeStorage, origins: *Origins.Storage, registration: RegisterPlan) Error!RegistrationResult {
    const base = View.offsets(target);
    var view: View = undefined;

    view.init(.{
        .allocator = allocator,
        .payload = allocator,
        .types = target,
        .origins = origins,
        .offsets = &base,
    });

    const input: MergeInput = .{ .preparation = registration.preparation, .publication = &view.target };

    const result = Merge.executeIn(registration.temporary, &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
        else => return error.InvalidModule,
    };

    const plan = result.publication orelse return .{ .status = result.status };
    const mapping = try registration.mapping_allocator.dupe(u32, result.mapping);

    errdefer registration.mapping_allocator.free(mapping);

    try view.commit(plan);

    return .{ .status = result.status, .mapping = @ptrCast(mapping) };
}

pub fn write(options: Options, table: ir.TypeTable, bindings: anytype) std.mem.Allocator.Error!void {
    var scratch = std.heap.ArenaAllocator.init(options.allocator);

    defer scratch.deinit();

    var view: View = undefined;

    view.init(options);

    var pending = try view.prepare(scratch.allocator(), table, bindings);

    pending.publish();
}

const Data = std.meta.Child(@FieldType(Preparation, "request"));
const Table = std.meta.Child(@FieldType(Data, "source"));
const Bindings = std.meta.Child(@FieldType(Data, "origins"));
const Limits = std.meta.Child(@typeInfo(@FieldType(Preparation, "validation")).optional.child);
pub const MergeError = std.mem.Allocator.Error || error{ InvalidModule, MissingNominalOrigin, ConflictingNominalType };

pub const Request = struct {
    allocator: std.mem.Allocator,
    mapping_allocator: std.mem.Allocator,
    temporary: std.mem.Allocator,
    source: ir.TypeTable,
    origins: Origins.Table,
    items: *ir.TypeStorage,
    nominal: *Origins.Storage,
    first: usize,
    source_first: usize = 0,
    checked: bool,
    complete: bool,
};

const MergePreparation = struct {
    source: Table,
    base: Table,
    origins: Bindings,
    base_origins: Bindings,
    data: Data,
    limits: Limits,
    input: Preparation,
    pub fn init(self: *MergePreparation, request: *const Request) void {
        self.source = ir.TypeTable.borrow(Table, request.source);
        self.base = ir.TypeTable.borrow(Table, request.items.view());
        self.origins = Origins.Table.borrow(Bindings, request.origins);
        self.base_origins = Origins.Table.borrow(Bindings, request.nominal.view());
        self.limits = .{ .maximum_count = std.math.maxInt(u32), .scalar_count = std.enums.values(ir.Scalar).len };

        self.data = .{
            .source = &self.source,
            .origins = &self.origins,
            .base = &self.base,
            .base_origins = &self.base_origins,
            .first = request.first,
            .source_first = request.source_first,
            .checked = request.checked,
        };

        self.input = .{
            .request = &self.data,
            .names = request.origins.names,
            .complete = request.complete,
            .validation = &self.limits,
        };
    }
};

pub const Registration = struct {
    const Output = View;
    mapping: MergePreparation,
    output: Output,
    offsets: Output.Offsets,
    pub fn init(self: *Registration, request: *const Request) void {
        self.mapping.init(request);

        self.offsets = Output.offsets(request.items);

        self.output.init(.{
            .allocator = request.allocator,
            .payload = request.allocator,
            .types = request.items,
            .origins = request.nominal,
            .offsets = &self.offsets,
        });
    }
    pub fn bind(self: *const Registration, comptime Target: type) Target {
        return .{
            .preparation = zx.columns.pointer(@FieldType(Target, "preparation"), &self.mapping.input),
            .publication = zx.columns.pointer(@FieldType(Target, "publication"), &self.output.target),
        };
    }
};

pub fn merge(request: Request) MergeError![]const ir.TypeId {
    var arena = std.heap.ArenaAllocator.init(request.temporary);

    defer arena.deinit();

    var preparation: MergePreparation = undefined;

    preparation.init(&request);

    const result = try registerPlan(request.allocator, request.items, request.nominal, .{
        .temporary = arena.allocator(),
        .preparation = &preparation.input,
        .mapping_allocator = request.mapping_allocator,
    });

    return switch (result.status) {
        .Ready => result.mapping,
        .MissingOrigin => error.MissingNominalOrigin,
        .Conflict => error.ConflictingNominalType,
        .Invalid => error.InvalidModule,
    };
}
