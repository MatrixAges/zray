const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Error = @import("../artifact.zig").Error;
const Self = @This();
const own = zx.columns.own;
const generated = @import("parser_options").generated_parser;

pub const TypeMap = union(enum) {
    mapped: []const ir.TypeId,
    identity: u32,
    pub fn include(self: TypeMap, id: ir.TypeId) Error!ir.TypeId {
        return switch (self) {
            .mapped => |mapping| if (@backingInt(id) < mapping.len) mapping[@backingInt(id)] else error.InvalidModule,
            .identity => |count| if (@backingInt(id) < count) id else error.InvalidModule,
        };
    }
};

const mapping_rule = @import("generated_artifact_node_mapping");
const MappingInput = std.meta.Child(mapping_rule.Input);

pub fn typeMapping(comptime Target: type, value: TypeMap) Target {
    const input: MappingInput = .{
        .dense = if (value == .mapped) @as([]const u32, @ptrCast(value.mapped)) else null,
        .sparse = null,
        .first = 0,
        .prefix = 0,
        .count = if (value == .identity) value.identity else 0,
    };

    return bindMapping(Target, &input);
}

pub fn idMapping(comptime Target: type, value: anytype) Target {
    const range: @FieldType(@TypeOf(value), "range") = if (value == .range) value.range else .{ .first = 0, .prefix = 0, .count = 0 };

    const input: MappingInput = .{
        .dense = null,
        .sparse = if (value == .indexed) @as([]const ?u32, @ptrCast(value.indexed)) else null,
        .first = range.first,
        .prefix = range.prefix,
        .count = range.count,
    };

    return bindMapping(Target, &input);
}

fn bindMapping(comptime Target: type, input: *const MappingInput) Target {
    const Output = std.meta.Child(mapping_rule.Output);
    var buffer: [@sizeOf(Output)]u8 align(@alignOf(Output)) = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);
    const selected = zx.columns.invoke(mapping_rule.executeValue, scratch.allocator(), input) catch unreachable;

    return zx.columns.view(Target, selected);
}

allocator: std.mem.Allocator,
types: TypeMap,
functions: IdMap(ir.FunctionId),
native_modules: IdMap(ir.NativeModuleId),
pub fn constants(self: *Self, values: []const ir.Constant) Error![]const ir.Constant {
    if (values.len == 0) return &.{};

    const result = try self.allocator.alloc(ir.Constant, values.len);

    for (values, result) |value, *owned| {
        owned.* = try @import("../../analysis/constants/input.zig").copy(self.allocator, value);
        owned.type_id = try self.types.include(value.type_id);
    }

    return result;
}

pub fn functionId(self: *Self, id: ir.FunctionId) Error!ir.FunctionId {
    return self.functions.get(id);
}

pub fn appendFunctions(self: *Self, storage: *ir.FunctionStorage, table: ir.FunctionTable, _: std.mem.Allocator) Error!void {
    const count = table.count();

    if (count == 0) return;

    if (comptime generated) {
        try @import("../link/source/workflow/host.zig").append(self, storage, table, null, null);
    } else {
        for (0..count) |row| try storage.append(self.allocator, try self.function(table.at(row)));
    }
}

pub fn appendProgram(self: *Self, storage: *ir.FunctionStorage, program: *const ir.Program, _: std.mem.Allocator) Error!void {
    if (comptime generated) return @import("../link/source/workflow/host.zig").append(self, storage, program, null, null);
    try storage.append(self.allocator, try self.function(@import("../function_body.zig").value(program.*)));
}

pub fn function(self: *Self, value: ir.Function) Error!ir.Function {
    var result = value;
    result.file_name = try self.allocator.dupe(u8, value.file_name);
    result.input_type = try self.types.include(value.input_type);
    result.output_type = try self.types.include(value.output_type);
    result.symbols = try self.symbolsSeed(value.symbols);
    result.expressions = try self.expressionsSeed(value.expressions);
    result.body = try self.bodySeed(value.body);
    result.stores = try self.stores(value.stores);
    result.contracts = try self.contractsSeed(value.contracts);
    result.external = if (value.external) |entry| try self.external(entry) else null;

    return result;
}

fn stores(self: *Self, values: ir.StoreTable) Error!ir.StoreTable {
    if (!values.validStructure()) return error.InvalidModule;

    var storage: ir.StoreStorage = .{};

    errdefer storage.deinit(self.allocator);

    for (0..values.count()) |index| {
        var item = values.at(index);

        item.path = try self.allocator.dupe(u8, item.path);
        item.handle = try self.allocator.dupe(u8, item.handle);
        item.type_id = try self.types.include(item.type_id);

        try storage.append(self.allocator, item);
    }

    return storage.finish(self.allocator);
}

