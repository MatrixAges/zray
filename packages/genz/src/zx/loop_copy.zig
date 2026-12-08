const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Uniqueness = @import("uniqueness/root.zig");
const FunctionAnalysis = @import("function_analysis.zig");
const StringAppend = @import("string_append.zig");

pub const Kind = enum {
    list_push,
    list_concat,
    list_pop,
    list_splice,
    list_update,
    list_filter,
    list_map,
    list_sort,
    list_reverse,
    map_set,
    map_delete,
    set_add,
    set_delete,
    string_append,
    pub fn label(self: Kind) []const u8 {
        return switch (self) {
            .list_push => "list.push on",
            .list_concat => "list.concat on",
            .list_pop => "list.pop on",
            .list_splice => "list.splice on",
            .list_update => "list update on",
            .list_filter => "list.filter on",
            .list_map => "list.map on",
            .list_sort => "list.sort on",
            .list_reverse => "list.reverse on",
            .map_set => "map.set on",
            .map_delete => "map.delete on",
            .set_add => "set.add on",
            .set_delete => "set.delete on",
            .string_append => "string append on",
        };
    }
};

pub const Warning = struct {
    kind: Kind,
    target_name: []const u8,
    span_start: u64,
    span_end: u64,
    alias_name: ?[]const u8 = null,
    alias_span_start: ?u64 = null,
    function_index: ?u32 = null,
};

const RootTarget = struct {
    symbol: u32,
    field: ?u32 = null,
};

const AliasWitness = struct {
    name: []const u8,
    span_start: u64,
};

/// Analyzes `program` (entry and all functions) for collection updates and self-prefix string
/// appends inside `Iteration` bodies/conditions that degrade to per-iteration copies because of
/// aliasing, borrowing, or non-exclusive storage.
pub fn analyze(allocator: std.mem.Allocator, workspace: std.mem.Allocator, program: ir.Program, exported: []const ir.FunctionId) std.mem.Allocator.Error![]Warning {
    var analysis = try FunctionAnalysis.createRemembered(workspace, program, exported, null);

    defer analysis.deinit();

    var warnings = std.ArrayList(Warning).empty;

    errdefer warnings.deinit(allocator);

    if (program.body.root != null) {
        try collectInBody(allocator, program, analysis.value.uniqueness.entry, program.body.block(), null, &warnings);
    }

    for (0..program.functions.count()) |idx| {
        const root_opt = program.functions.roots[idx];

        if (root_opt == null) continue;

        var fn_program = program;
        fn_program.symbols = program.functions.symbols[idx];
        fn_program.expressions = program.functions.expressions[idx];
        fn_program.body = .{ .control = &program.functions.control[idx], .root = @fromBackingInt(root_opt.?) };

        try collectInBody(allocator, fn_program, analysis.value.uniqueness.functions[idx], fn_program.body.block(), @intCast(idx), &warnings);
    }

    return warnings.toOwnedSlice(allocator);
}

/// Frees all owned warning strings and the warning slice returned by `analyze`.
pub fn deinitWarnings(allocator: std.mem.Allocator, warnings: []const Warning) void {
    for (warnings) |w| {
        allocator.free(w.target_name);

        if (w.alias_name) |alias| allocator.free(alias);
    }

    allocator.free(warnings);
}

pub fn formatWarning(writer: *std.Io.Writer, path: []const u8, source: []const u8, warning: Warning) std.Io.Writer.Error!void {
    const start: usize = @min(@as(usize, @intCast(warning.span_start)), source.len);
    const loc = zx.source.locate(source, start);

    if (warning.alias_name) |alias| {
        if (warning.alias_span_start) |a_start| {
            const alias_start: usize = @min(@as(usize, @intCast(a_start)), source.len);
            const alias_loc = zx.source.locate(source, alias_start);

            try writer.print(
                "{s}:{d}:{d}: warning[perf-loop-copy]: {s} '{s}' is cloned on every loop iteration because '{s}' at line {d} borrows or aliases it across line {d}\n",
                .{ path, loc.line, loc.column, warning.kind.label(), warning.target_name, alias, alias_loc.line, loc.line },
            );

            return;
        }
    }

    try writer.print(
        "{s}:{d}:{d}: warning[perf-loop-copy]: {s} '{s}' is cloned on every loop iteration because its storage is shared across iterations\n",
        .{ path, loc.line, loc.column, warning.kind.label(), warning.target_name },
    );
}

