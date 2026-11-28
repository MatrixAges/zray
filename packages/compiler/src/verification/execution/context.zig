const std = @import("std");
const zx = @import("zx");
const Conditions = @import("../conditions.zig");
const terms = @import("expression.zig");
const clauses = @import("generated_apply_symbolic_contracts");
const Mode = @FieldType(std.meta.Child(clauses.Input), "mode");
const native = @import("output_execution_abi").layouts.@"zig:verification_host";
pub const Path = native.SymbolicPath;

pub fn apply(conditions: *Conditions, mode: Mode, path: *const Path, value: ?terms.Value) zx.Error!Path {
    const kinds = conditions.program.contracts.kinds;

    if (kinds.len == 0) return path.*;

    const Input = std.meta.Child(clauses.Input);
    var output: std.meta.Child(@typeInfo(@FieldType(Input, "output")).optional.child) = undefined;

    if (value) |symbolic| output = .{ .text = symbolic.scalar, .fields = std.mem.sliceAsBytes(symbolic.fields) };

    const input: Input = .{
        .source = @ptrCast(@as(*const Conditions, conditions)),
        .output = if (value != null) &output else null,
        .kinds = zx.columns.slice(@FieldType(Input, "kinds"), kinds),
        .path = path.path,
        .violations = path.violations,
        .mode = mode,
    };

    const result = clauses.executeIn(conditions.allocator, &input) catch |err| return failure(err);

    return .{ .path = result.path, .violations = result.violations };
}

pub fn evaluateClause(allocator: std.mem.Allocator, source: *const anyopaque, row: u64, output: ?*const native.ContractValue) zx.Error!*const native.ClauseTerm {
    const conditions: *const Conditions = @ptrCast(@alignCast(source));
    const clause = conditions.program.contracts.at(@intCast(row));
    const value = if (output) |symbolic| terms.Value.borrow(symbolic.text, symbolic.fields) else null;
    const outcome = try conditions.evaluateContract(clause, value);
    const result = try allocator.create(native.ClauseTerm);

    result.* = .{ .safe = outcome.safe, .predicate = outcome.value.scalar.? };

    return result;
}

pub fn bindSymbolicBoolean(source: *const anyopaque, term: []const u8) zx.Error![]const u8 {
    const conditions: *const Conditions = @ptrCast(@alignCast(source));

    return conditions.boolean(term);
}

pub fn failure(err: anyerror) zx.Error {
    return switch (err) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => error.OutOfMemory,
        error.InvalidSource, error.IndexOutOfBounds => error.InvalidSource,
        else => unreachable,
    };
}

const merge_entry = @import("generated_merge_symbolic_returns");
const MergeStore = std.meta.Child(@FieldType(merge_entry.zx_pending, "store_0"));
const MergeSelection = std.meta.Child(MergeStore);
const merge_span: zx.Span = .{ .start = 0, .end = 0 };

const MergeHost = struct {
    conditions: *const Conditions,
    temporary: std.mem.Allocator,
    store_0: *MergeStore,
    pub fn commit(host: *MergeHost, pending: anytype) zx.Error!void {
        const state = pending.store_0 orelse return;
        const operation = state.operation.?;
        const conditions = host.conditions;
        const next = try host.temporary.create(MergeSelection);
        next.* = state.*;
        next.operation = null;

        switch (operation.step) {
            .Select => {
                const returned = &conditions.returns.items[@intCast(operation.row.?)];
                const previous = terms.Evaluation.fromView(state.value).value;
                const selected = try conditions.graph.?.select(conditions.program, conditions.program.output_type, returned.path, returned.value, previous, merge_span);
                next.value = try (terms.Evaluation{ .value = selected }).view(@TypeOf(next.value), host.temporary);
                next.term = returned.path;
            },
            .Boolean => next.term = try conditions.boolean(operation.term.?),
        }

        host.store_0.* = next;
    }
};

pub fn merge(conditions: *const Conditions) zx.Error!terms.Evaluation {
    const initial = conditions.returns.items[0].value;

    var store: MergeStore = &.{
        .operation = null,
        .value = &.{ .text = initial.scalar, .fields = std.mem.sliceAsBytes(initial.fields), .safe = "true" },
        .term = "",
    };

    var effects = zx.Arena.initSmall(conditions.scratch.child);
    var buffer: [2048]u8 = undefined;
    var temporary = std.heap.BufferFirstAllocator.init(&buffer, effects.allocator());

    defer effects.deinit();

    var host: MergeHost = .{ .conditions = conditions, .temporary = temporary.allocator(), .store_0 = &store };

    const input: std.meta.Child(merge_entry.Input) = .{
        .returns = conditions.returns.items.len,
        .violations = conditions.violations,
    };

    const safe = merge_entry.executeIn(conditions.allocator, &input, &host) catch |err| return failure(err);

    return .{ .value = terms.Evaluation.fromView(store.value).value, .safe = safe };
}
