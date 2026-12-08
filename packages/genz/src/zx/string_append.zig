const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const node = @import("../node.zig");
const stored = @import("../node/stored.zig");
const Storage = @import("../node/storage.zig");
const blocks = @import("../node/blocks.zig");
const Lower = @import("lower.zig");

pub const TemplateMatch = struct {
    template_expr: u32,
    field_index: u32,
    buf_slot: u32,
    first_non_empty: u32,
};

pub const ActiveLoop = struct {
    state_symbol: u32,
    buf_names: []const []const u8,
    init_names: []const []const u8,
    matches: []const TemplateMatch,
    used: bool = false,
    parent: ?*const ActiveLoop = null,
};

pub const SelfAppendSite = struct {
    expr_id: u32,
    field_index: u32,
    field_name: []const u8,
    state_symbol: u32,
    fused: bool,
};

const CandidateField = struct {
    used: bool = false,
    disqualified: bool = false,
};

const Plan = struct {
    field_count: usize,
    matches: []TemplateMatch,
    slots: []u32,
};

pub const MatchRef = struct {
    active: *ActiveLoop,
    entry: TemplateMatch,
};

pub fn findMatch(head: *ActiveLoop, template_expr: u32) ?MatchRef {
    var cursor: ?*const ActiveLoop = head;

    while (cursor) |item| : (cursor = item.parent) {
        for (item.matches) |entry| {
            if (entry.template_expr == template_expr) {
                return .{ .active = @constCast(item), .entry = entry };
            }
        }
    }

    return null;
}

pub fn prepareActiveLoop(lowering: *Lower, iteration: ir.Iteration) Lower.Error!?ActiveLoop {
    const analyzed = try analyzeLoop(lowering.allocator, lowering.program, iteration) orelse return null;
    const slot_count = analyzed.slots.len;
    const buf_names = try lowering.allocator.alloc([]const u8, slot_count);
    const init_names = try lowering.allocator.alloc([]const u8, slot_count);

    for (0..slot_count) |slot| {
        const suffix = lowering.serial;
        lowering.serial += 1;
        buf_names[slot] = try std.fmt.allocPrint(lowering.allocator, "zx_str_buf_{d}", .{suffix});
        init_names[slot] = try std.fmt.allocPrint(lowering.allocator, "zx_str_init_{d}", .{suffix});
    }

    return .{
        .state_symbol = @backingInt(iteration.parameter),
        .buf_names = buf_names,
        .init_names = init_names,
        .matches = analyzed.matches,
        .parent = lowering.string_appends,
    };
}

/// Inspects an iteration for a linear exclusive chain of `Object` updates containing
/// self-prefix template appends `s.acc = `${s.acc}${piece}`` where `s.acc` is never aliased.
pub fn analyzeLoop(allocator: std.mem.Allocator, program: ir.Program, iteration: ir.Iteration) std.mem.Allocator.Error!?Plan {
    var scratch_arena = std.heap.ArenaAllocator.init(allocator);

    defer scratch_arena.deinit();

    const scratch = scratch_arena.allocator();
    const state_type: ir.TypeId = @fromBackingInt(program.symbols.types[@backingInt(iteration.parameter)]);
    const state_row = program.types.get(state_type);

    if (state_row != .object) return null;

    const field_count = state_row.object.len;

    if (field_count == 0) return null;

    const body_row = program.expression(iteration.body);

    if (body_row.value != .scope) return null;

    const scope = body_row.value.scope;

    if (scope.bindings.len == 0) return null;

    var chain_syms = std.ArrayList(u32).empty;

    try chain_syms.append(scratch, @backingInt(iteration.parameter));

    const expr_count = program.expressions.count();
    const allowed_field_exprs = try scratch.alloc(bool, expr_count);

    @memset(allowed_field_exprs, false);

    const candidates = try scratch.alloc(CandidateField, field_count);

    @memset(candidates, .{});

    var raw_matches = std.ArrayList(TemplateMatch).empty;
    var cur_sym: u32 = @backingInt(iteration.parameter);

    for (0..scope.bindings.len) |b_idx| {
        const binding = scope.bindings.at(b_idx);
        const sym = binding.symbol orelse continue;
        const val_row = program.expression(binding.value);

        if (val_row.type_id != state_type or val_row.value != .object) continue;

        const obj = val_row.value.object;

        if (obj.fields.len != field_count) continue;

        for (0..obj.fields.len) |f_i| {
            const field = obj.fields.at(f_i);
            const f_idx: usize = @intCast(field.index);

            if (f_idx >= field_count) return null;

            const f_val = field.value;

            if (isFieldOnSymbol(program, f_val, cur_sym, field.index)) {
                allowed_field_exprs[@backingInt(f_val)] = true;

                continue;
            }

            if (isStringField(program, state_row.object.at(f_idx).type_id)) {
                if (matchSelfAppendTemplate(program, f_val, cur_sym, field.index)) |info| {
                    allowed_field_exprs[info.prefix_expr] = true;
                    candidates[f_idx].used = true;

                    try raw_matches.append(scratch, .{
                        .template_expr = @backingInt(f_val),
                        .field_index = field.index,
                        .buf_slot = 0,
                        .first_non_empty = info.first_non_empty,
                    });

                    continue;
                }
            }

            candidates[f_idx].disqualified = true;
        }

        cur_sym = @backingInt(sym);

        try chain_syms.append(scratch, cur_sym);
    }

    if (chain_syms.items.len <= 1 or raw_matches.items.len == 0) return null;

    const result_row = program.expression(scope.result);

    if (result_row.value != .reference or @backingInt(result_row.value.reference) != cur_sym) return null;

    // Walk the entire loop body recursively to reject any escaping state object reference or
    // any non-append read/alias of candidate string fields (e.g. `const snap = s.acc`).
    if (!try validateBodyAccesses(scratch, program, iteration.body, scope.result, chain_syms.items, allowed_field_exprs, candidates)) {
        return null;
    }

    const field_to_slot = try scratch.alloc(?u32, field_count);

    @memset(field_to_slot, null);

    var slot_fields = std.ArrayList(u32).empty;
    var kept_matches = std.ArrayList(TemplateMatch).empty;

    for (raw_matches.items) |entry| {
        const f_idx: usize = @intCast(entry.field_index);

        if (!candidates[f_idx].used or candidates[f_idx].disqualified) continue;

        const slot = field_to_slot[f_idx] orelse blk: {
            const next_slot: u32 = @intCast(slot_fields.items.len);

            try slot_fields.append(allocator, entry.field_index);

            field_to_slot[f_idx] = next_slot;

            break :blk next_slot;
        };

        var updated = entry;

        updated.buf_slot = slot;

        try kept_matches.append(allocator, updated);
    }

    if (kept_matches.items.len == 0) {
        allocator.free(slot_fields.items);

        return null;
    }

    return .{
        .field_count = field_count,
        .matches = try kept_matches.toOwnedSlice(allocator),
        .slots = try slot_fields.toOwnedSlice(allocator),
    };
}