const VisitFrame = struct {
    expr: ir.ExprId,
    loop_ctx: ?ir.Iteration,
    root_expr: ir.ExprId,
};

fn collectInBody(
    allocator: std.mem.Allocator,
    program: ir.Program,
    plan: Uniqueness.Plan,
    root_block: ir.Block,
    fn_index: ?u32,
    warnings: *std.ArrayList(Warning),
) std.mem.Allocator.Error!void {
    const count = program.expressions.count();

    if (count == 0) return;

    var scratch_arena = std.heap.ArenaAllocator.init(allocator);

    defer scratch_arena.deinit();

    const scratch = scratch_arena.allocator();
    const visited = try scratch.alloc(bool, count);

    @memset(visited, false);

    var stack = std.ArrayList(VisitFrame).empty;
    var block_stack = std.ArrayList(ir.Block).empty;

    try block_stack.append(scratch, root_block);

    while (block_stack.items.len != 0) {
        const blk = block_stack.pop().?;

        for (0..blk.len) |stmt_idx| {
            switch (blk.at(stmt_idx)) {
                .evaluate => |e| try stack.append(scratch, .{ .expr = e, .loop_ctx = null, .root_expr = e }),
                .constant => |c| try stack.append(scratch, .{ .expr = c.value, .loop_ctx = null, .root_expr = c.value }),
                .parallel => |p| {
                    for (0..p.len) |p_idx| {
                        const val = p.at(p_idx).value;

                        try stack.append(scratch, .{ .expr = val, .loop_ctx = null, .root_expr = val });
                    }
                },
                .destructure => |d| try stack.append(scratch, .{ .expr = d.value, .loop_ctx = null, .root_expr = d.value }),
                .branch => |b| {
                    try stack.append(scratch, .{ .expr = b.condition, .loop_ctx = null, .root_expr = b.condition });
                    try block_stack.append(scratch, b.yes);
                    try block_stack.append(scratch, b.no);
                },
                .switch_stmt => |s| {
                    try stack.append(scratch, .{ .expr = s.subject, .loop_ctx = null, .root_expr = s.subject });

                    for (0..s.cases.len) |c_idx| {
                        const case_item = s.cases.at(c_idx);

                        if (case_item.value) |v| try stack.append(scratch, .{ .expr = v, .loop_ctx = null, .root_expr = v });
                        try block_stack.append(scratch, case_item.body);
                    }
                },
                .store_set => |ss| try stack.append(scratch, .{ .expr = ss.value, .loop_ctx = null, .root_expr = ss.value }),
                .result => |opt| {
                    if (opt) |e| try stack.append(scratch, .{ .expr = e, .loop_ctx = null, .root_expr = e });
                },
            }
        }
    }

    while (stack.items.len != 0) {
        const frame = stack.pop().?;
        const idx = @backingInt(frame.expr);

        if (idx >= count or visited[idx]) continue;

        visited[idx] = true;

        const row = program.expression(frame.expr);

        if (frame.loop_ctx) |loop_ir| {
            try inspectLoopExpr(allocator, scratch, program, plan, loop_ir, frame.expr, fn_index, warnings);
        }

        switch (row.value) {
            .iteration => |it| {
                // Report any disqualified self-prefix string appends on this loop immediately.
                const fused = try StringAppend.analyzeLoop(scratch, program, it);
                const append_sites = try StringAppend.collectSelfAppendSites(scratch, program, it, fused);

                for (append_sites) |site| {
                    if (site.fused) continue;

                    const span = spanAt(program, @fromBackingInt(site.expr_id));
                    const target_name = try formatFieldTarget(allocator, program, it.parameter, site.field_name);
                    const witness = findAliasWitness(scratch, program, it.body, .{ .symbol = site.state_symbol, .field = site.field_index }, site.expr_id);

                    try warnings.append(allocator, .{
                        .kind = .string_append,
                        .target_name = target_name,
                        .span_start = span.start,
                        .span_end = span.end,
                        .alias_name = if (witness) |w| try allocator.dupe(u8, w.name) else null,
                        .alias_span_start = if (witness) |w| w.span_start else null,
                        .function_index = fn_index,
                    });
                }

                try stack.append(scratch, .{ .expr = it.initial, .loop_ctx = frame.loop_ctx, .root_expr = frame.root_expr });
                try stack.append(scratch, .{ .expr = it.condition, .loop_ctx = it, .root_expr = it.body });
                try stack.append(scratch, .{ .expr = it.body, .loop_ctx = it, .root_expr = it.body });
            },
            .scope => |sc| {
                for (0..sc.bindings.len) |i| {
                    try stack.append(scratch, .{ .expr = sc.bindings.at(i).value, .loop_ctx = frame.loop_ctx, .root_expr = frame.root_expr });
                }

                try stack.append(scratch, .{ .expr = sc.result, .loop_ctx = frame.loop_ctx, .root_expr = frame.root_expr });
            },
            .object => |obj| {
                for (0..obj.fields.len) |i| {
                    try stack.append(scratch, .{ .expr = obj.fields.at(i).value, .loop_ctx = frame.loop_ctx, .root_expr = frame.root_expr });
                }

                for (obj.evaluation) |ev| {
                    try stack.append(scratch, .{ .expr = ev, .loop_ctx = frame.loop_ctx, .root_expr = frame.root_expr });
                }
            },
            .template => |items| {
                for (items) |item| try stack.append(scratch, .{ .expr = item, .loop_ctx = frame.loop_ctx, .root_expr = frame.root_expr });
            },
            .list => |items| {
                for (items) |item| try stack.append(scratch, .{ .expr = item, .loop_ctx = frame.loop_ctx, .root_expr = frame.root_expr });
            },
            .map => |entries| {
                for (0..entries.len) |i| {
                    const entry = entries.at(i);

                    try stack.append(scratch, .{ .expr = entry.key, .loop_ctx = frame.loop_ctx, .root_expr = frame.root_expr });
                    try stack.append(scratch, .{ .expr = entry.value, .loop_ctx = frame.loop_ctx, .root_expr = frame.root_expr });
                }
            },
            .tuple => |items| {
                for (items) |item| try stack.append(scratch, .{ .expr = item, .loop_ctx = frame.loop_ctx, .root_expr = frame.root_expr });
            },
            .field => |f| try stack.append(scratch, .{ .expr = f.target, .loop_ctx = frame.loop_ctx, .root_expr = frame.root_expr }),
            .tuple_field => |tf| try stack.append(scratch, .{ .expr = tf.target, .loop_ctx = frame.loop_ctx, .root_expr = frame.root_expr }),
            .index => |ix| {
                try stack.append(scratch, .{ .expr = ix.target, .loop_ctx = frame.loop_ctx, .root_expr = frame.root_expr });
                try stack.append(scratch, .{ .expr = ix.index, .loop_ctx = frame.loop_ctx, .root_expr = frame.root_expr });
            },
            .length => |l| try stack.append(scratch, .{ .expr = l, .loop_ctx = frame.loop_ctx, .root_expr = frame.root_expr }),
            .some => |s| try stack.append(scratch, .{ .expr = s, .loop_ctx = frame.loop_ctx, .root_expr = frame.root_expr }),
            .optional_value => |o| try stack.append(scratch, .{ .expr = o, .loop_ctx = frame.loop_ctx, .root_expr = frame.root_expr }),
            .unary => |u| try stack.append(scratch, .{ .expr = u.operand, .loop_ctx = frame.loop_ctx, .root_expr = frame.root_expr }),
            .binary => |b| {
                try stack.append(scratch, .{ .expr = b.left, .loop_ctx = frame.loop_ctx, .root_expr = frame.root_expr });
                try stack.append(scratch, .{ .expr = b.right, .loop_ctx = frame.loop_ctx, .root_expr = frame.root_expr });
            },
            .conditional => |c| {
                try stack.append(scratch, .{ .expr = c.condition, .loop_ctx = frame.loop_ctx, .root_expr = frame.root_expr });
                try stack.append(scratch, .{ .expr = c.yes, .loop_ctx = frame.loop_ctx, .root_expr = frame.root_expr });
                try stack.append(scratch, .{ .expr = c.no, .loop_ctx = frame.loop_ctx, .root_expr = frame.root_expr });
            },
            .match_expr => |m| {
                if (m.subject) |sub| try stack.append(scratch, .{ .expr = sub, .loop_ctx = frame.loop_ctx, .root_expr = frame.root_expr });

                for (0..m.arms.len) |i| {
                    const arm = m.arms.at(i);

                    try stack.append(scratch, .{ .expr = arm.condition, .loop_ctx = frame.loop_ctx, .root_expr = frame.root_expr });
                    try stack.append(scratch, .{ .expr = arm.result, .loop_ctx = frame.loop_ctx, .root_expr = frame.root_expr });
                }

                try stack.append(scratch, .{ .expr = m.fallback, .loop_ctx = frame.loop_ctx, .root_expr = frame.root_expr });
            },
            .union_value => |uv| {
                if (uv.payload) |p| try stack.append(scratch, .{ .expr = p, .loop_ctx = frame.loop_ctx, .root_expr = frame.root_expr });
            },
            .union_match => |um| {
                try stack.append(scratch, .{ .expr = um.subject, .loop_ctx = frame.loop_ctx, .root_expr = frame.root_expr });

                for (0..um.arms.len) |i| {
                    try stack.append(scratch, .{ .expr = um.arms.at(i).result, .loop_ctx = frame.loop_ctx, .root_expr = frame.root_expr });
                }

                if (um.fallback) |fb| try stack.append(scratch, .{ .expr = fb, .loop_ctx = frame.loop_ctx, .root_expr = frame.root_expr });
            },
            .call => |call_val| try stack.append(scratch, .{ .expr = call_val.argument, .loop_ctx = frame.loop_ctx, .root_expr = frame.root_expr }),
            .list_operation => |op| {
                try stack.append(scratch, .{ .expr = op.target, .loop_ctx = frame.loop_ctx, .root_expr = frame.root_expr });
                for (op.arguments) |arg| try stack.append(scratch, .{ .expr = arg, .loop_ctx = frame.loop_ctx, .root_expr = frame.root_expr });
            },
            .list_update => |lu| {
                try stack.append(scratch, .{ .expr = lu.target, .loop_ctx = frame.loop_ctx, .root_expr = frame.root_expr });
                try stack.append(scratch, .{ .expr = lu.index, .loop_ctx = frame.loop_ctx, .root_expr = frame.root_expr });
                try stack.append(scratch, .{ .expr = lu.value, .loop_ctx = frame.loop_ctx, .root_expr = frame.root_expr });
            },
            .transform => |tr| {
                try stack.append(scratch, .{ .expr = tr.target, .loop_ctx = frame.loop_ctx, .root_expr = frame.root_expr });
                try stack.append(scratch, .{ .expr = tr.body, .loop_ctx = frame.loop_ctx, .root_expr = frame.root_expr });
                if (tr.initial) |init_v| try stack.append(scratch, .{ .expr = init_v, .loop_ctx = frame.loop_ctx, .root_expr = frame.root_expr });
            },
            .task => |tk| try stack.append(scratch, .{ .expr = tk.body, .loop_ctx = frame.loop_ctx, .root_expr = frame.root_expr }),
            .parallel => |pl| {
                for (0..pl.len) |i| try stack.append(scratch, .{ .expr = pl.at(i).task, .loop_ctx = frame.loop_ctx, .root_expr = frame.root_expr });
            },
            .none, .unit, .integer, .negative_integer, .float, .string, .boolean, .reference, .capture, .await_task, .cancel_task, .enum_value, .error_value, .store_get => {},
        }
    }
}

