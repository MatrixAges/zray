const std = @import("std");
const ir = @import("zx").ir;
const projection = @import("function.zig").Projection;
const Initializer = @import("../../modules/project.zig").SourceStoreInitializer;
const empty_contracts: ir.ContractTable = .{};

pub fn matches(left: *const ir.Function, right: *const ir.Function, left_version: u32, right_version: u32, mapping: ?[]const ir.TypeId) bool {
    const seed = SeedComparison;

    if (left_version != right_version) return false;

    return if (mapping) |map| seed.source(left, right, map) else seed.linked(left, right);
}

pub fn source(table: *const ir.FunctionTable, row: u32, initial: Initializer.Borrowed, mapping: []const u32) bool {
    const program = initial.program;
    const entry = @import("generated_library_initializer_compare");
    const Input = std.meta.Child(entry.Input);
    const Pair = std.meta.Child(@FieldType(Input, "header"));
    const Header = std.meta.Child(@FieldType(Pair, "left"));
    const Native = std.meta.Child(@typeInfo(@FieldType(Header, "native")).optional.child);
    const Types = std.meta.Child(@FieldType(Input, "types"));
    const Ids = std.meta.Child(@FieldType(Types, "symbols"));
    const Columns = std.meta.Child(@FieldType(Input, "columns"));
    const left_native = if (ir.SignatureTable.readExternal(table, row)) |value| native(Native, value) else null;

    const left_header: Header = .{
        .version = initial.schema_version,
        .name = table.files[row],
        .transaction = table.store_modes[row] == .transaction,
        .ownership = @fromBackingInt(@backingInt(table.ownership[row])),
        .input_type = table.input_types[row],
        .output_type = table.output_types[row],
        .root = table.roots[row],
        .native = if (left_native != null) &left_native.? else null,
    };

    const right_header: Header = .{
        .version = initial.schema_version,
        .name = initial.identity,
        .transaction = true,
        .ownership = switch (program.output_ownership) {
            .copy => .Copy,
            .borrowed => .Borrowed,
            .owned => .Owned,
        },
        .input_type = @backingInt(program.input_type),
        .output_type = @backingInt(program.output_type),
        .root = if (program.body.root) |root| @backingInt(root) else null,
        .native = null,
    };

    const headers: Pair = .{ .left = &left_header, .right = &right_header, .mapping = mapping };
    const symbols = ids(Ids, table.symbols[row].types, program.symbols.types);
    const expressions = ids(Ids, table.expressions[row].types, program.expressions.types);
    const types: Types = .{ .symbols = &symbols, .expressions = &expressions, .mapping = mapping };
    const right_control = if (program.body.root == null) &ir.ControlTable{} else program.body.control;
    var left_columns: projection.Function = undefined;
    var right_columns: projection.Function = undefined;

    left_columns.borrow(.{ table.stores[row], table.symbols[row], table.expressions[row], table.control[row], table.contracts[row] });

    right_columns.borrow(.{ &ir.FunctionStorage.empty_stores, &program.symbols, &program.expressions, right_control, &empty_contracts });

    const input_left = left_columns.view(std.meta.Child(@FieldType(Columns, "left")));
    const input_right = right_columns.view(std.meta.Child(@FieldType(Columns, "right")));
    const columns: Columns = .{ .left = &input_left, .right = &input_right, .masks = &projection.Function.masks };
    const Contracts = std.meta.Child(@typeInfo(@FieldType(Input, "contracts")).optional.child);
    var contract_view: projection.ContractView(Contracts) = undefined;
    const nested = table.contracts[row].count() != 0;

    if (nested) contract_view.init(table.contracts[row], &empty_contracts);

    const input: Input = .{
        .header = &headers,
        .types = &types,
        .columns = &columns,
        .contracts = if (nested) &contract_view.input else null,
    };

    var fixed = std.heap.FixedBufferAllocator.init(&.{});

    return entry.executeIn(fixed.allocator(), &input) catch unreachable;
}