/// Scans `program` (entry and functions) to detect if any loop triggers string-append fusion.
pub fn programNeedsGrowth(program: ir.Program) bool {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);

    defer arena.deinit();

    const allocator = arena.allocator();

    if (hasIterationNeedingGrowth(allocator, program, &program.expressions)) return true;

    for (program.functions.expressions) |*table| {
        if (hasIterationNeedingGrowthInTable(allocator, program, table)) return true;
    }

    return false;
}

fn hasIterationNeedingGrowth(allocator: std.mem.Allocator, program: ir.Program, table: *const ir.ExpressionTable) bool {
    return hasIterationNeedingGrowthInTable(allocator, program, table);
}

fn hasIterationNeedingGrowthInTable(allocator: std.mem.Allocator, program: ir.Program, table: *const ir.ExpressionTable) bool {
    var fn_program = program;

    fn_program.expressions = table.*;

    for (table.kinds, 0..) |kind, idx| {
        if (kind != .Iteration) continue;

        const row = fn_program.expression(@fromBackingInt(@as(u32, @intCast(idx))));

        if (analyzeLoop(allocator, fn_program, row.value.iteration) catch null) |_| return true;
    }

    return false;
}

/// Collects all self-prefix template appends inside `iteration` (both fused and disqualified)
/// for `--warn-loop-copy` diagnostic reporting.
pub fn collectSelfAppendSites(allocator: std.mem.Allocator, program: ir.Program, iteration: ir.Iteration, fused_plan: ?Plan) std.mem.Allocator.Error![]SelfAppendSite {
    var sites = std.ArrayList(SelfAppendSite).empty;
    const body_row = program.expression(iteration.body);

    if (body_row.value != .scope) return sites.toOwnedSlice(allocator);

    const scope = body_row.value.scope;
    const state_sym: u32 = @backingInt(iteration.parameter);
    const state_type: ir.TypeId = @fromBackingInt(program.symbols.types[state_sym]);
    const state_row = program.types.get(state_type);

    if (state_row != .object) return sites.toOwnedSlice(allocator);

    var chain_syms = std.ArrayList(u32).empty;

    defer chain_syms.deinit(allocator);

    try chain_syms.append(allocator, state_sym);

    for (0..scope.bindings.len) |b_idx| {
        const binding = scope.bindings.at(b_idx);
        const val_row = program.expression(binding.value);

        if (val_row.type_id != state_type or val_row.value != .object) continue;

        const obj = val_row.value.object;

        for (0..obj.fields.len) |f_i| {
            const field = obj.fields.at(f_i);
            const f_idx: usize = @intCast(field.index);

            if (f_idx >= state_row.object.len) continue;
            if (!isStringField(program, state_row.object.at(f_idx).type_id)) continue;

            for (chain_syms.items) |sym| {
                if (matchSelfAppendTemplate(program, field.value, sym, field.index)) |_| {
                    var fused = false;

                    if (fused_plan) |plan| {
                        for (plan.matches) |entry| {
                            if (entry.template_expr == @backingInt(field.value)) {
                                fused = true;

                                break;
                            }
                        }
                    }

                    try sites.append(allocator, .{
                        .expr_id = @backingInt(field.value),
                        .field_index = field.index,
                        .field_name = state_row.object.at(f_idx).name,
                        .state_symbol = state_sym,
                        .fused = fused,
                    });

                    break;
                }
            }
        }

        if (binding.symbol) |sym| try chain_syms.append(allocator, @backingInt(sym));
    }

    return sites.toOwnedSlice(allocator);
}

fn isStringField(program: ir.Program, type_id: ir.TypeId) bool {
    return switch (program.typeOf(type_id)) {
        .scalar => |s| s == .string,
        else => false,
    };
}

fn isFieldOnSymbol(program: ir.Program, expr_id: ir.ExprId, symbol_id: u32, field_index: u32) bool {
    const row = program.expression(expr_id);

    if (row.value != .field or row.value.field.index != field_index) return false;

    const target_row = program.expression(row.value.field.target);

    return target_row.value == .reference and @backingInt(target_row.value.reference) == symbol_id;
}

fn isEmptyStringLiteral(program: ir.Program, expr_id: ir.ExprId) bool {
    const row = program.expression(expr_id);

    return row.value == .string and row.value.string.len == 0;
}

fn isSupportedTemplateScalar(program: ir.Program, expr_id: ir.ExprId) bool {
    return switch (program.typeOf(program.expression(expr_id).type_id)) {
        .scalar => |s| switch (s) {
            .string, .bool, .u8, .u16, .u32, .u64, .i32, .i64, .f32, .f64 => true,
            .void => false,
        },
        else => false,
    };
}

const MatchInfo = struct {
    first_non_empty: u32,
    prefix_expr: u32,
};

fn matchSelfAppendTemplate(program: ir.Program, expr_id: ir.ExprId, symbol_id: u32, field_index: u32) ?MatchInfo {
    const row = program.expression(expr_id);

    if (row.value != .template) return null;

    const items = row.value.template;
    var first_non_empty: ?usize = null;

    for (items, 0..) |item, idx| {
        if (!isEmptyStringLiteral(program, item)) {
            first_non_empty = idx;

            break;
        }
    }

    const prefix_pos = first_non_empty orelse return null;
    const prefix_expr = items[prefix_pos];

    if (!isFieldOnSymbol(program, prefix_expr, symbol_id, field_index)) return null;

    var suffix_count: usize = 0;

    for (items[prefix_pos + 1 ..]) |item| {
        if (isEmptyStringLiteral(program, item)) continue;
        if (!isSupportedTemplateScalar(program, item)) return null;

        suffix_count += 1;
    }

    if (suffix_count == 0) return null;

    return .{
        .first_non_empty = @intCast(prefix_pos),
        .prefix_expr = @backingInt(prefix_expr),
    };
}