fn inspectLoopExpr(
    allocator: std.mem.Allocator,
    scratch: std.mem.Allocator,
    program: ir.Program,
    plan: Uniqueness.Plan,
    loop_ir: ir.Iteration,
    expr_id: ir.ExprId,
    fn_index: ?u32,
    warnings: *std.ArrayList(Warning),
) std.mem.Allocator.Error!void {
    const row = program.expression(expr_id);
    const flags = plan.get(expr_id);

    switch (row.value) {
        .list_operation => |op| {
            const op_kind = op.kind;

            switch (op_kind) {
                .slice, .map_get, .map_has, .set_has => return,
                else => {},
            }

            const transferred = isTransferred(plan, op.target);

            const in_place = switch (op_kind) {
                .push, .concat => (flags.frontier or flags.buffered) and transferred,
                .pop => (flags.retract or flags.buffered) and transferred,
                .splice, .sort, .reverse, .map_set, .map_delete, .set_add, .set_delete => flags.in_place and transferred,
                .slice, .map_get, .map_has, .set_has => unreachable,
            };

            if (in_place) return;

            const kind: Kind = switch (op_kind) {
                .push => .list_push,
                .concat => .list_concat,
                .pop => .list_pop,
                .splice => .list_splice,
                .sort => .list_sort,
                .reverse => .list_reverse,
                .map_set => .map_set,
                .map_delete => .map_delete,
                .set_add => .set_add,
                .set_delete => .set_delete,
                .slice, .map_get, .map_has, .set_has => unreachable,
            };

            const span = spanAt(program, expr_id);
            const target_name = try resolveTargetName(allocator, program, op.target);
            const root_target = resolveRootTarget(program, op.target);
            const witness = if (root_target) |rt| findAliasWitness(scratch, program, loop_ir.body, rt, @backingInt(expr_id)) else null;

            try warnings.append(allocator, .{
                .kind = kind,
                .target_name = target_name,
                .span_start = span.start,
                .span_end = span.end,
                .alias_name = if (witness) |w| try allocator.dupe(u8, w.name) else null,
                .alias_span_start = if (witness) |w| w.span_start else null,
                .function_index = fn_index,
            });
        },
        .list_update => |lu| {
            const transferred = isTransferred(plan, lu.target);

            if ((flags.in_place or flags.buffered) and transferred) return;

            const span = spanAt(program, expr_id);
            const target_name = try resolveTargetName(allocator, program, lu.target);
            const root_target = resolveRootTarget(program, lu.target);
            const witness = if (root_target) |rt| findAliasWitness(scratch, program, loop_ir.body, rt, @backingInt(expr_id)) else null;

            try warnings.append(allocator, .{
                .kind = .list_update,
                .target_name = target_name,
                .span_start = span.start,
                .span_end = span.end,
                .alias_name = if (witness) |w| try allocator.dupe(u8, w.name) else null,
                .alias_span_start = if (witness) |w| w.span_start else null,
                .function_index = fn_index,
            });
        },
        .transform => |tr| {
            const target_row = program.expression(tr.target);
            const same_type = row.type_id == target_row.type_id;
            const candidate = (tr.kind == .filter) or (tr.kind == .map and same_type);

            if (!candidate) return;

            const transferred = isTransferred(plan, tr.target);

            if (flags.in_place and transferred) return;

            const kind: Kind = if (tr.kind == .filter) .list_filter else .list_map;
            const span = spanAt(program, expr_id);
            const target_name = try resolveTargetName(allocator, program, tr.target);
            const root_target = resolveRootTarget(program, tr.target);
            const witness = if (root_target) |rt| findAliasWitness(scratch, program, loop_ir.body, rt, @backingInt(expr_id)) else null;

            try warnings.append(allocator, .{
                .kind = kind,
                .target_name = target_name,
                .span_start = span.start,
                .span_end = span.end,
                .alias_name = if (witness) |w| try allocator.dupe(u8, w.name) else null,
                .alias_span_start = if (witness) |w| w.span_start else null,
                .function_index = fn_index,
            });
        },
        else => {},
    }
}

