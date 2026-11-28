const std = @import("std");
const zx = @import("zx");
const frontend = @import("frontend");
const ir = zx.ir;
const Builder = @import("../builder.zig");
const Module = @import("../../module.zig");
const table = frontend.project.artifact.function_table;
const Nodes = frontend.ArtifactNodes;
const Range = @typeInfo(@typeInfo(@TypeOf(table.range)).@"fn".return_type.?).error_union.payload;
const Self = @This();

const Addition = struct {
    tail: ir.FunctionTable,
    range: Range,
    nodes: Nodes,
};

id: ir.FunctionId,
needs_initializers: bool,
addition: ?Addition = null,
pub fn prepare(builder: *const Builder, call: *const Module.Call, output: *Self) Builder.Error!void {
    const initializers = call.store_initializers;
    const prefix = builder.base_functions;

    if (call.function_id) |id| {
        const reuse = checkShared(builder, call, id);

        if (reuse == .Invalid) return error.InvalidModule;

        output.* = .{ .id = id, .needs_initializers = reuse == .CheckInitializers };

        return;
    }

    const extension = try table.extend(call.callee.functions, prefix, call.callee_suffix, null);
    const first = std.math.add(usize, prefix.count(), builder.functions.count()) catch return error.OutOfMemory;
    const count = std.math.cast(usize, extension.total) orelse return error.OutOfMemory;
    const range = try table.range(first, count, prefix.count(), builder.types.count(), builder.native_modules.count());

    output.* = .{
        .id = @fromBackingInt(range.root),
        .needs_initializers = initializers.len != 0,
        .addition = .{
            .tail = extension.tail,
            .range = range,
            .nodes = .{
                .allocator = builder.allocator,
                .types = .{ .identity = range.types },
                .functions = .{ .range = .{
                    .first = range.first,
                    .count = range.count,
                    .prefix = range.prefix,
                } },
                .native_modules = .{ .range = .{ .first = 0, .count = range.native_modules } },
            },
        },
    };
}

pub fn appendTail(self: *Self, builder: *Builder) Builder.Error!void {
    const addition = &self.addition.?;

    addition.nodes.appendFunctions(&builder.functions, addition.tail, builder.linking_scratch.allocator()) catch |err| return Builder.linkFailure(err);
}

pub fn linkInitializers(self: *const Self, builder: *Builder, call: *const Module.Call) Builder.Error!void {
    const range: Builder.InitializerRange = if (self.addition) |*addition| .{
        .first = addition.range.first,
        .count = addition.range.count,
        .prefix = addition.range.prefix,
    } else .{ .count = builder.base_functions.count() + builder.functions.count() };

    try builder.mergeInitializers(call.store_initializers, range);
}

pub fn appendEntry(self: *Self, builder: *Builder, call: *const Module.Call) Builder.Error!void {
    self.addition.?.nodes.appendProgram(&builder.functions, &call.callee, builder.linking_scratch.allocator()) catch |err| return Builder.linkFailure(err);
}

const generated_functions = @import("rx_options").generated_graph;
const rule = if (generated_functions) @import("generated_rx_program_check_function") else void;
const Reuse = if (generated_functions) rule.Output else enum { Invalid, Checked, CheckInitializers };

fn checkShared(builder: *const Builder, call: *const Module.Call, id: ir.FunctionId) Reuse {
    const actual = &builder.base_functions;
    const expected = &call.callee;
    const initializers = call.store_initializers;
    const verified = builder.checked_initializers;
    const row = @backingInt(id);
    const same_storage = initializers.ptr == verified.ptr;

    if (comptime !generated_functions) {
        if (call.callee_suffix != null or row >= actual.count() or !seedShared(&actual.at(row), expected)) return .Invalid;

        const checked = initializers.len == 0 or (same_storage and initializers.len <= verified.len);

        return if (checked) .Checked else .CheckInitializers;
    }

    const Input = std.meta.Child(rule.Input);
    const Headers = std.meta.Child(@FieldType(Input, "actual"));
    const Header = std.meta.Child(@FieldType(Input, "expected"));
    const Stores = @FieldType(Header, "stores");
    var scratch = std.heap.FixedBufferAllocator.init(&.{});

    const input: Input = .{
        .actual = &.{
            .files = actual.files,
            .input_types = actual.input_types,
            .output_types = actual.output_types,
            .ownership = std.mem.sliceAsBytes(actual.ownership),
            .store_modes = std.mem.sliceAsBytes(actual.store_modes),
            .stores = zx.columns.slice(@FieldType(Headers, "stores"), actual.stores),
        },
        .expected = &.{
            .file_name = expected.file_name,
            .input_type = @backingInt(expected.input_type),
            .output_type = @backingInt(expected.output_type),
            .ownership = @backingInt(expected.output_ownership),
            .store_mode = @backingInt(expected.store_mode),
            .stores = zx.columns.pointer(Stores, &expected.stores),
        },
        .index = row,
        .has_suffix = call.callee_suffix != null,
        .initializers = &.{ .count = initializers.len, .verified = verified.len, .same_storage = same_storage },
    };

    return zx.columns.invoke(rule.executeValue, scratch.allocator(), &input) catch .Invalid;
}

fn seedShared(actual: *const ir.Function, expected: *const ir.Program) bool {
    if (actual.input_type != expected.input_type or actual.output_type != expected.output_type or
        actual.output_ownership != expected.output_ownership or actual.store_mode != expected.store_mode or
        actual.stores.count() != expected.stores.count()) return false;

    if (!std.mem.eql(u8, actual.file_name, expected.file_name)) return false;

    for (0..actual.stores.count()) |index| {
        const left = actual.stores.at(index);
        const right = expected.stores.at(index);

        if (!std.mem.eql(u8, left.path, right.path) or left.type_id != right.type_id or
            left.readable != right.readable or left.writable != right.writable) return false;
    }

    return true;
}