fn validateBodyAccesses(
    scratch: std.mem.Allocator,
    program: ir.Program,
    root_expr: ir.ExprId,
    scope_result: ir.ExprId,
    chain_syms: []const u32,
    allowed_field_exprs: []const bool,
    candidates: []CandidateField,
) std.mem.Allocator.Error!bool {
    const count = program.expressions.count();
    const visited = try scratch.alloc(bool, count);

    @memset(visited, false);

    var stack = std.ArrayList(ir.ExprId).empty;

    try stack.append(scratch, root_expr);

    while (stack.items.len != 0) {
        const current = stack.pop().?;
        const idx = @backingInt(current);

        if (visited[idx]) continue;

        visited[idx] = true;

        const row = program.expression(current);

        switch (row.value) {
            .field => |fld| {
                const target_idx = @backingInt(fld.target);
                const target_row = program.expression(fld.target);

                if (target_row.value == .reference and isInChain(chain_syms, @backingInt(target_row.value.reference))) {
                    // Mark reference to chain symbol as handled when it is the base of a field access.
                    visited[target_idx] = true;

                    if (fld.index < candidates.len and !allowed_field_exprs[idx]) {
                        candidates[fld.index].disqualified = true;
                    }

                    continue;
                }

                try stack.append(scratch, fld.target);
            },
            .reference => |sym| {
                if (isInChain(chain_syms, @backingInt(sym)) and idx != @backingInt(scope_result)) {
                    return false;
                }
            },
            .scope => |sc| {
                for (0..sc.bindings.len) |i| {
                    try stack.append(scratch, sc.bindings.at(i).value);
                }

                try stack.append(scratch, sc.result);
            },
            .object => |obj| {
                for (0..obj.fields.len) |i| {
                    try stack.append(scratch, obj.fields.at(i).value);
                }

                for (obj.evaluation) |ev| try stack.append(scratch, ev);
            },
            .template => |items| {
                for (items) |item| try stack.append(scratch, item);
            },
            .list => |items| {
                for (items) |item| try stack.append(scratch, item);
            },
            .map => |mp| {
                for (0..mp.len) |i| {
                    const entry = mp.at(i);

                    try stack.append(scratch, entry.key);
                    try stack.append(scratch, entry.value);
                }
            },
            .tuple => |items| {
                for (items) |item| try stack.append(scratch, item);
            },
            .tuple_field => |tf| try stack.append(scratch, tf.target),
            .index => |ix| {
                try stack.append(scratch, ix.target);
                try stack.append(scratch, ix.index);
            },
            .length => |l| try stack.append(scratch, l),
            .some => |s| try stack.append(scratch, s),
            .optional_value => |o| try stack.append(scratch, o),
            .unary => |u| try stack.append(scratch, u.operand),
            .binary => |b| {
                try stack.append(scratch, b.left);
                try stack.append(scratch, b.right);
            },
            .conditional => |c| {
                try stack.append(scratch, c.condition);
                try stack.append(scratch, c.yes);
                try stack.append(scratch, c.no);
            },
            .match_expr => |m| {
                if (m.subject) |sub| try stack.append(scratch, sub);

                for (0..m.arms.len) |i| {
                    const arm = m.arms.at(i);

                    try stack.append(scratch, arm.condition);
                    try stack.append(scratch, arm.result);
                }

                try stack.append(scratch, m.fallback);
            },
            .union_value => |uv| {
                if (uv.payload) |p| try stack.append(scratch, p);
            },
            .union_match => |um| {
                try stack.append(scratch, um.subject);

                for (0..um.arms.len) |i| {
                    try stack.append(scratch, um.arms.at(i).result);
                }

                if (um.fallback) |fb| try stack.append(scratch, fb);
            },
            .call => |call_val| try stack.append(scratch, call_val.argument),
            .list_operation => |op| {
                try stack.append(scratch, op.target);
                for (op.arguments) |arg| try stack.append(scratch, arg);
            },
            .list_update => |lu| {
                try stack.append(scratch, lu.target);
                try stack.append(scratch, lu.index);
                try stack.append(scratch, lu.value);
            },
            .transform => |tr| {
                try stack.append(scratch, tr.target);
                try stack.append(scratch, tr.body);
                if (tr.initial) |init_v| try stack.append(scratch, init_v);
            },
            .task => |tk| try stack.append(scratch, tk.body),
            .parallel => |pl| {
                for (0..pl.len) |i| try stack.append(scratch, pl.at(i).task);
            },
            .iteration => |it| {
                try stack.append(scratch, it.initial);
                try stack.append(scratch, it.condition);
                try stack.append(scratch, it.body);
            },
            .none, .unit, .integer, .negative_integer, .float, .string, .boolean, .capture, .await_task, .cancel_task, .enum_value, .error_value, .store_get => {},
        }
    }

    return true;
}

fn isInChain(chain_syms: []const u32, symbol_id: u32) bool {
    for (chain_syms) |sym| {
        if (sym == symbol_id) return true;
    }

    return false;
}