fn isTransferred(plan: Uniqueness.Plan, target: ir.ExprId) bool {
    if (plan.slot_first.len == 0) return false;

    const index: usize = @backingInt(target);

    if (index + 1 >= plan.slot_first.len) return false;

    const first = plan.slot_first[index];
    const end = plan.slot_first[index + 1];

    if (end <= first) return false;

    const base = plan.slot_first[0];
    const bit: usize = @intCast(first - base);
    const word = bit / 64;

    if (word >= plan.transfers.len) return false;

    return (plan.transfers[word] & (@as(u64, 1) << @intCast(bit % 64))) != 0;
}

fn spanAt(program: ir.Program, id: ir.ExprId) zx.source.Span {
    const idx: usize = @backingInt(id);

    if (idx * 2 + 1 >= program.expressions.spans.len) return .{ .start = 0, .end = 0 };

    return .{
        .start = @intCast(program.expressions.spans[idx * 2]),
        .end = @intCast(program.expressions.spans[idx * 2 + 1]),
    };
}

fn resolveRootTarget(program: ir.Program, id: ir.ExprId) ?RootTarget {
    const row = program.expression(id);

    return switch (row.value) {
        .reference => |sym| .{ .symbol = @backingInt(sym), .field = null },
        .field => |fld| blk: {
            const inner = program.expression(fld.target);

            if (inner.value == .reference) {
                break :blk .{ .symbol = @backingInt(inner.value.reference), .field = fld.index };
            }

            break :blk null;
        },
        else => null,
    };
}

