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
mut_masks: column_storage.List(Table, "mut_masks") = .empty,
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
    const control = value.body.control.*;

    try self.reserve(allocator, 1);
    if (value.external != null) try self.external.reserve(allocator, 1);

    self.appendPorts(.{
        .file_name = value.file_name,
        .input_type = value.input_type,
        .output_type = value.output_type,
        .output_ownership = value.output_ownership,
        .mut_mask = value.mut_mask,
        .external = value.external,
    });

    self.store_modes.appendAssumeCapacity(value.store_mode);
    self.contracts.appendAssumeCapacity(value.contracts);
    self.symbols.appendAssumeCapacity(value.symbols);
    self.expressions.appendAssumeCapacity(value.expressions);
    self.control.appendAssumeCapacity(control);
    self.roots.appendAssumeCapacity(if (value.body.root) |id| @backingInt(id) else null);
    self.stores.appendAssumeCapacity(value.stores);
}

pub fn publishBody(self: *Self, allocator: std.mem.Allocator, body: anytype) std.mem.Allocator.Error!void {
    return self.publishColumnsImpl(allocator, body, null, false);
}

/// Transfers typed column values into an already reserved row, allocating external storage when needed.
pub fn publishColumns(self: *Self, allocator: std.mem.Allocator, row: anytype, index: ?usize) std.mem.Allocator.Error!void {
    return self.publishColumnsImpl(allocator, row, index, false);
}

/// Deep-copies typed column values from a temporary scratch result into `allocator`.
pub fn publishColumnsCopied(self: *Self, allocator: std.mem.Allocator, row: anytype, index: ?usize) std.mem.Allocator.Error!void {
    return self.publishColumnsImpl(allocator, row, index, true);
}

pub fn appendRows(self: *Self, allocator: std.mem.Allocator, rows: anytype) std.mem.Allocator.Error!void {
    for (rows) |row| try self.publishColumns(allocator, row, null);
}

pub fn copyString(allocator: std.mem.Allocator, text: []const u8) std.mem.Allocator.Error![]const u8 {
    return if (text.len == 0) "" else try allocator.dupe(u8, text);
}

pub fn copyStrings(allocator: std.mem.Allocator, values: []const []const u8) std.mem.Allocator.Error![]const []const u8 {
    if (values.len == 0) return &.{};

    const result = try allocator.alloc([]const u8, values.len);

    for (values, result) |text, *slot| slot.* = try copyString(allocator, text);

    return result;
}

pub fn copySlice(comptime T: type, allocator: std.mem.Allocator, values: []const T) std.mem.Allocator.Error![]const T {
    return if (values.len == 0) &.{} else try allocator.dupe(T, values);
}

pub fn copySymbols(allocator: std.mem.Allocator, src: ir.SymbolTable) std.mem.Allocator.Error!ir.SymbolTable {
    if (src.count() == 0) return .{};

    return .{
        .names = try copyStrings(allocator, src.names),
        .ownership = try copySlice(ir.SymbolTable.Ownership, allocator, src.ownership),
        .span_end = try copySlice(u64, allocator, src.span_end),
        .span_start = try copySlice(u64, allocator, src.span_start),
        .types = try copySlice(u32, allocator, src.types),
    };
}

pub fn copyExpressions(allocator: std.mem.Allocator, src: ir.ExpressionTable) std.mem.Allocator.Error!ir.ExpressionTable {
    if (src.count() == 0 and src.extra.len == 0 and src.strings.len == 0) return .{};

    return .{
        .extra = try copySlice(u32, allocator, src.extra),
        .kinds = try copySlice(std.meta.Elem(@TypeOf(src.kinds)), allocator, src.kinds),
        .lhs = try copySlice(u32, allocator, src.lhs),
        .rhs = try copySlice(u32, allocator, src.rhs),
        .spans = try copySlice(u64, allocator, src.spans),
        .strings = try copyStrings(allocator, src.strings),
        .types = try copySlice(u32, allocator, src.types),
    };
}

