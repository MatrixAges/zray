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