fn resolveTargetName(allocator: std.mem.Allocator, program: ir.Program, id: ir.ExprId) std.mem.Allocator.Error![]const u8 {
    const row = program.expression(id);

    switch (row.value) {
        .reference => |sym| {
            const sym_idx: usize = @backingInt(sym);
            const name = if (sym_idx < program.symbols.names.len) program.symbols.names[sym_idx] else "";

            return allocator.dupe(u8, if (name.len != 0) name else "value");
        },
        .field => |fld| {
            const base = try resolveTargetName(allocator, program, fld.target);
            const base_type = program.types.get(program.expression(fld.target).type_id);

            const f_name = if (base_type == .object and fld.index < base_type.object.len)
                base_type.object.at(fld.index).name

            else
                "field";

            const joined = try std.fmt.allocPrint(allocator, "{s}.{s}", .{ base, f_name });

            allocator.free(base);

            return joined;
        },
        else => return allocator.dupe(u8, "list"),
    }
}

fn formatFieldTarget(allocator: std.mem.Allocator, program: ir.Program, sym: ir.SymbolId, field_name: []const u8) std.mem.Allocator.Error![]const u8 {
    const sym_idx: usize = @backingInt(sym);
    const s_name = if (sym_idx < program.symbols.names.len) program.symbols.names[sym_idx] else "";

    return std.fmt.allocPrint(allocator, "{s}.{s}", .{ if (s_name.len != 0) s_name else "state", field_name });
}

