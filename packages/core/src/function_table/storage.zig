const std = @import("std");
const column_storage = @import("../columns.zig").storage;
const columns = @import("../columns.zig");
const ir = @import("../ir.zig");
const Table = @import("root.zig");
const Self = @This();
pub const hot_fields = Table.hot_fields;

files: column_storage.List(Table, "files") = .empty,
input_types: column_storage.List(Table, "input_types") = .empty,
output_types: column_storage.List(Table, "output_types") = .empty,
ownership: column_storage.List(Table, "ownership") = .empty,
store_modes: column_storage.List(Table, "store_modes") = .empty,
contracts: column_storage.List(Table, "contracts") = .empty,
symbols: column_storage.List(Table, "symbols") = .empty,
expressions: column_storage.List(Table, "expressions") = .empty,
control: column_storage.List(Table, "control") = .empty,
roots: column_storage.List(Table, "roots") = .empty,
stores: column_storage.List(Table, "stores") = .empty,
externals: column_storage.List(Table, "externals") = .empty,
external: ir.ExternalStorage = .{},
pub fn count(self: *const Self) usize {
    return self.files.items.len;
}

pub fn at(self: *const Self, index: usize) ir.Function {
    return self.view().at(index);
}

pub fn append(self: *Self, allocator: std.mem.Allocator, value: ir.Function) std.mem.Allocator.Error!void {
    try self.reserve(allocator, 1);
    if (value.external != null) try self.external.reserve(allocator, 1);

    self.appendOwnedAssumeCapacity(value, try ownDescriptors(allocator, value));
}

pub fn ownDescriptors(allocator: std.mem.Allocator, value: ir.Function) std.mem.Allocator.Error!Descriptors {
    const symbols = try descriptor(allocator, value.symbols, &empty_symbols);

    errdefer if (symbols != &empty_symbols) allocator.destroy(symbols);

    const expressions = try descriptor(allocator, value.expressions, &empty_expressions);

    errdefer if (expressions != &empty_expressions) allocator.destroy(expressions);

    const stores = try descriptor(allocator, value.stores, &empty_stores);

    errdefer if (stores != &empty_stores) allocator.destroy(stores);

    const contracts = try descriptor(allocator, value.contracts, &empty_contracts);

    return .{
        .symbols = symbols,
        .expressions = expressions,
        .stores = stores,
        .contracts = contracts,
    };
}

pub const Descriptors = struct {
    symbols: *const ir.SymbolTable,
    expressions: *const ir.ExpressionTable,
    stores: ?*const ir.StoreTable,
    contracts: *const ir.ContractTable,
};

/// Takes ownership of the function's table descriptors after capacity is reserved.
pub fn appendOwnedAssumeCapacity(self: *Self, value: ir.Function, owned: Descriptors) void {
    self.appendBodyAssumeCapacity(.{
        .file_name = value.file_name,
        .input_type = value.input_type,
        .output_type = value.output_type,
        .output_ownership = value.output_ownership,
        .external = value.external,
    }, value.store_mode, value.body, owned);
}

pub fn appendBodyAssumeCapacity(self: *Self, signature: ir.Signature, store_mode: ir.StoreMode, body: ir.ControlBody, owned: Descriptors) void {
    self.appendPorts(signature);
    self.store_modes.appendAssumeCapacity(store_mode);
    self.contracts.appendAssumeCapacity(owned.contracts);
    self.symbols.appendAssumeCapacity(owned.symbols);
    self.expressions.appendAssumeCapacity(owned.expressions);
    self.control.appendAssumeCapacity(body.control);
    self.roots.appendAssumeCapacity(if (body.root) |id| @backingInt(id) else null);
    self.stores.appendAssumeCapacity(owned.stores orelse &empty_stores);
}

pub fn publishBody(self: *Self, allocator: std.mem.Allocator, body: anytype) std.mem.Allocator.Error!void {
    return self.publishColumnsImpl(allocator, body, null);
}

/// Transfers typed column values into an already reserved row, allocating external storage when needed.
pub fn publishColumns(self: *Self, allocator: std.mem.Allocator, row: anytype, index: ?usize) std.mem.Allocator.Error!void {
    return self.publishColumnsImpl(allocator, row, index);
}

pub fn appendRows(self: *Self, allocator: std.mem.Allocator, rows: anytype) std.mem.Allocator.Error!void {
    for (rows) |row| try self.publishColumns(allocator, row, null);
}

fn publishColumnsImpl(self: *Self, allocator: ?std.mem.Allocator, row: anytype, index: ?usize) std.mem.Allocator.Error!void {
    const Row = @import("../facade_view.zig").DerefOne(@TypeOf(row));

    const ext_idx: ?u32 = if (comptime @hasField(Row, "external"))
        if (row.external) |ext| try self.external.publishRow(allocator.?, ext) else null

    else
        null;

    inline for (@typeInfo(Row).@"struct".field_names) |name| {
        if (comptime std.mem.eql(u8, name, "zx_origin") or std.mem.eql(u8, name, "external")) continue;

        const column = &@field(self, name);
        const Value = std.meta.Elem(@TypeOf(column.items));
        const field_val = @field(row, name);

        const value: Value = if (comptime @typeInfo(Value) == .pointer and @typeInfo(Value).pointer.size == .one and @typeInfo(@TypeOf(field_val)) != .pointer) blk: {
            const Inner = @typeInfo(Value).pointer.child;
            const viewed = try columns.viewAlloc(Inner, allocator.?, field_val, false);

            break :blk if (Inner == ir.SymbolTable)
                try descriptor(allocator.?, viewed, &empty_symbols)
            else if (Inner == ir.ExpressionTable)
                try descriptor(allocator.?, viewed, &empty_expressions)
            else if (Inner == ir.StoreTable)
                try descriptor(allocator.?, viewed, &empty_stores)
            else if (Inner == ir.ContractTable)
                try descriptor(allocator.?, viewed, &empty_contracts)
            else inner_blk: {
                const copy = try allocator.?.create(Inner);

                copy.* = viewed;

                break :inner_blk copy;
            };
        } else columns.view(Value, field_val);

        if (index) |offset| {
            column.allocatedSlice()[column.items.len + offset] = value;
        } else {
            column.appendAssumeCapacity(value);
        }
    }

    if (comptime @hasField(Row, "external") or @hasField(Row, "store_modes")) {
        if (index) |offset| {
            self.externals.allocatedSlice()[self.externals.items.len + offset] = ext_idx;
        } else {
            self.externals.appendAssumeCapacity(ext_idx);
        }
    }
}