fn native(comptime Target: type, value: ir.External) Target {
    return .{
        .module_id = @backingInt(value.module),
        .member = value.member,
        .export_name = value.export_name,
        .allocator = value.allocator_argument,
        .io = value.io_argument,
        .process = value.process_argument,
        .tuple = value.expand_tuple,
        .fallible = value.fallible,
        .concurrent = value.concurrent,
        .input = if (value.input) |input| input.names else null,
        .errors = value.errors,
    };
}

fn ids(comptime Target: type, left: []const u32, right: []const u32) Target {
    return .{ .left = left, .right = right, .left_bytes = std.mem.sliceAsBytes(left), .right_bytes = std.mem.sliceAsBytes(right) };
}

const SeedComparison = struct {
    pub fn linked(left: *const ir.Function, right: *const ir.Function) bool {
        return equal(left, right);
    }
    pub fn source(left: *const ir.Function, right: *const ir.Function, mapping: []const ir.TypeId) bool {
        if (left.input_type != mapping[@backingInt(right.input_type)] or
            left.output_type != mapping[@backingInt(right.output_type)])

            return false;

        if (!mapped(left.symbols.types, right.symbols.types, mapping) or
            !mapped(left.expressions.types, right.expressions.types, mapping))

            return false;

        const body = if (right.body.root == null) ir.ControlBody{} else right.body;

        return equal(left.file_name, right.file_name) and
            left.store_mode == right.store_mode and
            left.output_ownership == right.output_ownership and

            equal(left.external, right.external) and
            equal(&left.stores, &right.stores) and
            equal(&left.contracts, &right.contracts) and
            equal(&left.body, &body) and
            equalFields(ir.SymbolTable, &left.symbols, &right.symbols, "types") and
            equalFields(ir.ExpressionTable, &left.expressions, &right.expressions, "types");
    }
    fn mapped(left: []const u32, right: []const u32, mapping: []const ir.TypeId) bool {
        if (left.len != right.len) return false;

        for (left, right) |actual, id| {
            if (actual != @backingInt(mapping[id])) return false;
        }

        return true;
    }
    fn equalFields(comptime T: type, left: *const T, right: *const T, comptime omitted: ?[]const u8) bool {
        if (std.meta.hasFn(T, "jsonStringify")) @compileError("Custom encodings need explicit equality");

        inline for (@typeInfo(T).@"struct".field_names) |name| {
            if (comptime omitted == null or !std.mem.eql(u8, omitted.?, name)) {
                if (!equal(@field(left, name), @field(right, name))) return false;
            }
        }

        return true;
    }

    fn equal(left: anytype, right: @TypeOf(left)) bool {
        @setEvalBranchQuota(100_000);

        const T = @TypeOf(left);

        return switch (@typeInfo(T)) {
            .bool, .int, .@"enum" => left == right,
            // IR validation establishes finite literals. Keep the sign of zero, as JSON does.
            .float => @as(@Int(.unsigned, @bitSizeOf(T)), @bitCast(left)) == @as(@Int(.unsigned, @bitSizeOf(T)), @bitCast(right)),
            .@"struct" => equalFields(T, &left, &right, null),
            .optional => if (left) |value| if (right) |other| equal(value, other) else false else right == null,
            .pointer => |pointer| switch (pointer.size) {
                .one => left == right or switch (@typeInfo(pointer.child)) {
                    .@"struct" => equalFields(pointer.child, left, right, null),
                    else => equal(left.*, right.*),
                },
                .slice => sameSlice(pointer.child, left, right),
                else => @compileError("Unsupported function field pointer"),
            },
            else => @compileError("Unsupported function field type"),
        };
    }

    fn sameSlice(comptime T: type, left: []const T, right: []const T) bool {
        if (left.len != right.len) return false;
        if (left.ptr == right.ptr) return true;
        if (@typeInfo(T) == .int) return std.mem.eql(T, left, right);

        for (left, right) |a, b| {
            if (!equal(a, b)) return false;
        }

        return true;
    }
};