const Ast = struct {
    nodes: *Storage,
    allocator: std.mem.Allocator,
    fn expr(self: Ast, value: stored.Value(node.Expression)) Lower.Error!node.ExpressionId {
        return @fromBackingInt(try self.nodes.expressions.append(self.allocator, value));
    }
    fn stmt(self: Ast, value: stored.Value(node.Statement)) Lower.Error!u32 {
        return self.nodes.statements.append(self.allocator, value);
    }
    fn decl(self: Ast, value: stored.Value(node.Declaration)) Lower.Error!u32 {
        return self.nodes.declaration_rows.append(self.allocator, value);
    }
    fn fields(self: Ast, items: []const node.Field) Lower.Error!stored.Fields {
        const start: u32 = @intCast(self.nodes.field_columns.count());

        try self.nodes.field_columns.reserve(self.allocator, items.len);
        for (items) |item| self.nodes.field_columns.append(item);

        return .{ .start = start, .len = @intCast(items.len) };
    }
    fn exprs(self: Ast, items: []const node.ExpressionId) Lower.Error![]const node.ExpressionId {
        if (items.len == 0) return &.{};

        return self.allocator.dupe(node.ExpressionId, items);
    }
    fn stdPath(self: Ast, parts: []const []const u8) Lower.Error!node.ExpressionId {
        const std_lit = try self.expr(.{ .string = "std" });
        var cur = try self.expr(.{ .builtin = .{ .name = .import, .arguments = try self.exprs(&.{std_lit}) } });

        for (parts) |part| {
            cur = try self.expr(.{ .field = .{ .target = cur, .name = part } });
        }

        return cur;
    }
    fn namedRef(self: Ast, lowering: *const Lower, name: []const u8) Lower.Error!node.ExpressionId {
        if (lowering.shared_types) {
            const abi = try self.expr(.{ .identifier = "zx_abi" });

            return self.expr(.{ .field = .{ .target = abi, .name = name } });
        }

        return self.expr(.{ .identifier = name });
    }
    fn fallible(self: Ast, lowering: *const Lower, value: node.ExpressionId) Lower.Error!node.ExpressionId {
        if (lowering.capture) |cap| {
            return self.expr(.{ .catch_value = .{
                .value = value,
                .capture = cap.name,
                .label = cap.label,
                .result = cap.failure,
            } });
        }

        return self.expr(.{ .try_value = value });
    }
};

