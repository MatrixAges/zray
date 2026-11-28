const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;

pub fn pendingType(comptime Pending: type) bool {
    return @hasField(std.meta.Child(Pending), "reserve_functions");
}

pub fn commit(storage: *ir.FunctionStorage, allocator: std.mem.Allocator, pending: anytype) std.mem.Allocator.Error!void {
    if (pending.reserve_functions) |count| {
        try storage.reserve(allocator, @intCast(count));
    }

    if (pending.function_body) |body| storage.publishBody(body);
}

pub fn publishLengths(target: *ir.FunctionStorage, count: u64) void {
    if (count == 0) return;

    var scratch = std.heap.FixedBufferAllocator.init(&.{});
    const generated = @import("generated_column_lengths_publish");
    const published = generated.executeIn(scratch.allocator(), &.{ .first = target.count(), .count = count }) catch unreachable;

    inline for (@typeInfo(ir.FunctionStorage).@"struct".field_names) |field| {
        const column = &@field(target, field);

        column.items = column.allocatedSlice()[0..@intCast(published)];
    }
}

pub fn borrowColumns(comptime Layout: type, source: anytype) Layout {
    var result: Layout = undefined;

    inline for (@typeInfo(Layout).@"struct".field_names) |name| {
        if (comptime std.mem.eql(u8, name, "zx_origin")) {
            @field(result, name) = null;
        } else {
            const Field = @FieldType(Layout, name);

            @field(result, name) = .{
                .items = zx.columns.slice(@FieldType(Field, "items"), @field(source, name)),
                .storage = .plain,
            };
        }
    }

    return result;
}

pub fn viewColumns(comptime Layout: type, source: anytype) Layout {
    var result: Layout = undefined;

    inline for (@typeInfo(Layout).@"struct".field_names) |name| {
        const column = @field(source, name);
        const entries = if (@typeInfo(@TypeOf(column)) == .pointer) column else column.items;

        @field(result, name) = zx.columns.slice(@FieldType(Layout, name), entries);
    }

    return result;
}

pub const Descriptors = struct {
    const Error = @import("../../../artifact.zig").Error;
    const materialize = @import("generated_artifact_external_record");

    pub fn function(value: anytype) ir.Function {
        return .{
            .file_name = value.file,
            .input_type = @fromBackingInt(value.ports.input),
            .output_type = @fromBackingInt(value.ports.output),
            .output_ownership = @fromBackingInt(@intCast(@backingInt(value.ownership))),
            .store_mode = @fromBackingInt(@intCast(@backingInt(value.store_mode))),
            .symbols = zx.columns.view(ir.SymbolTable, value.symbols),
            .expressions = zx.columns.view(ir.ExpressionTable, value.expressions),
            .contracts = zx.columns.view(ir.ContractTable, value.contracts),
            .body = control(value.root, value.control),
            .stores = if (value.store_table) |table| zx.columns.view(ir.StoreTable, table) else .{},
            .external = if (value.external) |native| .{
                .module = @fromBackingInt(value.ports.native_module.?),
                .input = if (native.parameters) |parameters| .{ .names = parameters } else null,
                .member = native.members,
                .export_name = native.export_name,
                .errors = native.errors,
                .allocator_argument = value.allocator_argument,
                .io_argument = value.io_argument,
                .process_argument = value.process_argument,
                .expand_tuple = value.expand_tuple,
                .fallible = value.fallible,
                .concurrent = value.concurrent,
            } else null,
        };
    }

    pub fn control(root: ?u32, table: anytype) ir.ControlBody {
        return if (table) |borrowed|
            .{ .control = zx.columns.pointer(*const ir.ControlTable, borrowed), .root = if (root) |id| @fromBackingInt(id) else null }

        else
            .{};
    }

    pub fn ownExternal(allocator: std.mem.Allocator, value: ir.External, module: ir.NativeModuleId) Error!ir.External {
        const input = borrowExternal(std.meta.Child(materialize.Input), value);

        const owned = zx.columns.invoke(materialize.executeValue, allocator, &input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
            else => return error.InvalidModule,
        };

        return applyExternal(value, module, owned);
    }

    pub fn borrowExternal(comptime Input: type, value: ir.External) Input {
        return .{
            .members = value.member,
            .errors = value.errors,
            .export_name = value.export_name,
            .parameters = if (value.input) |native| native.names else null,
        };
    }

    pub fn applyExternal(value: ir.External, module: ir.NativeModuleId, owned: anytype) ir.External {
        var result = value;
        result.module = module;
        result.member = owned.members;
        result.errors = owned.errors;
        result.export_name = owned.export_name;
        result.input = if (owned.parameters) |parameters| .{ .names = parameters } else null;

        return result;
    }
    pub fn emptyBody(comptime Body: type) Body {
        return .{
            .symbols = zx.columns.pointer(@FieldType(Body, "symbols"), &ir.FunctionStorage.empty_symbols),
            .expressions = zx.columns.pointer(@FieldType(Body, "expressions"), &ir.FunctionStorage.empty_expressions),
            .contracts = zx.columns.pointer(@FieldType(Body, "contracts"), &ir.FunctionStorage.empty_contracts),
            .control = zx.columns.pointer(@FieldType(Body, "control"), (ir.ControlBody{}).control),
            .stores = zx.columns.pointer(@FieldType(Body, "stores"), &ir.FunctionStorage.empty_stores),
        };
    }
};