pub fn copyControl(allocator: std.mem.Allocator, src: ir.ControlTable) std.mem.Allocator.Error!ir.ControlTable {
    var result: ir.ControlTable = .{};

    inline for (@typeInfo(ir.ControlTable).@"struct".field_names) |name| {
        const slice = @field(src, name);

        if (slice.len != 0) @field(result, name) = try allocator.dupe(std.meta.Elem(@TypeOf(slice)), slice);
    }

    return result;
}

pub fn copyContracts(allocator: std.mem.Allocator, src: ir.ContractTable) std.mem.Allocator.Error!ir.ContractTable {
    if (src.count() == 0) return .{};

    const copied_symbols = try allocator.alloc(ir.SymbolTable, src.symbols.len);

    for (src.symbols, copied_symbols) |row, *slot| slot.* = try copySymbols(allocator, row);

    const copied_expressions = try allocator.alloc(ir.ExpressionTable, src.expressions.len);

    for (src.expressions, copied_expressions) |row, *slot| slot.* = try copyExpressions(allocator, row);

    return .{
        .expressions = copied_expressions,
        .kinds = try copySlice(ir.ContractTable.Kind, allocator, src.kinds),
        .predicates = try copySlice(u32, allocator, src.predicates),
        .span_end = try copySlice(u64, allocator, src.span_end),
        .span_start = try copySlice(u64, allocator, src.span_start),
        .symbols = copied_symbols,
    };
}

pub fn copyStores(allocator: std.mem.Allocator, src: ir.StoreTable) std.mem.Allocator.Error!ir.StoreTable {
    if (src.count() == 0) return .{};

    return .{
        .handles = try copyStrings(allocator, src.handles),
        .paths = try copyStrings(allocator, src.paths),
        .readable = try copySlice(bool, allocator, src.readable),
        .types = try copySlice(u32, allocator, src.types),
        .writable = try copySlice(bool, allocator, src.writable),
    };
}

fn publishColumnsImpl(self: *Self, allocator: ?std.mem.Allocator, row: anytype, index: ?usize, comptime deep_copy: bool) std.mem.Allocator.Error!void {
    const Row = @import("../facade_view.zig").DerefOne(@TypeOf(row));

    const ext_idx: ?u32 = if (comptime @hasField(Row, "external"))
        if (row.external) |ext| (if (deep_copy) try self.external.publishRowCopied(allocator.?, ext) else try self.external.publishRow(allocator.?, ext)) else null

    else
        null;

    inline for (@typeInfo(Row).@"struct".field_names) |name| {
        if (comptime std.mem.eql(u8, name, "zx_origin") or std.mem.eql(u8, name, "external")) continue;

        const column = &@field(self, name);
        const Value = std.meta.Elem(@TypeOf(column.items));
        const raw = columns.view(Value, @field(row, name));

        const value = if (!deep_copy) raw else if (comptime std.mem.eql(u8, name, "files"))
            try copyString(allocator.?, raw)

        else if (comptime std.mem.eql(u8, name, "symbols"))
            try copySymbols(allocator.?, raw)
        else if (comptime std.mem.eql(u8, name, "expressions"))
            try copyExpressions(allocator.?, raw)
        else if (comptime std.mem.eql(u8, name, "control"))
            try copyControl(allocator.?, raw)
        else if (comptime std.mem.eql(u8, name, "contracts"))
            try copyContracts(allocator.?, raw)
        else if (comptime std.mem.eql(u8, name, "stores"))
            try copyStores(allocator.?, raw)
        else
            raw;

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

    self.mut_masks.appendAssumeCapacity(value.mut_mask);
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
        inline for (hot_fields) |name| allocator.free(@field(result, name));
        self.deinit(allocator);

        return error.OutOfMemory;
    }

    return result;
}

pub fn deinit(self: *Self, allocator: std.mem.Allocator) void {
    inline for (hot_fields) |name| @field(self, name).deinit(allocator);
    self.external.deinit(allocator);

    self.* = .{};
}

pub fn pop(self: *Self, allocator: std.mem.Allocator) ?ir.Function {
    _ = allocator;

    if (self.count() == 0) return null;

    const index = self.count() - 1;
    const value = self.at(index);

    if (self.externals.items[index] != null) self.external.pop();

    inline for (hot_fields) |name| _ = @field(self, name).pop();

    return value;
}

/// Discards columns whose backing slices are released with their allocation domain.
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