/// Emits structured Zig AST for `ZxSlice` and `zxReserveExclusive` when the module
/// contains no `List(T)` types (so normal `growth` declarations were skipped).
pub fn emitGrowthDecls(lowering: *Lower, declarations: *blocks.DeclarationSequence.Batch, exported: bool) Lower.Error!void {
    const ast = Ast{ .nodes = lowering.builder.nodes, .allocator = lowering.allocator };
    // 1. fn ZxSlice(comptime T: type) type { return struct { ptr, len, cap, view, fromSlice }; }
    const t_ident = try ast.expr(.{ .identifier = "T" });
    const ptr_type = try ast.expr(.{ .many_pointer = t_ident });
    const mut_slice = try ast.expr(.{ .mutable_slice = t_ident });
    const const_slice = try ast.expr(.{ .const_slice = t_ident });
    const empty_obj = try ast.expr(.{ .object = .{ .type_expr = null, .fields = .{ .start = 0, .len = 0 } } });
    const empty_addr = try ast.expr(.{ .address_of = empty_obj });
    const empty_slice = try ast.expr(.{ .builtin = .{ .name = .as, .arguments = try ast.exprs(&.{ mut_slice, empty_addr }) } });
    const default_ptr = try ast.expr(.{ .field = .{ .target = empty_slice, .name = "ptr" } });
    const usize_type = try ast.expr(.{ .primitive = .usize });
    const zero = try ast.expr(.{ .integer = 0 });
    const this_type = try ast.expr(.{ .builtin = .{ .name = .This, .arguments = &.{} } });
    const opt_usize = try ast.expr(.{ .optional_type = usize_type });
    // ZxSlice.view(self: @This()) []const T
    const self_ident = try ast.expr(.{ .identifier = "self" });
    const self_ptr = try ast.expr(.{ .field = .{ .target = self_ident, .name = "ptr" } });
    const self_len = try ast.expr(.{ .field = .{ .target = self_ident, .name = "len" } });
    const view_slice = try ast.expr(.{ .slice = .{ .target = self_ptr, .start = null, .end = self_len } });
    const view_stmt_start: u32 = @intCast(ast.nodes.statements.tags.items.len);
    _ = try ast.stmt(.{ .result = view_slice });

    const view_params = try ast.fields(&.{.{ .name = "self", .value = this_type }});
    // ZxSlice.fromSlice(items: []const T, capacity: ?usize) @This()
    const items_ident = try ast.expr(.{ .identifier = "items" });
    const cap_param_ident = try ast.expr(.{ .identifier = "capacity" });
    const items_ptr = try ast.expr(.{ .field = .{ .target = items_ident, .name = "ptr" } });
    const items_len = try ast.expr(.{ .field = .{ .target = items_ident, .name = "len" } });
    const mut_ptr = try ast.expr(.{ .builtin = .{ .name = .constCast, .arguments = try ast.exprs(&.{items_ptr}) } });
    const len_zero = try ast.expr(.{ .binary = .{ .operator = .equal, .left = items_len, .right = zero } });
    const cap_or_len = try ast.expr(.{ .binary = .{ .operator = .coalesce, .left = cap_param_ident, .right = items_len } });
    const init_cap = try ast.expr(.{ .conditional = .{ .condition = len_zero, .yes = zero, .no = cap_or_len } });

    const fs_obj_fields = try ast.fields(&.{
        .{ .name = "ptr", .value = mut_ptr },
        .{ .name = "len", .value = items_len },
        .{ .name = "cap", .value = init_cap },
    });

    const fs_obj = try ast.expr(.{ .object = .{ .type_expr = null, .fields = fs_obj_fields } });
    const fs_stmt_start: u32 = @intCast(ast.nodes.statements.tags.items.len);

    _ = try ast.stmt(.{ .result = fs_obj });

    const fs_params = try ast.fields(&.{
        .{ .name = "items", .value = const_slice },
        .{ .name = "capacity", .value = opt_usize },
    });

    const slice_decls_start: u32 = @intCast(ast.nodes.declaration_rows.tags.items.len);

    _ = try ast.decl(.{ .function = .{
        .name = "view",
        .parameters = view_params,
        .return_type = const_slice,
        .body = .{ .start = view_stmt_start, .len = 1 },
        .exported = true,
        .abi_export = false,
        .inlined = false,
        .calling_convention = null,
    } });

    _ = try ast.decl(.{ .function = .{
        .name = "fromSlice",
        .parameters = fs_params,
        .return_type = this_type,
        .body = .{ .start = fs_stmt_start, .len = 1 },
        .exported = true,
        .abi_export = false,
        .inlined = false,
        .calling_convention = null,
    } });

    const slice_fields = try ast.fields(&.{
        .{ .name = "ptr", .value = ptr_type, .default_value = default_ptr },
        .{ .name = "len", .value = usize_type, .default_value = zero },
        .{ .name = "cap", .value = usize_type, .default_value = zero },
    });

    const slice_container = try ast.expr(.{ .container_type = .{
        .fields = slice_fields,
        .declarations = .{ .start = slice_decls_start, .len = 2 },
    } });

    const zx_slice_body_start: u32 = @intCast(ast.nodes.statements.tags.items.len);

    _ = try ast.stmt(.{ .result = slice_container });

    const type_prim = try ast.expr(.{ .primitive = .type });
    const zx_slice_params = try ast.fields(&.{.{ .name = "T", .value = type_prim, .comptime_parameter = true }});
    const start: u32 = @intCast(ast.nodes.declaration_rows.tags.items.len);

    _ = try ast.decl(.{ .function = .{
        .name = "ZxSlice",
        .parameters = zx_slice_params,
        .return_type = type_prim,
        .body = .{ .start = zx_slice_body_start, .len = 1 },
        .exported = exported,
        .abi_export = false,
        .inlined = false,
        .calling_convention = null,
    } });

    // 2. fn zxReserveExclusive(comptime T: type, allocator: Allocator, list: anytype, count: usize, comptime frontier: bool, minimum: usize) error{OutOfMemory}!@TypeOf(list)
    const alloc_type = try ast.stdPath(&.{ "mem", "Allocator" });
    const anytype_prim = try ast.expr(.{ .primitive = .@"anytype" });
    const bool_prim = try ast.expr(.{ .primitive = .bool });
    const alloc_id = try ast.expr(.{ .identifier = "allocator" });
    const list_id = try ast.expr(.{ .identifier = "list" });
    const count_id = try ast.expr(.{ .identifier = "count" });
    const frontier_id = try ast.expr(.{ .identifier = "frontier" });
    const min_id = try ast.expr(.{ .identifier = "minimum" });
    const list_ptr = try ast.expr(.{ .field = .{ .target = list_id, .name = "ptr" } });
    const list_len = try ast.expr(.{ .field = .{ .target = list_id, .name = "len" } });
    const list_cap = try ast.expr(.{ .field = .{ .target = list_id, .name = "cap" } });
    const cur_cap_val = try ast.expr(.{ .conditional = .{ .condition = frontier_id, .yes = list_cap, .no = zero } });
    const cur_cap_id = try ast.expr(.{ .identifier = "current_cap" });
    const needed_val = try ast.expr(.{ .builtin = .{ .name = .max, .arguments = try ast.exprs(&.{ count_id, min_id }) } });
    // Fast path return: if (current_cap != 0 and @max(count, minimum) <= current_cap) return .{ .ptr = list.ptr, .len = count, .cap = current_cap };
    const cap_nz = try ast.expr(.{ .binary = .{ .operator = .not_equal, .left = cur_cap_id, .right = zero } });
    const cap_enough = try ast.expr(.{ .binary = .{ .operator = .less_equal, .left = needed_val, .right = cur_cap_id } });
    const fast_cond = try ast.expr(.{ .binary = .{ .operator = .logical_and, .left = cap_nz, .right = cap_enough } });

    const fast_fields = try ast.fields(&.{
        .{ .name = "ptr", .value = list_ptr },
        .{ .name = "len", .value = count_id },
        .{ .name = "cap", .value = cur_cap_id },
    });

    const fast_ret_obj = try ast.expr(.{ .object = .{ .type_expr = null, .fields = fast_fields } });
    const fast_yes_start: u32 = @intCast(ast.nodes.statements.tags.items.len);
    _ = try ast.stmt(.{ .result = fast_ret_obj });
    // Empty return: if (@max(count, minimum) == 0) return .{};
    const empty_cond = try ast.expr(.{ .binary = .{ .operator = .equal, .left = needed_val, .right = zero } });
    const empty_ret_yes_start: u32 = @intCast(ast.nodes.statements.tags.items.len);
    _ = try ast.stmt(.{ .result = empty_obj });
    // Growth calculation: const new_cap = @max(@max(count, minimum), (std.math.add(usize, current_cap, current_cap / 2) catch return error.OutOfMemory), 8);
    const half_cap = try ast.expr(.{ .binary = .{ .operator = .divide, .left = cur_cap_id, .right = try ast.expr(.{ .integer = 2 }) } });
    const math_add = try ast.stdPath(&.{ "math", "add" });
    const add_call = try ast.expr(.{ .call = .{ .callee = math_add, .arguments = try ast.exprs(&.{ usize_type, cur_cap_id, half_cap }) } });
    const oom_label = "oom_fail";
    const oom_ret_stmt_start: u32 = @intCast(ast.nodes.statements.tags.items.len);

    _ = try ast.stmt(.{ .result = try ast.expr(.{ .error_value = "OutOfMemory" }) });

    const add_catch = try ast.expr(.{ .catch_scope = .{
        .value = add_call,
        .capture = null,
        .body = .{ .start = oom_ret_stmt_start, .len = 1 },
    } });

    const min_cap_eight = try ast.expr(.{ .integer = 8 });
    const new_cap_expr = try ast.expr(.{ .builtin = .{ .name = .max, .arguments = try ast.exprs(&.{ needed_val, add_catch, min_cap_eight }) } });
    const new_cap_id = try ast.expr(.{ .identifier = "new_cap" });
    // In-place remap branch: if (current_cap != 0) { if (allocator.remap(list.ptr[0..current_cap], new_cap)) |remapped| return .{ .ptr = remapped.ptr, .len = count, .cap = remapped.len }; }
    const old_slice = try ast.expr(.{ .slice = .{ .target = list_ptr, .start = zero, .end = cur_cap_id } });
    const remap_fn = try ast.expr(.{ .field = .{ .target = alloc_id, .name = "remap" } });
    const remap_call = try ast.expr(.{ .call = .{ .callee = remap_fn, .arguments = try ast.exprs(&.{ old_slice, new_cap_id }) } });
    const rem_id = try ast.expr(.{ .identifier = "remapped" });
    const rem_ptr = try ast.expr(.{ .field = .{ .target = rem_id, .name = "ptr" } });
    const rem_len = try ast.expr(.{ .field = .{ .target = rem_id, .name = "len" } });

    const rem_fields = try ast.fields(&.{
        .{ .name = "ptr", .value = rem_ptr },
        .{ .name = "len", .value = count_id },
        .{ .name = "cap", .value = rem_len },
    });

    const rem_yes_start: u32 = @intCast(ast.nodes.statements.tags.items.len);

    _ = try ast.stmt(.{ .result = try ast.expr(.{ .object = .{ .type_expr = null, .fields = rem_fields } }) });

    const outer_rem_yes_start: u32 = @intCast(ast.nodes.statements.tags.items.len);

    _ = try ast.stmt(.{ .branch = .{
        .condition = remap_call,
        .capture = "remapped",
        .yes = .{ .start = rem_yes_start, .len = 1 },
        .no = .{ .start = 0, .len = 0 },
    } });

    // Fresh allocation + copy existing prefix + free old exclusive buffer
    const alloc_fn = try ast.expr(.{ .field = .{ .target = alloc_id, .name = "alloc" } });
    const alloc_call = try ast.expr(.{ .call = .{ .callee = alloc_fn, .arguments = try ast.exprs(&.{ t_ident, new_cap_id }) } });
    const try_alloc = try ast.expr(.{ .try_value = alloc_call });
    const buf_id = try ast.expr(.{ .identifier = "buffer" });
    const len_nz = try ast.expr(.{ .binary = .{ .operator = .not_equal, .left = list_len, .right = zero } });
    const dst_slice = try ast.expr(.{ .slice = .{ .target = buf_id, .start = zero, .end = list_len } });
    const src_slice = try ast.expr(.{ .slice = .{ .target = list_ptr, .start = zero, .end = list_len } });
    const memcpy_expr = try ast.expr(.{ .builtin = .{ .name = .memcpy, .arguments = try ast.exprs(&.{ dst_slice, src_slice }) } });
    const copy_yes_start: u32 = @intCast(ast.nodes.statements.tags.items.len);
    _ = try ast.stmt(.{ .expression = memcpy_expr });

    const free_fn = try ast.expr(.{ .field = .{ .target = alloc_id, .name = "free" } });
    const free_call = try ast.expr(.{ .call = .{ .callee = free_fn, .arguments = try ast.exprs(&.{old_slice}) } });
    const free_yes_start: u32 = @intCast(ast.nodes.statements.tags.items.len);

    _ = try ast.stmt(.{ .expression = free_call });

    const final_buf_ptr = try ast.expr(.{ .field = .{ .target = buf_id, .name = "ptr" } });

    const final_fields = try ast.fields(&.{
        .{ .name = "ptr", .value = final_buf_ptr },
        .{ .name = "len", .value = count_id },
        .{ .name = "cap", .value = new_cap_id },
    });

    const final_ret = try ast.expr(.{ .object = .{ .type_expr = null, .fields = final_fields } });

    _ = oom_label;

    const re_body_start: u32 = @intCast(ast.nodes.statements.tags.items.len);
    _ = try ast.stmt(.{ .constant = .{ .name = "current_cap", .value = cur_cap_val } });
    _ = try ast.stmt(.{ .branch = .{ .condition = fast_cond, .yes = .{ .start = fast_yes_start, .len = 1 }, .no = .{ .start = 0, .len = 0 } } });
    _ = try ast.stmt(.{ .branch = .{ .condition = empty_cond, .yes = .{ .start = empty_ret_yes_start, .len = 1 }, .no = .{ .start = 0, .len = 0 } } });
    _ = try ast.stmt(.{ .constant = .{ .name = "new_cap", .value = new_cap_expr } });
    _ = try ast.stmt(.{ .branch = .{ .condition = cap_nz, .yes = .{ .start = outer_rem_yes_start, .len = 1 }, .no = .{ .start = 0, .len = 0 } } });
    _ = try ast.stmt(.{ .constant = .{ .name = "buffer", .value = try_alloc } });
    _ = try ast.stmt(.{ .branch = .{ .condition = len_nz, .yes = .{ .start = copy_yes_start, .len = 1 }, .no = .{ .start = 0, .len = 0 } } });
    _ = try ast.stmt(.{ .branch = .{ .condition = cap_nz, .yes = .{ .start = free_yes_start, .len = 1 }, .no = .{ .start = 0, .len = 0 } } });
    _ = try ast.stmt(.{ .result = final_ret });

    const re_body_len: u32 = @as(u32, @intCast(ast.nodes.statements.tags.items.len)) - re_body_start;

    const re_params = try ast.fields(&.{
        .{ .name = "T", .value = type_prim, .comptime_parameter = true },
        .{ .name = "allocator", .value = alloc_type },
        .{ .name = "list", .value = anytype_prim },
        .{ .name = "count", .value = usize_type },
        .{ .name = "frontier", .value = bool_prim, .comptime_parameter = true },
        .{ .name = "minimum", .value = usize_type },
    });

    const list_typeof = try ast.expr(.{ .builtin = .{ .name = .TypeOf, .arguments = try ast.exprs(&.{list_id}) } });
    const re_err_set = try ast.expr(.{ .error_set = &.{"OutOfMemory"} });
    const re_ret_type = try ast.expr(.{ .error_union = .{ .payload = list_typeof, .errors = &.{"OutOfMemory"} } });

    _ = re_err_set;

    _ = try ast.decl(.{ .function = .{
        .name = "zxReserveExclusive",
        .parameters = re_params,
        .return_type = re_ret_type,
        .body = .{ .start = re_body_start, .len = re_body_len },
        .exported = exported,
        .abi_export = false,
        .inlined = false,
        .calling_convention = null,
    } });

    const count: u32 = @intCast(ast.nodes.declaration_rows.tags.items.len - start);

    try declarations.spans.append(.{ .start = start, .len = count });
}

