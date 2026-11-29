const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const External = @import("interface.zig").External;
const Types = @import("../analysis/types.zig");

pub const Result = struct { types: ir.TypeTable, function: ir.Function };

pub fn load(allocator: std.mem.Allocator, entry: External, module: ir.NativeModuleId, span: zx.Span, existing: *ir.TypeStorage, shared: Types.Shared, reporter: *zx.Reporter) zx.Error!Result {
    const signature = try Signature.resolve(allocator, entry, span, existing, shared, reporter);
    const input_type = signature.input_type;
    const output_type = signature.output_type;
    const implementation = entry.implementation;

    if (implementation.expand_tuple and signature.types.at(@backingInt(input_type)) != .tuple) return reporter.fail(.module, span, "positional external signatures require tuple Input");

    const errors = if (implementation.errors) |names| blk: {
        if (!implementation.fallible) return reporter.fail(.module, span, "native error sets require a fallible implementation");

        const owned = try allocator.alloc([]const u8, names.len);

        for (names, 0..) |name, index| {
            if (!@import("lint").checkName(name, .type_decl)) return reporter.fail(.naming, span, "error names must use PascalCase");

            for (names[0..index]) |previous| {
                if (std.mem.eql(u8, previous, name)) return reporter.fail(.name, span, "duplicate native error name");
            }

            owned[index] = try allocator.dupe(u8, name);
        }

        break :blk owned;
    } else null;

    var members: std.ArrayList([]const u8) = .empty;
    var parts = std.mem.splitScalar(u8, implementation.member, '.');

    while (parts.next()) |part| {
        if (part.len == 0 or std.mem.indexOfScalar(u8, part, 0) != null or !std.unicode.utf8ValidateSlice(part)) return reporter.fail(.module, span, "native member paths require nonempty UTF-8 names");
        try members.append(allocator, try allocator.dupe(u8, part));
    }

    return .{ .types = signature.types, .function = .{
        .file_name = try allocator.dupe(u8, entry.specifier),
        .input_type = input_type,
        .output_type = output_type,
        .symbols = .{},
        .expressions = .{},
        .body = .{},
        .external = .{
            .module = module,
            .member = members.items,
            .export_name = if (entry.export_name) |name| try allocator.dupe(u8, name) else null,
            .allocator_argument = implementation.allocator_argument,
            .io_argument = implementation.io_argument,
            .process_argument = implementation.process_argument,
            .expand_tuple = implementation.expand_tuple,
            .fallible = implementation.fallible,
            .errors = errors,
            .concurrent = implementation.concurrent,
        },
    } };
}

pub fn deliver(project: *@import("project.zig").Project, entry: *const External, module: ir.NativeModuleId, span: zx.Span) zx.Error!@import("function_import.zig") {
    const generated = @import("generated_external_interface_delivery");
    const TypeTail = @import("../analysis/semantic/merging/publication/view.zig");
    const Input = std.meta.Child(generated.Input);
    const Analysis = std.meta.Child(@FieldType(Input, "analysis"));
    const Origins = @import("nominal_origins.zig");
    const descriptors = @import("artifact.zig").FunctionPublication.Descriptors;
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

    const prepared = output.prepared.?;
    const external = prepared.function.external.?;
    const file_name = try allocator.dupe(u8, prepared.function.file);

    errdefer allocator.free(file_name);

    const owned_external = descriptors.ownExternal(allocator, .{
        .module = module,
        .member = external.members,
        .export_name = external.export_name,
        .allocator_argument = prepared.flags.allocator_argument,
        .io_argument = prepared.flags.io_argument,
        .process_argument = prepared.flags.process_argument,
        .expand_tuple = prepared.flags.expand_tuple,
        .fallible = prepared.flags.fallible,
        .errors = external.errors,
        .concurrent = prepared.flags.concurrent,
    }, module) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return project.reporter.fail(.contract, span, "internal compiler error: invalid external signature publication"),
    };

    try project.functions.reserve(allocator, 1);
    if (output.publication) |plan| try types.commit(plan);

    project.functions.appendSignatureAssumeCapacity(.{
        .file_name = file_name,
        .input_type = @fromBackingInt(prepared.function.ports.input),
        .output_type = @fromBackingInt(prepared.function.ports.output),
        .output_ownership = .borrowed,
        .external = owned_external,
    });

    return .{
        .name = "",
        .id = @fromBackingInt(@as(u32, @intCast(id))),
        .input_type = @fromBackingInt(output.input_type),
        .output_type = @fromBackingInt(output.output_type),
    };
}

const Signature = struct {
    const resolution = @import("../analysis/types/resolve.zig");
    const Ports = struct { types: zx.ir.TypeTable, input_type: zx.ir.TypeId, output_type: zx.ir.TypeId };

    fn resolve(allocator: std.mem.Allocator, entry: External, span: zx.Span, existing: *zx.ir.TypeStorage, shared: Types.Shared, reporter: *zx.Reporter) zx.Error!Ports {
        if (@import("parser_options").generated_parser) {
            var scratch = std.heap.ArenaAllocator.init(allocator);

            defer scratch.deinit();

            const output = @import("generated_parser").execute(&scratch, &.{
                .source = entry.signature,
                .omit_tokens = true,
                .omit_comments = true,
            }) catch |err| switch (err) {
                error.OutOfMemory, error.Overflow => return error.OutOfMemory,
                else => return invalid(reporter, span),
            };

            if (output.diagnostic != null or output.body != null or output.imports.len != 0 or output.constants.len != 0) return invalid(reporter, span);

            const View = @import("type_views").Indexed(@TypeOf(output));

            const view = View{
                .source = entry.signature,
                .storage = output,
            };

            return analyze(allocator, view, span, existing, shared, reporter);
        }

        var parsed = try @import("../frontend/parse.zig").parse(allocator, entry.signature, entry.specifier);

        defer parsed.deinit();

        if (parsed.value == .diagnostic or parsed.value.parsed.ast.body != null or parsed.value.parsed.ast.imports.len != 0 or parsed.value.parsed.ast.constants.len != 0) return invalid(reporter, span);

        const view = @import("type_views").Native{ .items = parsed.value.parsed.ast.declarations };

        return analyze(allocator, view, span, existing, shared, reporter);
    }
    fn analyze(allocator: std.mem.Allocator, view: anytype, span: zx.Span, existing: *zx.ir.TypeStorage, shared: Types.Shared, reporter: *zx.Reporter) zx.Error!Ports {
        var types = Types{ .allocator = allocator, .reporter = reporter, .declarations = &.{}, .shared = shared };
        types.items = existing.*;
        existing.* = .{};
        defer existing.* = types.items;

        try resolution.initialize(&types, view);

        const input_type = try resolution.named(&types, view, .{ .text = "Input", .span = span });
        const output_type = try resolution.named(&types, view, .{ .text = "Output", .span = span });

        return .{ .types = types.items.view(), .input_type = input_type, .output_type = output_type };
    }
    fn invalid(reporter: *zx.Reporter, span: zx.Span) zx.Error {
        return reporter.fail(.module, span, "a reviewed external signature must be a self-contained pure type module");
    }
};
