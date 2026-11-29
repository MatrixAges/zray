const std = @import("std");
const Shape = @import("../../program.zig").Flow;
const Plan = @import("writer.zig").Plan;
const Counts = Plan.Counts;
const Error = @import("../../program.zig").Builder.Error;
const Exit = enum(u32) { Continue, Return, Unreachable };

pub fn plan(shape: *const Shape, rows: []Plan.Row, blocks: Plan.Blocks, capture_count: usize, void_output: bool) Error!Plan {
    for (rows, shape.units.items(.first), shape.units.items(.count)) |*row, first, count| {
        row.* = try summarize(shape, rows, first, count);
    }

    const exit: Exit = @fromBackingInt(@intCast(rows[rows.len - 1].tag));

    if (exit == .Unreachable) return error.UnreachableFlow;
    if (exit == .Continue and !void_output) return error.IncompleteFlow;

    var size: Counts = .{};
    var block_index: u32 = 0;
    var inline_start: ?usize = null;
    const kinds = shape.units.items(.block);

    for (rows, kinds, 0..) |*row, block, unit| {
        if (block) {
            const next = try size.plus(row.first);

            if (inline_start) |start| {
                rows[start].tag = @intCast(unit);
                inline_start = null;
            }

            blocks.firsts[block_index] = std.math.cast(u32, size.statements()) orelse return error.OutOfMemory;
            blocks.counts[block_index] = std.math.cast(u32, row.first.statements()) orelse return error.OutOfMemory;
            row.* = .{ .first = size, .tag = block_index };
            size = next;
            block_index += 1;
        } else if (inline_start == null) inline_start = unit;
    }

    size = try size.plus(.{
        .constants = std.math.cast(u32, capture_count) orelse return error.OutOfMemory,
        .results = @intFromBool(exit == .Continue),
    });

    if (size.statements() > std.math.maxInt(u32)) return error.OutOfMemory;

    const last = block_index - 1;

    blocks.counts[last] = @intCast(size.statements() - blocks.firsts[last]);

    return .{ .rows = rows, .blocks = kinds, .size = size, .implicit_return = exit == .Continue };
}

fn summarize(shape: *const Shape, rows: []const Plan.Row, first: u32, count: u32) Error!Plan.Row {
    var exit: Exit = .Continue;
    var size: Counts = .{};

    for (first..@as(usize, first) + count) |index| {
        if (exit != .Continue) {
            exit = .Unreachable;

            break;
        }

        const step = shape.steps.get(index);
        var publication = step.output;

        switch (step.kind) {
            .Call => {
                const call = shape.calls.get(step.first);

                size = try size.plus(.{ .constants = call.getters });
                publication = if (call.publishes) .Constant else .Evaluate;
            },
            .Parallel => {
                size = try size.plus(.{ .parallels = 1, .invocations = step.count });

                for (shape.calls.items(.getters)[step.first..][0..step.count]) |getters| {
                    size = try size.plus(.{ .constants = getters });
                }
            },
            .Return => {
                size = try size.plus(.{ .results = 1 });
                exit = .Return;
            },
            .Task => {
                const child = rows[step.first];
                const end: Exit = @fromBackingInt(@intCast(child.tag));

                size = try size.plus(child.first);

                if (step.output == .None or end == .Unreachable) exit = end;
            },
            .Selection => {
                size = try size.plus(.{ .selections = 1, .cases = step.count });
                exit = if (step.exhaustive) .Return else .Continue;

                for (shape.cases.items(.body)[step.first..][0..step.count]) |id| {
                    const end: Exit = @fromBackingInt(@intCast(rows[id].tag));

                    if (end == .Unreachable) {
                        exit = end;

                        break;
                    }

                    if (end == .Continue) exit = end;
                }
            },
        }

        size = try size.plus(.{
            .evaluations = @intFromBool(publication == .Evaluate),
            .constants = @intFromBool(publication == .Constant),
        });
    }

    return .{ .first = size, .tag = @backingInt(exit) };
}