/// Lowers `s.acc = `${s.acc}${suffix...}`` inside an exclusive loop body into an in-place
/// `zxReserveExclusive(u8, allocator, ...)` capacity growth + `@memcpy` suffix append.
pub fn emitTemplateAppend(lowering: *Lower, id: ir.ExprId, active: *ActiveLoop, match: TemplateMatch) Lower.Error!node.ExpressionId {
    active.used = true;
    lowering.uses_allocator = true;

    const row = lowering.program.expression(id);
    const items = row.value.template;
    const ast = Ast{ .nodes = lowering.builder.nodes, .allocator = lowering.allocator };

    // Collect and lower suffix items BEFORE opening our contiguous block statements.
    const SuffixItem = struct {
        scalar: ir.Scalar,
        expr_id: node.ExpressionId,
    };

    var suffix_items = std.ArrayList(SuffixItem).empty;

    for (items[match.first_non_empty + 1 ..]) |item| {
        if (isEmptyStringLiteral(lowering.program, item)) continue;

        const lowered_item = try lowering.expr(item);
        const scalar = lowering.program.typeOf(lowering.program.expression(item).type_id).scalar;

        try suffix_items.append(lowering.allocator, .{ .scalar = scalar, .expr_id = lowered_item });
    }

    const slot = match.buf_slot;
    const buf_name = active.buf_names[slot];
    const init_name = active.init_names[slot];
    const state_name = lowering.names[active.state_symbol];
    const field_name = lowering.program.types.get(@fromBackingInt(lowering.program.symbols.types[active.state_symbol])).object.at(match.field_index).name;
    const block_serial = lowering.serial;
    lowering.serial += 1;
    const block_label = try std.fmt.allocPrint(lowering.allocator, "zx_str_append_{d}", .{block_serial});
    // 1. Lazy one-time initialization on iteration 1:
    //    if (!zx_str_init_S) { zx_str_buf_S = ZxSlice(u8).fromSlice((state_N).field, 0); zx_str_init_S = true; }
    const buf_ident = try ast.expr(.{ .identifier = buf_name });
    const init_ident = try ast.expr(.{ .identifier = init_name });
    const u8_prim = try ast.expr(.{ .primitive = .u8 });

    const slice_ctor = try ast.expr(.{ .call = .{
        .callee = try ast.namedRef(lowering, "ZxSlice"),
        .arguments = try ast.exprs(&.{u8_prim}),
    } });

    const from_slice_fn = try ast.expr(.{ .field = .{ .target = slice_ctor, .name = "fromSlice" } });
    const state_ident = try ast.expr(.{ .identifier = state_name });
    const state_field = try ast.expr(.{ .field = .{ .target = state_ident, .name = field_name } });
    const zero = try ast.expr(.{ .integer = 0 });
    const seeded = try ast.expr(.{ .call = .{ .callee = from_slice_fn, .arguments = try ast.exprs(&.{ state_field, zero }) } });
    const init_yes_start: u32 = @intCast(ast.nodes.statements.tags.items.len);
    _ = try ast.stmt(.{ .assignment = .{ .target = buf_ident, .value = seeded } });
    _ = try ast.stmt(.{ .assignment = .{ .target = init_ident, .value = try ast.expr(.{ .boolean = true }) } });
    const not_init = try ast.expr(.{ .unary = .{ .operator = .not, .operand = init_ident } });
    // Format integer pieces in pre-order (declaration of digit buffers before binding piece names).
    const piece_names = try lowering.allocator.alloc([]const u8, suffix_items.items.len);
    const digit_names = try lowering.allocator.alloc(?[]const u8, suffix_items.items.len);
    const len_exprs = try lowering.allocator.alloc(node.ExpressionId, suffix_items.items.len);

    for (suffix_items.items, 0..) |_, s_idx| {
        const p_serial = lowering.serial;

        lowering.serial += 1;
        piece_names[s_idx] = try std.fmt.allocPrint(lowering.allocator, "zx_str_piece_{d}", .{p_serial});

        digit_names[s_idx] = switch (suffix_items.items[s_idx].scalar) {
            .string, .bool, .f32, .f64 => null,
            else => try std.fmt.allocPrint(lowering.allocator, "zx_str_digits_{d}", .{p_serial}),
        };
    }

    // Build AST expressions for old_len, piece formatting, total_len, zxReserveExclusive, and view.
    const old_len_name = try std.fmt.allocPrint(lowering.allocator, "zx_str_old_{d}", .{block_serial});
    const new_len_name = try std.fmt.allocPrint(lowering.allocator, "zx_str_new_{d}", .{block_serial});
    const old_len_ident = try ast.expr(.{ .identifier = old_len_name });
    const new_len_ident = try ast.expr(.{ .identifier = new_len_name });
    const buf_len = try ast.expr(.{ .field = .{ .target = buf_ident, .name = "len" } });
    const stmt_start: u32 = @intCast(ast.nodes.statements.tags.items.len);

    _ = try ast.stmt(.{ .branch = .{
        .condition = not_init,
        .yes = .{ .start = init_yes_start, .len = 2 },
        .no = .{ .start = 0, .len = 0 },
    } });

    for (suffix_items.items, 0..) |suffix, s_idx| {
        const p_val = switch (suffix.scalar) {
            .string => suffix.expr_id,
            .bool => blk: {
                const const_u8_slice = try ast.expr(.{ .const_slice = u8_prim });
                const true_lit = try ast.expr(.{ .builtin = .{ .name = .as, .arguments = try ast.exprs(&.{ const_u8_slice, try ast.expr(.{ .string = "true" }) }) } });
                const false_lit = try ast.expr(.{ .builtin = .{ .name = .as, .arguments = try ast.exprs(&.{ const_u8_slice, try ast.expr(.{ .string = "false" }) }) } });

                break :blk try ast.expr(.{ .conditional = .{ .condition = suffix.expr_id, .yes = true_lit, .no = false_lit } });
            },
            .f32, .f64 => blk: {
                const alloc_ident = try ast.expr(.{ .identifier = "allocator" });
                const fmt_str = try ast.expr(.{ .string = "{d}" });
                const arg_tuple = try ast.expr(.{ .tuple = try ast.exprs(&.{suffix.expr_id}) });
                const alloc_print = try ast.stdPath(&.{ "fmt", "allocPrint" });
                const call = try ast.expr(.{ .call = .{ .callee = alloc_print, .arguments = try ast.exprs(&.{ alloc_ident, fmt_str, arg_tuple }) } });

                break :blk try ast.fallible(lowering, call);
            },
            else => blk: {
                const d_name = digit_names[s_idx].?;
                const arr_type = try ast.expr(.{ .fixed_array_type = .{ .length = try ast.expr(.{ .integer = 32 }), .element = u8_prim } });

                _ = try ast.stmt(.{ .variable = .{ .name = d_name, .type_expr = arr_type, .value = try ast.expr(.undefined_value) } });
                const d_ident = try ast.expr(.{ .identifier = d_name });
                const d_addr = try ast.expr(.{ .address_of = d_ident });
                const radix = try ast.expr(.{ .integer = 10 });
                const lower_lit = try ast.expr(.{ .enum_literal = "lower" });
                const empty_opts = try ast.expr(.{ .object = .{ .type_expr = null, .fields = .{ .start = 0, .len = 0 } } });
                const print_int = try ast.stdPath(&.{ "fmt", "printInt" });
                const p_len = try ast.expr(.{ .call = .{ .callee = print_int, .arguments = try ast.exprs(&.{ d_addr, suffix.expr_id, radix, lower_lit, empty_opts }) } });

                break :blk try ast.expr(.{ .slice = .{ .target = d_ident, .start = zero, .end = p_len } });
            },
        };

        _ = try ast.stmt(.{ .constant = .{ .name = piece_names[s_idx], .value = p_val } });

        const p_ident = try ast.expr(.{ .identifier = piece_names[s_idx] });

        len_exprs[s_idx] = try ast.expr(.{ .field = .{ .target = p_ident, .name = "len" } });
    }

    _ = try ast.stmt(.{ .constant = .{ .name = old_len_name, .value = buf_len } });

    var total_len = old_len_ident;

    for (len_exprs) |len_e| {
        total_len = try ast.expr(.{ .binary = .{ .operator = .add, .left = total_len, .right = len_e } });
    }

    _ = try ast.stmt(.{ .constant = .{ .name = new_len_name, .value = total_len } });

    // zx_str_buf_S = try zxReserveExclusive(u8, allocator, zx_str_buf_S, new_len, true, 0);
    const reserve_fn = try ast.namedRef(lowering, "zxReserveExclusive");
    const alloc_ident = try ast.expr(.{ .identifier = "allocator" });

    const reserve_call = try ast.expr(.{ .call = .{
        .callee = reserve_fn,
        .arguments = try ast.exprs(&.{ u8_prim, alloc_ident, buf_ident, new_len_ident, try ast.expr(.{ .boolean = true }), zero }),
    } });

    const grown = try ast.fallible(lowering, reserve_call);

    _ = try ast.stmt(.{ .assignment = .{ .target = buf_ident, .value = grown } });

    // @memcpy(((zx_str_buf_S).ptr)[off .. off + (piece).len], piece);
    const buf_ptr = try ast.expr(.{ .field = .{ .target = buf_ident, .name = "ptr" } });
    var cursor = old_len_ident;

    for (piece_names, len_exprs) |p_name, len_e| {
        const end_expr = try ast.expr(.{ .binary = .{ .operator = .add, .left = cursor, .right = len_e } });
        const dst = try ast.expr(.{ .slice = .{ .target = buf_ptr, .start = cursor, .end = end_expr } });
        const p_ident = try ast.expr(.{ .identifier = p_name });
        const copy_expr = try ast.expr(.{ .builtin = .{ .name = .memcpy, .arguments = try ast.exprs(&.{ dst, p_ident }) } });

        _ = try ast.stmt(.{ .expression = copy_expr });
        cursor = end_expr;
    }

    const view_fn = try ast.expr(.{ .field = .{ .target = buf_ident, .name = "view" } });
    const view_call = try ast.expr(.{ .call = .{ .callee = view_fn, .arguments = &.{} } });

    _ = try ast.stmt(.{ .break_value = .{ .label = block_label, .value = view_call } });

    const stmt_len: u32 = @as(u32, @intCast(ast.nodes.statements.tags.items.len)) - stmt_start;

    return ast.expr(.{ .block = .{ .label = block_label, .statements = .{ .start = stmt_start, .len = stmt_len } } });
}

