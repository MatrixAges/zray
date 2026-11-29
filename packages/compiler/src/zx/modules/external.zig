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
    var scratch = std.heap.ArenaAllocator.init(allocator);

    defer scratch.deinit();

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

    const output = generated.executeIn(scratch.allocator(), &request) catch |err| switch (err) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
        else => return project.reporter.fail(.contract, span, try std.fmt.allocPrint(allocator, "internal compiler error: generated external delivery failed with {s}", .{@errorName(err)})),
    };

    if (output.diagnostic.message.len != 0) {
        const message = try allocator.dupe(u8, output.diagnostic.message);

        if (output.publication) |plan| types.commit(plan) catch |err| {
            allocator.free(message);

            return err;
        };

        return project.reporter.fail(
            std.meta.stringToEnum(@FieldType(zx.Diagnostic, "code"), output.diagnostic.code) orelse unreachable,
            .{ .start = @intCast(output.diagnostic.start), .end = @intCast(output.diagnostic.end) },
            message,
        );
    }

    var owned = output.prepared.?.*;

    owned.files = try allocator.dupe(u8, owned.files);

    errdefer allocator.free(owned.files);

    const external = descriptors.ownExternal(allocator, .{
        .module = module,
        .member = owned.native_members,
        .export_name = owned.native_exports,
        .errors = owned.native_errors,
    }, module) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return project.reporter.fail(.contract, span, "internal compiler error: invalid external signature publication"),
    };

    owned.native_members = external.member;
    owned.native_exports = external.export_name;
    owned.native_errors = external.errors;

    inline for (@typeInfo(@TypeOf(empty)).@"struct".field_names) |field| {
        @field(owned, field) = zx.columns.pointer(@FieldType(@TypeOf(owned), field), @field(empty, field));
    }

    try project.functions.reserve(allocator, 1);
    if (output.publication) |plan| try types.commit(plan);

    project.functions.publishColumns(&owned, null);

    return .{
        .name = "",
        .id = @fromBackingInt(@as(u32, @intCast(id))),
        .input_type = @fromBackingInt(owned.input_types),
        .output_type = @fromBackingInt(owned.output_types),
    };
}
