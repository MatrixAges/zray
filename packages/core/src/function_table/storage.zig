const std = @import("std");
const Layouts = @import("../ir.zig").Layouts;
const column_storage = @import("../columns.zig").storage;
const ir = @import("../ir.zig");
const Self = @This();
const Table = @import("root.zig");

files: column_storage.List(Table, "files") = .empty,
input_types: column_storage.List(Table, "input_types") = .empty,
output_types: column_storage.List(Table, "output_types") = .empty,
ownership: column_storage.List(Table, "ownership") = .empty,
store_modes: column_storage.List(Table, "store_modes") = .empty,
contracts: column_storage.List(Table, "contracts") = .empty,
native_inputs: column_storage.List(Table, "native_inputs") = .empty,
native_modules: column_storage.List(Table, "native_modules") = .empty,
native_members: column_storage.List(Table, "native_members") = .empty,
native_exports: column_storage.List(Table, "native_exports") = .empty,
native_allocators: column_storage.List(Table, "native_allocators") = .empty,
native_io: column_storage.List(Table, "native_io") = .empty,
native_process: column_storage.List(Table, "native_process") = .empty,
native_tuples: column_storage.List(Table, "native_tuples") = .empty,
native_fallible: column_storage.List(Table, "native_fallible") = .empty,
native_errors: column_storage.List(Table, "native_errors") = .empty,
native_concurrent: column_storage.List(Table, "native_concurrent") = .empty,
symbols: column_storage.List(Table, "symbols") = .empty,
expressions: column_storage.List(Table, "expressions") = .empty,
control: column_storage.List(Table, "control") = .empty,
roots: column_storage.List(Table, "roots") = .empty,
stores: column_storage.List(Table, "stores") = .empty,
pub fn count(self: *const Self) usize {
    return self.files.items.len;
}

pub fn at(self: *const Self, index: usize) ir.Function {
    return self.view().at(index);
}

pub fn append(self: *Self, allocator: std.mem.Allocator, value: ir.Function) std.mem.Allocator.Error!void {
    try self.reserve(allocator, 1);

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
    if (comptime Layouts != void) return Publication.append(self, signature, store_mode, body, owned);

    self.appendPorts(signature);
    self.store_modes.appendAssumeCapacity(store_mode);
    self.contracts.appendAssumeCapacity(owned.contracts);
    self.symbols.appendAssumeCapacity(owned.symbols);
    self.expressions.appendAssumeCapacity(owned.expressions);
    self.control.appendAssumeCapacity(body.control);
    self.roots.appendAssumeCapacity(if (body.root) |id| @backingInt(id) else null);
    self.stores.appendAssumeCapacity(owned.stores orelse &empty_stores);
}

pub fn publishBody(self: *Self, body: anytype) void {
    Publication.publishBody(self, body, null);
}

/// Transfers typed column values into an already reserved row.
pub fn publishColumns(self: *Self, row: anytype, index: ?usize) void {
    const columns = @import("../columns.zig");

    inline for (@typeInfo(std.meta.Child(@TypeOf(row))).@"struct".field_names) |name| {
        if (comptime std.mem.eql(u8, name, "zx_origin")) continue;

        const column = &@field(self, name);
        const Value = std.meta.Elem(@TypeOf(column.items));
        const value = columns.view(Value, @field(row, name));

        if (index) |offset| {
            column.allocatedSlice()[column.items.len + offset] = value;
        } else {
            column.appendAssumeCapacity(value);
        }
    }
}

pub fn reserve(self: *Self, allocator: std.mem.Allocator, additional: usize) std.mem.Allocator.Error!void {
    if (additional == 0) return;
    if (additional > std.math.maxInt(u32) - self.count()) return error.OutOfMemory;

    inline for (@typeInfo(Self).@"struct".field_names) |name| try @field(self, name).ensureUnusedCapacity(allocator, additional);
}

pub const empty_symbols: ir.SymbolTable = .{};
pub const empty_expressions: ir.ExpressionTable = .{};

const empty_body: ir.ControlBody = .{};
pub const empty_stores: ir.StoreTable = .{};
pub const empty_contracts: ir.ContractTable = .{};

pub fn appendSignatureAssumeCapacity(self: *Self, signature: ir.Signature) void {
    std.debug.assert(signature.external != null);
    self.appendPorts(signature);
    self.store_modes.appendAssumeCapacity(.transaction);
    self.contracts.appendAssumeCapacity(&empty_contracts);
    self.symbols.appendAssumeCapacity(&empty_symbols);
    self.expressions.appendAssumeCapacity(&empty_expressions);
    self.control.appendAssumeCapacity(empty_body.control);
    self.roots.appendAssumeCapacity(null);
    self.stores.appendAssumeCapacity(&empty_stores);
}

