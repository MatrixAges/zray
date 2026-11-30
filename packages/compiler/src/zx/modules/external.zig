const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const External = @import("interface.zig").External;

pub fn deliver(project: *@import("project.zig").Project, entry: *const External, module: ir.NativeModuleId, span: zx.Span) zx.Error!@import("function_import.zig") {
    const generated = @import("generated_external_interface_delivery");
    const TypeTail = @import("../analysis/semantic/merging/publication/view.zig");
    const Input = std.meta.Child(generated.Input);
    const Analysis = std.meta.Child(@FieldType(Input, "analysis"));
    const Origins = @import("nominal_origins.zig");
    const descriptors = @import("artifact.zig").FunctionPublication.Descriptors;
    const empty = descriptors.emptyBody(std.meta.Child(@FieldType(Input, "empty")));
    const allocator = project.allocator;
    const offsets = TypeTail.offsets(&project.types);
    const options: TypeTail.Options = .{ .allocator = allocator, .payload = allocator, .types = &project.types, .origins = &project.nominal_origins.items, .offsets = &offsets };

    var types: TypeTail = undefined;

    types.init(options);

    const id = project.functions.count();
    const implementation = entry.implementation;

    const request: Input = .{
        .analysis = &.{
            .bytes = entry.signature,
            .type_base = &ir.TypeTable.borrow(std.meta.Child(@FieldType(Analysis, "type_base")), project.types.view()),
            .nominal_base = &Origins.Table.borrow(std.meta.Child(@FieldType(Analysis, "nominal_base")), project.nominal_origins.items.view()),
            .span = &.{ .start = span.start, .end = span.end },
            .member = implementation.member,
        },
        .identity = entry.identity,
        .types = zx.columns.pointer(@FieldType(Input, "types"), @as(*const TypeTail.Target, &types.target)),
        .empty = &empty,
        .implementation = &.{
            .specifier = entry.specifier,
            .module = @backingInt(module),
            .member = implementation.member,
            .export_name = entry.export_name,
            .allocator_argument = implementation.allocator_argument,
            .io_argument = implementation.io_argument,
            .process_argument = implementation.process_argument,
            .expand_tuple = implementation.expand_tuple,
            .fallible = implementation.fallible,
            .errors = implementation.errors,
            .concurrent = implementation.concurrent,
        },
    };

    const output = generated.executeIn(allocator, &request) catch |err| switch (err) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
        else => return project.reporter.fail(.contract, span, try std.fmt.allocPrint(allocator, "internal compiler error: generated external delivery failed with {s}", .{@errorName(err)})),
    };

    if (output.diagnostic.message.len != 0) {
        if (output.publication) |plan| try types.commit(plan);

        return project.reporter.fail(
            std.meta.stringToEnum(@FieldType(zx.Diagnostic, "code"), output.diagnostic.code) orelse unreachable,
            .{ .start = @intCast(output.diagnostic.start), .end = @intCast(output.diagnostic.end) },
            output.diagnostic.message,
        );
    }

    const owned = output.prepared.?;

    try project.functions.reserve(allocator, 1);
    if (output.publication) |plan| try types.commit(plan);

    project.functions.publishColumns(owned, null);

    return .{
        .name = "",
        .id = @fromBackingInt(@as(u32, @intCast(id))),
        .input_type = @fromBackingInt(owned.input_types),
        .output_type = @fromBackingInt(owned.output_types),
    };
}