/// Wraps `loop_expr` in a labeled block holding `var zx_str_buf_S: ZxSlice(u8)` and `var zx_str_init_S: bool`.
pub fn wrapLoopBuffers(lowering: *Lower, active: *const ActiveLoop, loop_expr: node.ExpressionId) Lower.Error!node.ExpressionId {
    const ast = Ast{ .nodes = lowering.builder.nodes, .allocator = lowering.allocator };
    const wrap_serial = lowering.serial;
    lowering.serial += 1;
    const wrap_label = try std.fmt.allocPrint(lowering.allocator, "zx_str_wrap_{d}", .{wrap_serial});
    const u8_prim = try ast.expr(.{ .primitive = .u8 });
    const bool_prim = try ast.expr(.{ .primitive = .bool });

    const slice_ctor = try ast.expr(.{ .call = .{
        .callee = try ast.namedRef(lowering, "ZxSlice"),
        .arguments = try ast.exprs(&.{u8_prim}),
    } });

    const from_slice_fn = try ast.expr(.{ .field = .{ .target = slice_ctor, .name = "fromSlice" } });
    const const_u8_slice = try ast.expr(.{ .const_slice = u8_prim });
    const empty_cast = try ast.expr(.{ .builtin = .{ .name = .as, .arguments = try ast.exprs(&.{ const_u8_slice, try ast.expr(.{ .string = "" }) }) } });
    const zero = try ast.expr(.{ .integer = 0 });
    const empty_zx_slice = try ast.expr(.{ .call = .{ .callee = from_slice_fn, .arguments = try ast.exprs(&.{ empty_cast, zero }) } });
    const false_lit = try ast.expr(.{ .boolean = false });
    const stmt_start: u32 = @intCast(ast.nodes.statements.tags.items.len);

    for (active.buf_names, active.init_names) |buf_name, init_name| {
        _ = try ast.stmt(.{ .variable = .{ .name = buf_name, .type_expr = slice_ctor, .value = empty_zx_slice } });
        _ = try ast.stmt(.{ .variable = .{ .name = init_name, .type_expr = bool_prim, .value = false_lit } });
    }

    _ = try ast.stmt(.{ .break_value = .{ .label = wrap_label, .value = loop_expr } });

    const stmt_len: u32 = @as(u32, @intCast(ast.nodes.statements.tags.items.len)) - stmt_start;

    return ast.expr(.{ .block = .{ .label = wrap_label, .statements = .{ .start = stmt_start, .len = stmt_len } } });
}