inline fn appendPorts(self: *Self, value: ir.Signature) void {
    self.files.appendAssumeCapacity(value.file_name);
    self.input_types.appendAssumeCapacity(@backingInt(value.input_type));
    self.output_types.appendAssumeCapacity(@backingInt(value.output_type));

    self.ownership.appendAssumeCapacity(switch (value.output_ownership) {
        .copy => .Copy,
        .borrowed => .Borrowed,
        .owned => .Owned,
    });

    self.native_inputs.appendAssumeCapacity(if (value.external) |external| if (external.input) |input| input.names else null else null);
    self.native_modules.appendAssumeCapacity(if (value.external) |external| @backingInt(external.module) else null);
    self.native_members.appendAssumeCapacity(if (value.external) |external| external.member else &.{});
    self.native_exports.appendAssumeCapacity(if (value.external) |external| external.export_name else null);
    self.native_allocators.appendAssumeCapacity(if (value.external) |external| external.allocator_argument else false);
    self.native_io.appendAssumeCapacity(if (value.external) |external| external.io_argument else false);
    self.native_process.appendAssumeCapacity(if (value.external) |external| external.process_argument else false);
    self.native_tuples.appendAssumeCapacity(if (value.external) |external| external.expand_tuple else false);
    self.native_fallible.appendAssumeCapacity(if (value.external) |external| external.fallible else false);
    self.native_errors.appendAssumeCapacity(if (value.external) |external| external.errors else null);
    self.native_concurrent.appendAssumeCapacity(if (value.external) |external| external.concurrent else false);
}

pub fn view(self: *const Self) Table {
    var result: Table = .{};

    inline for (@typeInfo(Self).@"struct".field_names) |name| @field(result, name) = @field(self, name).items;

    return result;
}

pub fn finish(self: *Self, allocator: std.mem.Allocator) std.mem.Allocator.Error!Table {
    var result: Table = .{};

    const complete = collect: {
        inline for (@typeInfo(Self).@"struct".field_names) |name| {
            @field(result, name) = @field(self, name).toOwnedSlice(allocator) catch break :collect false;
        }

        break :collect true;
    };

    if (!complete) {
        for (result.symbols) |value| if (value != &empty_symbols) allocator.destroy(value);
        for (result.expressions) |value| if (value != &empty_expressions) allocator.destroy(value);
        for (result.stores) |value| if (value != &empty_stores) allocator.destroy(value);
        for (result.contracts) |value| if (value != &empty_contracts) allocator.destroy(value);

        inline for (@typeInfo(Table).@"struct".field_names) |name| allocator.free(@field(result, name));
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

    inline for (@typeInfo(Self).@"struct".field_names) |name| @field(self, name).deinit(allocator);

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

    inline for (@typeInfo(Self).@"struct".field_names) |name| _ = @field(self, name).pop();

    return value;
}

/// Discards columns whose owned descriptors are released with their allocation domain.
pub fn retainPrefix(self: *Self, retained: usize) void {
    std.debug.assert(retained <= self.count());

    inline for (@typeInfo(Self).@"struct".field_names) |name| {
        @field(self, name).shrinkRetainingCapacity(retained);
    }
}

fn descriptor(allocator: std.mem.Allocator, value: anytype, comptime empty: *const @TypeOf(value)) std.mem.Allocator.Error!*const @TypeOf(value) {
    const is_empty = check: {
        inline for (@typeInfo(@TypeOf(value)).@"struct".field_names) |name| {
            if (@field(value, name).len != 0) break :check false;
        }

        break :check true;
    };

    if (is_empty) return empty;

    const result = try allocator.create(@TypeOf(value));

    result.* = value;

    return result;
}

const Publication = struct {
    const columns = @import("../columns.zig");
    const generated = @import("../facade.zig").OperationWith(@import("generated_core_facade"), "FunctionTablePublish", "function_table_publish", .{ .wrap_in = true });
    const OptionalNative = generated.Input;
    const Native = std.meta.Child(std.meta.Child(OptionalNative));
    const Body = Layouts.FunctionBodyRow;

    pub fn append(storage: *ir.FunctionStorage, signature: ir.Signature, store_mode: ir.StoreMode, control: ir.ControlBody, owned: ir.FunctionStorage.Descriptors) void {
        const body: Body = .{
            .files = signature.file_name,
            .input_types = @backingInt(signature.input_type),
            .output_types = @backingInt(signature.output_type),
            .ownership = @fromBackingInt(@intCast(@backingInt(signature.output_ownership))),
            .store_modes = @fromBackingInt(@intCast(@backingInt(store_mode))),
            .contracts = columns.pointer(@FieldType(Body, "contracts"), owned.contracts),
            .symbols = columns.pointer(@FieldType(Body, "symbols"), owned.symbols),
            .expressions = columns.pointer(@FieldType(Body, "expressions"), owned.expressions),
            .control = columns.pointer(@FieldType(Body, "control"), control.control),
            .roots = if (control.root) |id| @backingInt(id) else null,
            .stores = columns.pointer(@FieldType(Body, "stores"), owned.stores orelse &ir.FunctionStorage.empty_stores),
        };

        const native: ?Native = if (signature.external) |external| .{
            .native_inputs = if (external.input) |input| input.names else null,
            .native_modules = @backingInt(external.module),
            .native_members = external.member,
            .native_exports = external.export_name,
            .native_allocators = external.allocator_argument,
            .native_io = external.io_argument,
            .native_process = external.process_argument,
            .native_tuples = external.expand_tuple,
            .native_fallible = external.fallible,
            .native_errors = external.errors,
            .native_concurrent = external.concurrent,
        } else null;

        Publication.publishBody(storage, &body, if (native) |*value| value else null);
    }
    pub fn publishBody(storage: *ir.FunctionStorage, body: anytype, native: OptionalNative) void {
        var bytes: [1024]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&bytes);
        const binding = generated.executeValue(scratch.allocator(), native) catch unreachable;

        storage.publishColumns(body, null);
        storage.publishColumns(binding, null);
    }
};