pub fn reserve(self: *Self, allocator: std.mem.Allocator, additional: usize) std.mem.Allocator.Error!void {
    if (additional == 0) return;
    if (additional > std.math.maxInt(u32) - self.count()) return error.OutOfMemory;

    inline for (hot_fields) |name| try @field(self, name).ensureUnusedCapacity(allocator, additional);
}

pub const empty_symbols: ir.SymbolTable = .{};
pub const empty_expressions: ir.ExpressionTable = .{};

const empty_body: ir.ControlBody = .{};
pub const empty_stores: ir.StoreTable = .{};
pub const empty_contracts: ir.ContractTable = .{};

inline fn appendPorts(self: *Self, value: ir.Signature) void {
    self.files.appendAssumeCapacity(value.file_name);
    self.input_types.appendAssumeCapacity(@backingInt(value.input_type));
    self.output_types.appendAssumeCapacity(@backingInt(value.output_type));

    self.ownership.appendAssumeCapacity(switch (value.output_ownership) {
        .copy => .Copy,
        .borrowed => .Borrowed,
        .owned => .Owned,
    });

    self.externals.appendAssumeCapacity(if (value.external) |external| self.external.appendAssumeCapacity(external) else null);
}

pub fn view(self: *const Self) Table {
    var result: Table = .{};

    inline for (hot_fields) |name| @field(result, name) = @field(self, name).items;

    result.external = self.external.view();

    return result;
}

pub fn finish(self: *Self, allocator: std.mem.Allocator) std.mem.Allocator.Error!Table {
    var result: Table = .{};

    const complete = collect: {
        inline for (hot_fields) |name| {
            @field(result, name) = @field(self, name).toOwnedSlice(allocator) catch break :collect false;
        }

        result.external = self.external.finish(allocator) catch break :collect false;

        break :collect true;
    };

    if (!complete) {
        for (result.symbols) |value| if (value != &empty_symbols) allocator.destroy(value);
        for (result.expressions) |value| if (value != &empty_expressions) allocator.destroy(value);
        for (result.stores) |value| if (value != &empty_stores) allocator.destroy(value);
        for (result.contracts) |value| if (value != &empty_contracts) allocator.destroy(value);

        inline for (hot_fields) |name| allocator.free(@field(result, name));
        self.deinit(allocator);

        return error.OutOfMemory;
    }

    return result;
}

pub fn deinit(self: *Self, allocator: std.mem.Allocator) void {
    for (self.symbols.items) |value| if (value != &empty_symbols) allocator.destroy(value);
    for (self.expressions.items) |value| if (value != &empty_expressions) allocator.destroy(value);
    for (self.stores.items) |value| if (value != &empty_stores) allocator.destroy(value);
    for (self.contracts.items) |value| if (value != &empty_contracts) allocator.destroy(value);

    inline for (hot_fields) |name| @field(self, name).deinit(allocator);
    self.external.deinit(allocator);

    self.* = .{};
}

pub fn pop(self: *Self, allocator: std.mem.Allocator) ?ir.Function {
    if (self.count() == 0) return null;

    const index = self.count() - 1;
    const value = self.at(index);

    if (self.symbols.items[index] != &empty_symbols) allocator.destroy(self.symbols.items[index]);
    if (self.expressions.items[index] != &empty_expressions) allocator.destroy(self.expressions.items[index]);
    if (self.stores.items[index] != &empty_stores) allocator.destroy(self.stores.items[index]);
    if (self.contracts.items[index] != &empty_contracts) allocator.destroy(self.contracts.items[index]);
    if (self.externals.items[index] != null) self.external.pop();

    inline for (hot_fields) |name| _ = @field(self, name).pop();

    return value;
}

/// Discards columns whose owned descriptors are released with their allocation domain.
pub fn retainPrefix(self: *Self, retained: usize) void {
    std.debug.assert(retained <= self.count());

    const external_retained: usize = count: {
        var idx = retained;

        while (idx > 0) {
            idx -= 1;

            if (self.externals.items[idx]) |ext| break :count ext + 1;
        }

        break :count 0;
    };

    inline for (hot_fields) |name| {
        @field(self, name).shrinkRetainingCapacity(retained);
    }

    self.external.shrinkRetainingCapacity(external_retained);
}

fn descriptor(allocator: std.mem.Allocator, value: anytype, comptime empty: *const @TypeOf(value)) std.mem.Allocator.Error!*const @TypeOf(value) {
    const is_empty = check: {
        inline for (@typeInfo(@TypeOf(value)).@"struct".field_names) |name| {
            if (@field(value, name).len != 0) break :check false;
        }

        break :check true;
    };

    if (is_empty) return empty;

    const copy = try allocator.create(@TypeOf(value));

    copy.* = value;

    return copy;
}