const Writer = @import("writer.zig");
const Builder = @import("../../program.zig").Builder;
const ir = zx.ir;
const zx = @import("zx");
const Binding = @import("frontend").expressions.Binding;
const CaptureLayout = @import("../../flow_compile.zig").Captures.Layout;
const CaptureParameters = @import("../capture/source.zig").Parameters;

pub fn bindCaptures(builder: *Builder, writer: *Writer, cursor: *Writer.Cursor, input_type: ir.TypeId, captures: CaptureParameters, span: zx.Span) std.mem.Allocator.Error!void {
    const reference = try captureInput(builder, input_type, span);

    for (captures.positions, captures.types, 0..) |position, type_id, index| {
        const capture: Binding = .{ .name = captures.names[position], .type_id = type_id };
        const symbol = try captureBinding(builder, writer, cursor, reference, capture, @intCast(index), span);

        try builder.bindings.append(builder.allocator, symbol);
    }
}

pub fn captureArgument(allocator: std.mem.Allocator, owner: []const u8, types: ir.TypeTable, environment_type: ir.TypeId, input_type: ir.TypeId, symbol_names: []const []const u8, layout: CaptureLayout, span: zx.Span) std.mem.Allocator.Error!ir.Program {
    var builder = Builder{ .allocator = allocator, .types = types, .native_modules = .{} };
    const count = std.math.cast(u32, layout.parameter_types.len) orelse return error.OutOfMemory;
    const size = Counts{ .constants = count, .results = 1 };

    if (size.statements() > std.math.maxInt(u32)) return error.OutOfMemory;

    var writer = try Writer.init(allocator, 1);
    var cursor = Writer.Cursor.init(.{});

    errdefer writer.columns.deinit(allocator);

    try writer.reserve(allocator, size);

    writer.columns.block_first.items[0] = 0;
    writer.columns.block_count.items[0] = @intCast(size.statements());

    const environment = try captureInput(&builder, environment_type, span);

    for (layout.source_types, 0..) |type_id, index| {
        const binding: Binding = .{ .name = symbol_names[index + 1], .type_id = type_id };

        _ = try captureBinding(&builder, &writer, &cursor, environment, binding, @intCast(index), span);
    }

    for (layout.parameter_types, layout.source_types, layout.elements, 1..) |parameter_type, type_id, element, symbol| {
        const reference = try builder.seedExpression(.{ .type_id = type_id, .span = span, .value = .{ .reference = @fromBackingInt(@intCast(symbol)) } });

        if (reference != element) {
            const payload = try builder.seedExpression(.{ .type_id = parameter_type, .span = span, .value = .{ .optional_value = reference } });

            std.debug.assert(payload == element);
        }
    }

    const result = try builder.seedExpression(.{ .type_id = input_type, .span = span, .value = .{ .tuple = layout.elements } });

    writer.result(&cursor, result);

    const root = writer.finishBlock(&cursor, 0, &size) catch unreachable;

    return .{ .file_name = owner, .types = types, .input_type = environment_type, .output_type = input_type, .symbols = builder.symbols.view(), .expressions = builder.expressions.view(), .body = try writer.columns.finish(allocator, root) };
}

fn captureInput(builder: *Builder, type_id: ir.TypeId, span: zx.Span) std.mem.Allocator.Error!ir.ExprId {
    const symbol = try builder.symbol("@environment", type_id, span);

    return builder.seedExpression(.{ .type_id = type_id, .span = span, .value = .{ .reference = symbol } });
}

fn captureBinding(builder: *Builder, writer: *Writer, cursor: *Writer.Cursor, reference: ir.ExprId, capture: Binding, index: u32, span: zx.Span) std.mem.Allocator.Error!ir.SymbolId {
    const symbol = try builder.symbol(capture.name, capture.type_id, span);
    const value = try builder.seedExpression(.{ .type_id = capture.type_id, .span = span, .value = .{ .tuple_field = .{ .target = reference, .index = index } } });

    writer.constant(cursor, symbol, value);

    return symbol;
}
