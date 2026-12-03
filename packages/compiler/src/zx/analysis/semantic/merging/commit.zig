const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Origins = @import("nominal_data");
const View = @import("publication/view.zig");
const Options = View.Options;
const ConstructionIndex = @import("../../types/hash_index.zig");
const Merge = zx.facade.OperationWith(@import("generated_frontend_modules_facade"), "TypeMerge", "type_merge", .{ .value_out = true });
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

pub fn append(allocator: std.mem.Allocator, target: *ir.TypeStorage, origins: ?*Origins.Storage, delta: anytype, bindings: anytype) std.mem.Allocator.Error!void {
    try appendWithPayload(allocator, allocator, target, origins, delta, bindings);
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

pub fn commitPlan(allocator: std.mem.Allocator, target: *ir.TypeStorage, origins: ?*Origins.Storage, plan: anytype) std.mem.Allocator.Error!void {
    var view: View = undefined;

    view.init(.{
        .allocator = allocator,
        .payload = allocator,
        .types = target,
        .origins = origins,
    });

    try view.commit(plan);
}

pub fn snapshot(allocator: std.mem.Allocator, table: ir.TypeTable, comptime own_text: bool) std.mem.Allocator.Error!ir.TypeStorage {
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

pub fn snapshotPlan(allocator: std.mem.Allocator, plan: anytype) std.mem.Allocator.Error!ir.TypeStorage {
    if (plan.delta.kinds.len == 0) return .{};

    var target: ir.TypeStorage = .{};
    var view: View = undefined;

    view.init(.{
        .allocator = allocator,
        .payload = allocator,
        .types = &target,
        .origins = null,
        .precise = true,
    });

    try view.commit(plan);

    return target;
}

pub fn merge(request: Request) MergeError![]const ir.TypeId {
    if (!request.origins.hasValidShape()) return error.InvalidModule;

    var arena = std.heap.ArenaAllocator.init(request.temporary);

    defer arena.deinit();

    var registration: Registration = undefined;

    try registration.init(&request);

    const input = registration.bind(MergeInput);

    const result = Merge.executeIn(arena.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
        else => return error.InvalidModule,
    };

    const plan = result.publication orelse return switch (result.status) {
        .Ready => unreachable,
        .MissingOrigin => error.MissingNominalOrigin,
        .Conflict => error.ConflictingNominalType,
        .Invalid => error.InvalidModule,
    };

    const mapping = try request.mapping_allocator.dupe(u32, result.mapping);

    errdefer request.mapping_allocator.free(mapping);

    var refreshed: ConstructionIndex = .{};

    errdefer refreshed.deinit(request.allocator);

    if (result.index_update) |update| {
        const cache = request.base_index.?;
        const target = if (update.refreshed != null) &refreshed else cache;

        try target.reserve(request.allocator, update.refreshed, update.rows.len);
    }

    try registration.output.commit(plan);

    if (result.index_update) |update| {
        const cache = request.base_index.?;
        const target = if (update.refreshed != null) &refreshed else cache;

        target.publish(update.refreshed);

        for (update.rows) |row| target.append(row.hash, @intCast(row.slot));

        if (update.refreshed != null) {
            cache.deinit(request.allocator);

            cache.* = refreshed;
        }
    }

    return @ptrCast(mapping);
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
const Index = std.meta.Child(@typeInfo(@FieldType(MergeInput, "base_index")).optional.child);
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
    base_index: ?*ConstructionIndex = null,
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
    base_index: ?Index,
    pub fn init(self: *Registration, request: *const Request) std.mem.Allocator.Error!void {
        self.mapping.init(request);

        self.base_index = if (request.base_index) |index| ready: {
            _ = try @import("../../types/index_refresh.zig").refresh(index, request.allocator, request.temporary, request.items.view());

            break :ready index.view(Index);
        } else null;

        self.output.init(.{
            .allocator = request.allocator,
            .payload = request.allocator,
            .types = request.items,
            .origins = request.nominal,
        });
    }
    pub fn bind(self: *const Registration, comptime Target: type) Target {
        return .{
            .preparation = zx.columns.pointer(@FieldType(Target, "preparation"), &self.mapping.input),
            .publication = zx.columns.pointer(@FieldType(Target, "publication"), &self.output.target),
            .base_index = zx.columns.view(@FieldType(Target, "base_index"), if (self.base_index) |*index| index else null),
        };
    }
};
