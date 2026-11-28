const std = @import("std");
const ir = @import("../../ir.zig");
const columns = @import("../../columns.zig");
const generated = @import("generated_function_table_publish");
const OptionalNative = @typeInfo(@TypeOf(generated.executeValue)).@"fn".param_types[1].?;
const Native = std.meta.Child(OptionalNative);
const Body = @import("../../ir/schema.zig").Columns.FunctionBodyRow;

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

    const native = if (signature.external) |external| Native{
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
        .zx_origin = null,
    } else null;

    publishBody(storage, &body, native);
}

pub fn publishBody(storage: *ir.FunctionStorage, body: anytype, native: OptionalNative) void {
    var scratch = std.heap.FixedBufferAllocator.init(&.{});
    const binding = generated.executeValue(scratch.allocator(), native) catch unreachable;

    storage.publishColumns(body, null);
    storage.publishColumns(&binding, null);
}
