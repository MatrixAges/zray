const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const NativeParsed = @import("../../../frontend/parse_expression.zig").Parsed;
const Expression = @import("../../expression.zig");
const Options = Expression.Options;
const Result = @import("../../analyze.zig").Result;
const generated = @import("generated_expression_analysis");
const borrow = @import("../../../ir/canonical/borrow.zig");
const diagnostic = @import("../../../frontend/diagnostic.zig");
const Input = std.meta.Child(generated.Input);
const Mode = @FieldType(Input, "mode");
const Output = std.meta.Child(generated.Output);
const body_publication = @import("../../publication/interface.zig");
const type_table = @import("../../type_table.zig");
const publication = @import("../../semantic/merging/commit.zig");

pub fn compile(allocator: std.mem.Allocator, parsed: anytype, options: Options, comptime linking: bool) std.mem.Allocator.Error!Result {
    return run(if (linking) .Linking else .Program, allocator, parsed, options);
}

pub fn analyze(allocator: std.mem.Allocator, parsed: NativeParsed, options: Options) std.mem.Allocator.Error!Expression.Result {
    return run(.Expression, allocator, parsed, options);
}

fn run(comptime mode: Mode, allocator: std.mem.Allocator, parsed: anytype, options: Options) std.mem.Allocator.Error!(if (mode == .Expression) Expression.Result else Result) {
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    var scratch = std.heap.ArenaAllocator.init(options.scratch_backing orelse allocator);

    defer scratch.deinit();

    var reporter: zx.Reporter = .{};

    const output = execute(mode, &scratch, arena.allocator(), parsed, options, &reporter) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;

        return .{ .arena = arena, .value = .{ .diagnostic = reporter.diagnostic.? } };
    };

    if (mode == .Expression) {
        const value = try publishExpression(arena.allocator(), output, options);

        return .{ .arena = arena, .value = .{ .expression = value } };
    }

    const value = try publishProgram(arena.allocator(), output, options, parsed.file_name);

    return .{ .arena = arena, .value = .{ .ir = value } };
}

fn execute(comptime mode: Mode, scratch: *std.heap.ArenaAllocator, allocator: std.mem.Allocator, parsed: anytype, options: Options, reporter: *zx.Reporter) zx.Error!generated.Output {
    const temporary = scratch.allocator();
    const bindings = options.binding_columns orelse try marshal(temporary, options.bindings);
    const rows = @import("../../semantic/resolving/host/aliases.zig").borrow(options.aliases);
    const Aliases = std.meta.Child(@FieldType(Input, "aliases"));

    const aliases: Aliases = if (options.alias_columns) |columns|
        .{ .rows = null, .row_count = 0, .names = columns.names, .ids = @ptrCast(columns.types) }

    else
        rows.view(Aliases);

    const types = zx.ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "type_base")), options.types);

    const source = if (@TypeOf(parsed) == NativeParsed)
        try @import("../../analyzer/host/native/root.zig").convertExpression(scratch.allocator(), parsed.expression)

    else
        .{ .syntax = borrow.pointer(@FieldType(Input, "syntax"), parsed.output), .native = @as(@FieldType(Input, "native"), null) };

    const ConstantTable = std.meta.Child(@typeInfo(@FieldType(Input, "constant_values")).optional.child);
    const constants = try @import("../../constants/input.zig").marshal(ConstantTable, scratch.allocator(), options.constants);

    const input = Input{
        .bytes = parsed.source,
        .syntax = source.syntax,
        .native = source.native,
        .type_base = &types,
        .constant_values = constants,
        .binding_names = bindings.names,
        .binding_types = @ptrCast(bindings.types),
        .aliases = &aliases,
        .unit_bindings = options.unit_bindings,
        .nonnull_bindings = options.nonnull_bindings,
        .expected = if (options.expected) |expected| @backingInt(expected) else null,
        .mode = mode,
        .scalar_count = std.enums.values(zx.ir.Scalar).len,
        .maximum_type_count = std.math.maxInt(u32),
    };

    const output = generated.execute(scratch, &input) catch |err| switch (err) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => return reporter.fail(.contract, .{ .start = 0, .end = 0 }, try std.fmt.allocPrint(allocator, "internal compiler error: generated expression analysis failed with {s}", .{@errorName(err)})),
    };

    if (output.diagnostic) |issue| return diagnostic.report(allocator, reporter, issue);

    return output;
}

fn marshal(allocator: std.mem.Allocator, bindings: anytype) std.mem.Allocator.Error!Expression.BindingColumns {
    const names = try allocator.alloc([]const u8, bindings.len);
    const types = try allocator.alloc(zx.ir.TypeId, bindings.len);

    for (bindings, names, types) |binding, *name, *type_id| {
        name.* = binding.name;
        type_id.* = binding.type_id;
    }

    return .{ .names = names, .types = types };
}

fn publishProgram(allocator: std.mem.Allocator, output: *const Output, options: Options, file_name: []const u8) std.mem.Allocator.Error!ir.Program {
    const body = try body_publication.body(allocator, output.body);

    return .{
        .file_name = try allocator.dupe(u8, file_name),
        .types = try extended(allocator, output, options),
        .native_modules = if (options.borrow_native_modules) options.native_modules else try @import("../../../modules/native_context.zig").copy(allocator, options.native_modules),
        .input_type = @fromBackingInt(output.input_type),
        .output_type = @fromBackingInt(output.output_type),
        .output_ownership = switch (output.output_ownership) {
            .Copy => .copy,
            .Borrowed => .borrowed,
            .Owned => .owned,
        },
        .symbols = body.symbols,
        .expressions = body.expressions,
        .body = body.control,
        .stores = body.stores,
    };
}

fn publishExpression(allocator: std.mem.Allocator, output: *const Output, options: Options) std.mem.Allocator.Error!@import("../../expression.zig").Expression {
    const types = try extended(allocator, output, options);
    const values = try body_publication.values(allocator, output.body);

    return .{
        .types = types,
        .symbols = values.symbols,
        .expressions = values.expressions,
        .value = @fromBackingInt(output.value),
    };
}

/// The table of `options` with the types the expression added: in the storage the caller lends, or in a copy.
fn extended(allocator: std.mem.Allocator, output: *const Output, options: Options) std.mem.Allocator.Error!ir.TypeTable {
    var types = if (options.type_storage) |storage| storage.* else if (options.borrow_types) try type_table.columns(allocator, options.types) else try type_table.storage(allocator, options.types);

    defer if (options.type_storage) |storage| {
        storage.* = types;
    };

    const backing = options.type_allocator orelse allocator;

    try publication.appendTypes(backing, &types, output.type_delta.*);

    return types.view();
}