fn findAliasWitness(scratch: std.mem.Allocator, program: ir.Program, scope_expr: ir.ExprId, target: RootTarget, op_expr_id: u32) ?AliasWitness {
    const row = program.expression(scope_expr);

    if (row.value != .scope) return null;

    const scope = row.value.scope;
    // Collect the chain of linear state symbols in case the alias binds a later object step (e.g. `s.items` before/after update).
    var related = std.ArrayList(u32).empty;

    related.append(scratch, target.symbol) catch return null;

    for (0..scope.bindings.len) |i| {
        const b = scope.bindings.at(i);
        const sym = b.symbol orelse continue;
        const sym_idx: u32 = @backingInt(sym);
        const val = program.expression(b.value);

        // Track object step chain when targeting an object field.
        if (target.field != null and val.value == .object and @backingInt(val.type_id) == program.symbols.types[target.symbol]) {
            related.append(scratch, sym_idx) catch {};

            continue;
        }

        // Check if this non-object binding reads/slices the target (`const snap = s.items` or `const view = s.items.slice(...)`).
        if (b.value != @as(ir.ExprId, @fromBackingInt(op_expr_id)) and bindingAliasesTarget(program, b.value, related.items, target.field)) {
            const b_name = if (sym_idx < program.symbols.names.len) program.symbols.names[sym_idx] else "";
            const b_span = spanAt(program, b.value);

            return .{
                .name = if (b_name.len != 0) b_name else "alias",
                .span_start = b_span.start,
            };
        }
    }

    return null;
}

fn bindingAliasesTarget(program: ir.Program, val_id: ir.ExprId, syms: []const u32, field: ?u32) bool {
    const val = program.expression(val_id);

    return switch (val.value) {
        .reference => |s| field == null and containsSym(syms, @backingInt(s)),
        .field => |f| blk: {
            if (field == null or f.index != field.?) break :blk false;

            const inner = program.expression(f.target);

            break :blk inner.value == .reference and containsSym(syms, @backingInt(inner.value.reference));
        },
        .list_operation => |op| op.kind == .slice and bindingAliasesTarget(program, op.target, syms, field),
        else => false,
    };
}

fn containsSym(syms: []const u32, id: u32) bool {
    for (syms) |s| {
        if (s == id) return true;
    }

    return false;
}