fn symbolsSeed(self: *Self, values: ir.SymbolTable) Error!ir.SymbolTable {
    if (!values.validStructure()) return error.InvalidModule;

    var storage: ir.SymbolStorage = .{};

    errdefer storage.deinit(self.allocator);

    for (0..values.count()) |index| {
        var item = values.at(index);

        item.name = try self.allocator.dupe(u8, item.name);
        item.type_id = try self.types.include(item.type_id);

        try storage.append(self.allocator, item);
    }

    return storage.finish(self.allocator);
}

fn expressionsSeed(self: *Self, values: ir.ExpressionTable) Error!ir.ExpressionTable {
    @setEvalBranchQuota(100_000);

    if (!values.validStructure()) return error.InvalidModule;

    var result: ir.ExpressionTable = .{};

    inline for (@typeInfo(ir.ExpressionTable).@"struct".field_names) |name| {
        const source = @field(values, name);
        const owned = try self.allocator.dupe(@typeInfo(@TypeOf(source)).pointer.child, source);

        if (comptime std.mem.eql(u8, name, "types")) {
            for (owned) |*id| id.* = @backingInt(try self.types.include(@fromBackingInt(id.*)));
        } else if (comptime std.mem.eql(u8, name, "call_functions")) {
            for (owned) |*id| id.* = @backingInt(try self.functionId(@fromBackingInt(id.*)));
        } else if (comptime std.mem.eql(u8, name, "strings")) {
            for (owned) |*text| text.* = try self.allocator.dupe(u8, text.*);
        }

        @field(result, name) = owned;
    }

    return result;
}

fn contractsSeed(self: *Self, values: ir.ContractTable) Error!ir.ContractTable {
    if (!values.validStructure()) return error.InvalidModule;
    if (values.count() == 0) return .{};

    const owned_symbols = try self.allocator.alloc(*const ir.SymbolTable, values.count());
    const owned_expressions = try self.allocator.alloc(*const ir.ExpressionTable, values.count());

    for (values.symbols, values.expressions, owned_symbols, owned_expressions) |source_symbols, source_expressions, *symbols_slot, *expressions_slot| {
        const symbol_table = try self.allocator.create(ir.SymbolTable);
        const expression_table = try self.allocator.create(ir.ExpressionTable);
        symbol_table.* = try self.symbolsSeed(source_symbols.*);
        expression_table.* = try self.expressionsSeed(source_expressions.*);
        symbols_slot.* = symbol_table;
        expressions_slot.* = expression_table;
    }

    return own(self.allocator, values, .{ .symbols = owned_symbols, .expressions = owned_expressions });
}

fn bodySeed(self: *Self, value: ir.ControlBody) Error!ir.ControlBody {
    if (!try value.validStructure(self.allocator)) return error.InvalidModule;
    if (value.root == null) return .{};

    const table = try self.allocator.create(ir.ControlTable);

    table.* = try own(self.allocator, value.control.*, .{});

    return .{ .control = table, .root = value.root };
}

pub fn external(self: *Self, value: ir.External) Error!ir.External {
    return self.externalMapped(value, try self.native_modules.get(value.module));
}

pub fn externalMapped(self: *Self, value: ir.External, module: ir.NativeModuleId) Error!ir.External {
    var result = value;
    result.module = module;
    result.member = try self.strings(value.member);
    result.errors = if (value.errors) |errors| try self.strings(errors) else null;
    result.export_name = if (value.export_name) |name| try self.allocator.dupe(u8, name) else null;
    result.input = if (value.input) |input| try self.nativeType(input) else null;

    return result;
}

fn nativeType(self: *Self, value: ir.NativeType) Error!ir.NativeType {
    const names = try self.allocator.alloc(?[]const u8, value.names.len);

    for (value.names, names) |name, *owned| owned.* = if (name) |text| try self.allocator.dupe(u8, text) else null;

    return .{ .names = names };
}

pub fn strings(self: *Self, values: []const []const u8) Error![]const []const u8 {
    const result = try self.allocator.alloc([]const u8, values.len);

    for (values, result) |value, *owned| owned.* = try self.allocator.dupe(u8, value);

    return result;
}

fn IdMap(comptime Id: type) type {
    return union(enum) {
        indexed: []const ?Id,
        range: struct { first: u32, count: u32, prefix: u32 = 0 },
        pub fn get(self: @This(), id: Id) Error!Id {
            const index = @backingInt(id);

            return switch (self) {
                .indexed => |values| if (index < values.len) values[index] orelse error.InvalidModule else error.InvalidModule,
                .range => |values| if (index >= values.count)
                    error.InvalidModule
                else if (index < values.prefix)
                    id
                else
                    @fromBackingInt(values.first + (index - values.prefix)),
            };
        }
    };
}
