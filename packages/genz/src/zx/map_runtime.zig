const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const node = @import("../node.zig");
const stored = @import("../node/stored.zig");
const Storage = @import("../node/storage.zig");
const blocks = @import("../node/blocks.zig");
const Lower = @import("lower.zig");
const Uniqueness = @import("uniqueness/root.zig");

/// Returns true when `program.types` contains at least one `.map` or `.set` type.
pub fn programHasMaps(program: ir.Program) bool {
    const map_code: u8 = @intFromEnum(ir.TypeTable.Rows.Kind.map);
    const set_code: u8 = @intFromEnum(ir.TypeTable.Rows.Kind.set);

    for (program.types.kinds) |kind_code| {
        if (kind_code == map_code or kind_code == set_code) return true;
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
    fn ident(self: Ast, name: []const u8) Lower.Error!node.ExpressionId {
        return self.expr(.{ .identifier = name });
    }

    fn prim(self: Ast, p: @FieldType(node.Expression, "primitive")) Lower.Error!node.ExpressionId {
        return self.expr(.{ .primitive = p });
    }
    fn intLit(self: Ast, value: u64) Lower.Error!node.ExpressionId {
        return self.expr(.{ .integer = value });
    }
    fn fld(self: Ast, target: node.ExpressionId, name: []const u8) Lower.Error!node.ExpressionId {
        return self.expr(.{ .field = .{ .target = target, .name = name } });
    }
    fn idx(self: Ast, target: node.ExpressionId, index: node.ExpressionId) Lower.Error!node.ExpressionId {
        return self.expr(.{ .index = .{ .target = target, .index = index } });
    }
    fn slc(self: Ast, target: node.ExpressionId, start: ?node.ExpressionId, end: ?node.ExpressionId) Lower.Error!node.ExpressionId {
        return self.expr(.{ .slice = .{ .target = target, .start = start, .end = end } });
    }
    fn callExpr(self: Ast, callee: node.ExpressionId, args: []const node.ExpressionId) Lower.Error!node.ExpressionId {
        return self.expr(.{ .call = .{ .callee = callee, .arguments = try self.exprs(args) } });
    }

    fn builtinExpr(self: Ast, name: @FieldType(@FieldType(node.Expression, "builtin"), "name"), args: []const node.ExpressionId) Lower.Error!node.ExpressionId {
        return self.expr(.{ .builtin = .{ .name = name, .arguments = try self.exprs(args) } });
    }
    fn bin(self: Ast, op: node.BinaryOperator, left: node.ExpressionId, right: node.ExpressionId) Lower.Error!node.ExpressionId {
        return self.expr(.{ .binary = .{ .operator = op, .left = left, .right = right } });
    }
    fn asType(self: Ast, ty: node.ExpressionId, val: node.ExpressionId) Lower.Error!node.ExpressionId {
        return self.builtinExpr(.as, &.{ ty, val });
    }
    fn intCast(self: Ast, val: node.ExpressionId) Lower.Error!node.ExpressionId {
        return self.builtinExpr(.intCast, &.{val});
    }
    fn comptimeExpr(self: Ast, val: node.ExpressionId) Lower.Error!node.ExpressionId {
        return self.expr(.{ .comptime_value = val });
    }
    fn stdPath(self: Ast, parts: []const []const u8) Lower.Error!node.ExpressionId {
        const std_lit = try self.expr(.{ .string = "std" });
        var cur = try self.builtinExpr(.import, &.{std_lit});

        for (parts) |part| {
            cur = try self.fld(cur, part);
        }

        return cur;
    }
    fn namedRef(self: Ast, lowering: *const Lower, name: []const u8) Lower.Error!node.ExpressionId {
        if (lowering.shared_types) {
            const abi = try self.ident("zx_abi");

            return self.fld(abi, name);
        }

        return self.ident(name);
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
    fn addStmtRange(self: Ast, start_len: usize) node.Block {
        const end_len = self.nodes.statements.tags.items.len;

        return .{ .start = @intCast(start_len), .len = @intCast(end_len - start_len) };
    }
    fn emptyPtrExpr(self: Ast, elem_type: node.ExpressionId) Lower.Error!node.ExpressionId {
        const mut_slice = try self.expr(.{ .mutable_slice = elem_type });
        const empty_obj = try self.expr(.{ .object = .{ .type_expr = null, .fields = .{ .start = 0, .len = 0 } } });
        const empty_addr = try self.expr(.{ .address_of = empty_obj });
        const empty_slice = try self.asType(mut_slice, empty_addr);

        return self.fld(empty_slice, "ptr");
    }
};

/// Emits structured Zig AST declarations for `ZxMap` and `ZxSet` when `!shared_types`
/// and the program contains `.map` or `.set` types.
pub fn emitMapDecls(lowering: *Lower, declarations: *blocks.DeclarationSequence.Batch, exported: bool) Lower.Error!void {
    const ast = Ast{ .nodes = lowering.builder.nodes, .allocator = lowering.allocator };
    // Build ZxMap container_type first (inner decls contiguous, then container_type & body stmt)
    const map_container = try buildZxMapContainer(ast);
    const map_body_start = ast.nodes.statements.tags.items.len;

    _ = try ast.stmt(.{ .result = map_container });

    const map_body = ast.addStmtRange(map_body_start);

    const map_params = try ast.fields(&.{
        .{ .name = "K", .value = try ast.prim(.type), .comptime_parameter = true },
        .{ .name = "V", .value = try ast.prim(.type), .comptime_parameter = true },
    });

    // Build ZxSet container_type second (inner decls contiguous, then container_type & body stmt)
    const set_container = try buildZxSetContainer(ast);
    const set_body_start = ast.nodes.statements.tags.items.len;

    _ = try ast.stmt(.{ .result = set_container });

    const set_body = ast.addStmtRange(set_body_start);

    const set_params = try ast.fields(&.{
        .{ .name = "K", .value = try ast.prim(.type), .comptime_parameter = true },
    });

    const type_prim = try ast.prim(.type);
    const top_start: u32 = @intCast(ast.nodes.declaration_rows.tags.items.len);

    _ = try ast.decl(.{ .function = .{
        .name = "ZxMap",
        .parameters = map_params,
        .return_type = type_prim,
        .body = map_body,
        .exported = exported,
        .abi_export = false,
        .inlined = false,
        .calling_convention = null,
    } });

    _ = try ast.decl(.{ .function = .{
        .name = "ZxSet",
        .parameters = set_params,
        .return_type = type_prim,
        .body = set_body,
        .exported = exported,
        .abi_export = false,
        .inlined = false,
        .calling_convention = null,
    } });

    try declarations.spans.append(.{ .start = top_start, .len = 2 });
}

fn buildZxMapContainer(ast: Ast) Lower.Error!node.ExpressionId {
    const k_ident = try ast.ident("K");
    const v_ident = try ast.ident("V");
    const entry_ident = try ast.ident("Entry");
    const u8_prim = try ast.prim(.u8);
    const u32_prim = try ast.prim(.u32);

    // Pre-build Entry struct type and field default pointer expressions BEFORE opening contiguous inner declarations.
    const entry_fields = try ast.fields(&.{
        .{ .name = "key", .value = k_ident },
        .{ .name = "val", .value = v_ident },
    });

    const entry_struct = try ast.expr(.{ .struct_type = entry_fields });
    // Pre-build all inner function parameter/body expressions/statements before appending to declaration_rows.
    // Note: in node.Storage, function declarations hold Block { start, len } and Stored.Fields { start, len },
    // so building each function's statements + params before appending the next declaration is safe as long as
    // all declaration_rows for ZxMap are appended contiguously without other declaration_rows in between!
    const map_decls_start: u32 = @intCast(ast.nodes.declaration_rows.tags.items.len);
    var decl_count: u32 = 0;
    _ = try ast.decl(.{ .constant = .{ .name = "Entry", .value = entry_struct, .exported = true } });
    decl_count += 1;

    try emitH2Fn(ast);

    decl_count += 1;

    try emitHashStructFieldsFn(ast);

    decl_count += 1;

    try emitHashIntoFn(ast);

    decl_count += 1;

    try emitHashKeyFn(ast);

    decl_count += 1;

    try emitEqlStructFieldsFn(ast);

    decl_count += 1;

    try emitEqlAnyFn(ast);

    decl_count += 1;

    try emitEqlKeyFn(ast);

    decl_count += 1;

    try emitFindBucketFn(ast);

    decl_count += 1;

    try emitRehashBucketsFn(ast);

    decl_count += 1;

    try emitSizeFn(ast);

    decl_count += 1;

    try emitGetFn(ast);

    decl_count += 1;

    try emitHasFn(ast);

    decl_count += 1;

    try emitSetFn(ast);

    decl_count += 1;

    try emitDeleteFn(ast);

    decl_count += 1;

    try emitPromoteEpochFn(ast);

    decl_count += 1;

    const zero = try ast.intLit(0);
    const entries_ptr_type = try ast.expr(.{ .many_pointer = entry_ident });
    const ctrl_ptr_type = try ast.expr(.{ .many_pointer = u8_prim });
    const slots_ptr_type = try ast.expr(.{ .many_pointer = u32_prim });

    const map_fields = try ast.fields(&.{
        .{ .name = "entries", .value = entries_ptr_type, .default_value = try ast.emptyPtrExpr(entry_ident) },
        .{ .name = "len", .value = u32_prim, .default_value = zero },
        .{ .name = "cap", .value = u32_prim, .default_value = zero },
        .{ .name = "ctrl", .value = ctrl_ptr_type, .default_value = try ast.emptyPtrExpr(u8_prim) },
        .{ .name = "slots", .value = slots_ptr_type, .default_value = try ast.emptyPtrExpr(u32_prim) },
        .{ .name = "bucket_mask", .value = u32_prim, .default_value = zero },
    });

    return ast.expr(.{ .container_type = .{
        .fields = map_fields,
        .declarations = .{ .start = map_decls_start, .len = decl_count },
    } });
}

fn emitH2Fn(ast: Ast) Lower.Error!void {
    const h_id = try ast.ident("h");
    const u8_prim = try ast.prim(.u8);
    const u64_prim = try ast.prim(.u64);
    const shift57 = try ast.intLit(144115188075855872);
    const mod128 = try ast.intLit(128);
    const div_val = try ast.builtinExpr(.divTrunc, &.{ h_id, shift57 });
    const rem_val = try ast.builtinExpr(.rem, &.{ div_val, mod128 });
    const cast_val = try ast.asType(u8_prim, try ast.intCast(rem_val));
    const tag_val = try ast.bin(.add, mod128, cast_val);
    const body_start = ast.nodes.statements.tags.items.len;
    _ = try ast.stmt(.{ .result = tag_val });

    const params = try ast.fields(&.{.{ .name = "h", .value = u64_prim }});

    _ = try ast.decl(.{ .function = .{
        .name = "h2",
        .parameters = params,
        .return_type = u8_prim,
        .body = ast.addStmtRange(body_start),
        .exported = false,
        .abi_export = false,
        .inlined = false,
        .calling_convention = null,
    } });
}

fn emitHashStructFieldsFn(ast: Ast) Lower.Error!void {
    const t_id = try ast.ident("T");
    const idx_id = try ast.ident("idx");
    const hasher_id = try ast.ident("hasher");
    const val_id = try ast.ident("val");
    const type_prim = try ast.prim(.type);
    const usize_prim = try ast.prim(.usize);
    const void_prim = try ast.prim(.void);
    const wyhash_ty = try ast.stdPath(&.{ "hash", "Wyhash" });
    const wyhash_ptr = try ast.expr(.{ .pointer = wyhash_ty });
    const ti = try ast.builtinExpr(.typeInfo, &.{t_id});
    const ti_struct = try ast.fld(ti, "struct");
    const struct_fields = try ast.fld(ti_struct, "field_names");
    const fields_len = try ast.fld(struct_fields, "len");
    const cond = try ast.comptimeExpr(try ast.bin(.less, idx_id, fields_len));
    const fname = try ast.idx(struct_fields, idx_id);
    const f_val = try ast.builtinExpr(.field, &.{ val_id, fname });
    const call_hash = try ast.callExpr(try ast.ident("hashInto"), &.{ hasher_id, f_val });
    const next_idx = try ast.bin(.add, idx_id, try ast.intLit(1));
    const call_next = try ast.callExpr(try ast.ident("hashStructFields"), &.{ t_id, next_idx, hasher_id, val_id });
    const yes_start = ast.nodes.statements.tags.items.len;
    _ = try ast.stmt(.{ .expression = call_hash });
    _ = try ast.stmt(.{ .expression = call_next });
    const yes_block = ast.addStmtRange(yes_start);
    const body_start = ast.nodes.statements.tags.items.len;

    _ = try ast.stmt(.{ .branch = .{ .condition = cond, .yes = yes_block, .no = .{} } });

    const params = try ast.fields(&.{
        .{ .name = "T", .value = type_prim, .comptime_parameter = true },
        .{ .name = "idx", .value = usize_prim, .comptime_parameter = true },
        .{ .name = "hasher", .value = wyhash_ptr },
        .{ .name = "val", .value = t_id },
    });

    _ = try ast.decl(.{ .function = .{
        .name = "hashStructFields",
        .parameters = params,
        .return_type = void_prim,
        .body = ast.addStmtRange(body_start),
        .exported = false,
        .abi_export = false,
        .inlined = false,
        .calling_convention = null,
    } });
}

fn emitHashIntoFn(ast: Ast) Lower.Error!void {
    const hasher_id = try ast.ident("hasher");
    const key_id = try ast.ident("key");
    const void_prim = try ast.prim(.void);
    const anytype_prim = try ast.prim(.@"anytype");
    const u8_prim = try ast.prim(.u8);
    const u64_prim = try ast.prim(.u64);
    const usize_prim = try ast.prim(.usize);
    const zero = try ast.intLit(0);
    const one = try ast.intLit(1);
    const const_u8_slice = try ast.expr(.{ .const_slice = u8_prim });
    const wyhash_ty = try ast.stdPath(&.{ "hash", "Wyhash" });
    const wyhash_ptr = try ast.expr(.{ .pointer = wyhash_ty });
    const as_bytes = try ast.stdPath(&.{ "mem", "asBytes" });
    const update_fn = try ast.fld(hasher_id, "update");
    const key_ty = try ast.builtinExpr(.TypeOf, &.{key_id});
    const ti = try ast.builtinExpr(.typeInfo, &.{key_ty});
    const empty_unit = try ast.expr(.{ .unit = {} });
    // Branch 1: []const u8
    const len_u64_id = try ast.ident("len_u64");
    const len_u64_val = try ast.asType(u64_prim, try ast.fld(key_id, "len"));
    const len_bytes = try ast.callExpr(as_bytes, &.{try ast.expr(.{ .address_of = len_u64_id })});
    const upd_len = try ast.callExpr(update_fn, &.{len_bytes});
    const upd_str = try ast.callExpr(update_fn, &.{key_id});
    const str_yes_start = ast.nodes.statements.tags.items.len;
    _ = try ast.stmt(.{ .constant = .{ .name = "len_u64", .value = len_u64_val } });
    _ = try ast.stmt(.{ .expression = upd_len });
    _ = try ast.stmt(.{ .expression = upd_str });
    _ = try ast.stmt(.{ .result = empty_unit });
    const str_yes = ast.addStmtRange(str_yes_start);
    const is_str = try ast.comptimeExpr(try ast.bin(.equal, key_ty, const_u8_slice));
    // Branch 2: int or comptime_int -> store in i128 (or Int(.signed, 128))
    const i128_ty = try ast.builtinExpr(.Int, &.{ try ast.expr(.{ .enum_literal = "signed" }), try ast.intLit(128) });
    const int_v_id = try ast.ident("int_v");
    const int_bytes = try ast.callExpr(as_bytes, &.{try ast.expr(.{ .address_of = int_v_id })});
    const int_yes_start = ast.nodes.statements.tags.items.len;
    _ = try ast.stmt(.{ .constant = .{ .name = "int_v", .type_expr = i128_ty, .value = key_id } });
    _ = try ast.stmt(.{ .expression = try ast.callExpr(update_fn, &.{int_bytes}) });
    _ = try ast.stmt(.{ .result = empty_unit });
    const int_yes = ast.addStmtRange(int_yes_start);

    const is_int = try ast.comptimeExpr(try ast.bin(
        .logical_or,
        try ast.bin(.equal, ti, try ast.expr(.{ .enum_literal = "int" })),
        try ast.bin(.equal, ti, try ast.expr(.{ .enum_literal = "comptime_int" })),
    ));

    // Branch 3: bool
    const bool_b_id = try ast.ident("bool_b");
    const bool_bytes = try ast.callExpr(as_bytes, &.{try ast.expr(.{ .address_of = bool_b_id })});
    const bool_yes_start = ast.nodes.statements.tags.items.len;

    _ = try ast.stmt(.{ .constant = .{
        .name = "bool_b",
        .type_expr = u8_prim,
        .value = try ast.builtinExpr(.intFromBool, &.{key_id}),
    } });

    _ = try ast.stmt(.{ .expression = try ast.callExpr(update_fn, &.{bool_bytes}) });
    _ = try ast.stmt(.{ .result = empty_unit });

    const bool_yes = ast.addStmtRange(bool_yes_start);
    const is_bool = try ast.comptimeExpr(try ast.bin(.equal, ti, try ast.expr(.{ .enum_literal = "bool" })));
    // Branch 4: enum
    const enum_v_id = try ast.ident("enum_v");
    const enum_bytes = try ast.callExpr(as_bytes, &.{try ast.expr(.{ .address_of = enum_v_id })});
    const enum_yes_start = ast.nodes.statements.tags.items.len;

    _ = try ast.stmt(.{ .constant = .{
        .name = "enum_v",
        .type_expr = u64_prim,
        .value = try ast.builtinExpr(.intFromEnum, &.{key_id}),
    } });

    _ = try ast.stmt(.{ .expression = try ast.callExpr(update_fn, &.{enum_bytes}) });
    _ = try ast.stmt(.{ .result = empty_unit });

    const enum_yes = ast.addStmtRange(enum_yes_start);
    const is_enum = try ast.comptimeExpr(try ast.bin(.equal, ti, try ast.expr(.{ .enum_literal = "enum" })));
    // Branch 5: error_set
    const err_bytes = try ast.builtinExpr(.errorName, &.{key_id});
    const err_yes_start = ast.nodes.statements.tags.items.len;
    _ = try ast.stmt(.{ .expression = try ast.callExpr(update_fn, &.{err_bytes}) });
    _ = try ast.stmt(.{ .result = empty_unit });
    const err_yes = ast.addStmtRange(err_yes_start);
    const is_err = try ast.comptimeExpr(try ast.bin(.equal, ti, try ast.expr(.{ .enum_literal = "error_set" })));
    // Branch 6: float (normalize -0.0 -> 0.0)
    const norm_id = try ast.ident("norm_f");
    const norm_cond = try ast.bin(.equal, key_id, zero);
    const norm_val = try ast.expr(.{ .conditional = .{ .condition = norm_cond, .yes = try ast.asType(key_ty, zero), .no = key_id } });
    const float_bytes = try ast.callExpr(as_bytes, &.{try ast.expr(.{ .address_of = norm_id })});
    const float_yes_start = ast.nodes.statements.tags.items.len;
    _ = try ast.stmt(.{ .constant = .{ .name = "norm_f", .type_expr = key_ty, .value = norm_val } });
    _ = try ast.stmt(.{ .expression = try ast.callExpr(update_fn, &.{float_bytes}) });
    _ = try ast.stmt(.{ .result = empty_unit });

    const float_yes = ast.addStmtRange(float_yes_start);
    const is_float = try ast.comptimeExpr(try ast.bin(.equal, ti, try ast.expr(.{ .enum_literal = "float" })));
    // Branch 7: optional
    const opt_p_id = try ast.ident("opt_tag");
    const opt_p_bytes = try ast.callExpr(as_bytes, &.{try ast.expr(.{ .address_of = opt_p_id })});
    const opt_some_start = ast.nodes.statements.tags.items.len;
    _ = try ast.stmt(.{ .constant = .{ .name = "opt_tag", .type_expr = u8_prim, .value = one } });
    _ = try ast.stmt(.{ .expression = try ast.callExpr(update_fn, &.{opt_p_bytes}) });
    _ = try ast.stmt(.{ .expression = try ast.callExpr(try ast.ident("hashInto"), &.{ hasher_id, try ast.ident("inner_v") }) });
    const opt_some = ast.addStmtRange(opt_some_start);
    const opt_none_start = ast.nodes.statements.tags.items.len;
    _ = try ast.stmt(.{ .constant = .{ .name = "opt_tag", .type_expr = u8_prim, .value = zero } });
    _ = try ast.stmt(.{ .expression = try ast.callExpr(update_fn, &.{opt_p_bytes}) });
    const opt_none = ast.addStmtRange(opt_none_start);
    const opt_yes_start = ast.nodes.statements.tags.items.len;
    _ = try ast.stmt(.{ .branch = .{ .condition = key_id, .capture = "inner_v", .yes = opt_some, .no = opt_none } });
    _ = try ast.stmt(.{ .result = empty_unit });

    const opt_yes = ast.addStmtRange(opt_yes_start);
    const is_opt = try ast.comptimeExpr(try ast.bin(.equal, ti, try ast.expr(.{ .enum_literal = "optional" })));
    // Branch 8: struct
    const struct_yes_start = ast.nodes.statements.tags.items.len;
    _ = try ast.stmt(.{ .expression = try ast.callExpr(try ast.ident("hashStructFields"), &.{ key_ty, zero, hasher_id, key_id }) });
    _ = try ast.stmt(.{ .result = empty_unit });

    const struct_yes = ast.addStmtRange(struct_yes_start);
    const is_struct = try ast.comptimeExpr(try ast.bin(.equal, ti, try ast.expr(.{ .enum_literal = "struct" })));
    // Branch 9: array
    const arr_idx = try ast.ident("arr_i");
    const arr_len = try ast.fld(key_id, "len");
    const arr_body_start = ast.nodes.statements.tags.items.len;

    _ = try ast.stmt(.{ .expression = try ast.callExpr(try ast.ident("hashInto"), &.{ hasher_id, try ast.idx(key_id, arr_idx) }) });
    _ = try ast.stmt(.{ .assignment = .{ .target = arr_idx, .value = try ast.bin(.add, arr_idx, one) } });

    const arr_body = ast.addStmtRange(arr_body_start);
    const arr_yes_start = ast.nodes.statements.tags.items.len;
    _ = try ast.stmt(.{ .variable = .{ .name = "arr_i", .type_expr = usize_prim, .value = zero } });
    _ = try ast.stmt(.{ .while_loop = .{ .condition = try ast.bin(.less, arr_idx, arr_len), .body = arr_body } });
    _ = try ast.stmt(.{ .result = empty_unit });

    const arr_yes = ast.addStmtRange(arr_yes_start);
    const is_arr = try ast.comptimeExpr(try ast.bin(.equal, ti, try ast.expr(.{ .enum_literal = "array" })));
    // Fallback: @compileError
    const err_msg = try ast.expr(.{ .string = "ZxMap unsupported key type" });
    const comp_err = try ast.builtinExpr(.compileError, &.{err_msg});
    const fallback_start = ast.nodes.statements.tags.items.len;
    _ = try ast.stmt(.{ .expression = comp_err });

    var else_block = ast.addStmtRange(fallback_start);
    const conds = [_]node.ExpressionId{ is_arr, is_struct, is_opt, is_float, is_err, is_enum, is_bool, is_int, is_str };
    const yes_blocks = [_]node.Block{ arr_yes, struct_yes, opt_yes, float_yes, err_yes, enum_yes, bool_yes, int_yes, str_yes };

    for (conds, yes_blocks) |cond, yes| {
        const s = ast.nodes.statements.tags.items.len;

        _ = try ast.stmt(.{ .branch = .{ .condition = cond, .yes = yes, .no = else_block } });
        else_block = ast.addStmtRange(s);
    }

    const params = try ast.fields(&.{
        .{ .name = "hasher", .value = wyhash_ptr },
        .{ .name = "key", .value = anytype_prim },
    });

    _ = try ast.decl(.{ .function = .{
        .name = "hashInto",
        .parameters = params,
        .return_type = void_prim,
        .body = else_block,
        .exported = false,
        .abi_export = false,
        .inlined = false,
        .calling_convention = null,
    } });
}

fn emitHashKeyFn(ast: Ast) Lower.Error!void {
    const k_ident = try ast.ident("K");
    const key_id = try ast.ident("key");
    const u64_prim = try ast.prim(.u64);
    const wyhash_ty = try ast.stdPath(&.{ "hash", "Wyhash" });
    const init_call = try ast.callExpr(try ast.fld(wyhash_ty, "init"), &.{try ast.intLit(0)});
    const hasher_id = try ast.ident("hasher");
    const call_into = try ast.callExpr(try ast.ident("hashInto"), &.{ try ast.expr(.{ .address_of = hasher_id }), key_id });
    const final_call = try ast.callExpr(try ast.fld(hasher_id, "final"), &.{});
    const body_start = ast.nodes.statements.tags.items.len;
    _ = try ast.stmt(.{ .variable = .{ .name = "hasher", .value = init_call } });
    _ = try ast.stmt(.{ .expression = call_into });
    _ = try ast.stmt(.{ .result = final_call });
    const params = try ast.fields(&.{.{ .name = "key", .value = k_ident }});

    _ = try ast.decl(.{ .function = .{
        .name = "hashKey",
        .parameters = params,
        .return_type = u64_prim,
        .body = ast.addStmtRange(body_start),
        .exported = false,
        .abi_export = false,
        .inlined = false,
        .calling_convention = null,
    } });
}

fn emitEqlStructFieldsFn(ast: Ast) Lower.Error!void {
    const t_id = try ast.ident("T");
    const idx_id = try ast.ident("idx");
    const a_id = try ast.ident("a");
    const b_id = try ast.ident("b");
    const type_prim = try ast.prim(.type);
    const usize_prim = try ast.prim(.usize);
    const bool_prim = try ast.prim(.bool);
    const ti = try ast.builtinExpr(.typeInfo, &.{t_id});
    const ti_struct = try ast.fld(ti, "struct");
    const struct_fields = try ast.fld(ti_struct, "field_names");
    const cond = try ast.comptimeExpr(try ast.bin(.less, idx_id, try ast.fld(struct_fields, "len")));
    const fname = try ast.idx(struct_fields, idx_id);
    const fa = try ast.builtinExpr(.field, &.{ a_id, fname });
    const fb = try ast.builtinExpr(.field, &.{ b_id, fname });
    const neq = try ast.expr(.{ .unary = .{ .operator = .not, .operand = try ast.callExpr(try ast.ident("eqlAny"), &.{ fa, fb }) } });
    const ret_false_start = ast.nodes.statements.tags.items.len;

    _ = try ast.stmt(.{ .result = try ast.expr(.{ .boolean = false }) });

    const ret_false_block = ast.addStmtRange(ret_false_start);
    const next_idx = try ast.bin(.add, idx_id, try ast.intLit(1));
    const call_next = try ast.callExpr(try ast.ident("eqlStructFields"), &.{ t_id, next_idx, a_id, b_id });
    const yes_start = ast.nodes.statements.tags.items.len;
    _ = try ast.stmt(.{ .branch = .{ .condition = neq, .yes = ret_false_block, .no = .{} } });
    _ = try ast.stmt(.{ .result = call_next });
    const yes_block = ast.addStmtRange(yes_start);
    const body_start = ast.nodes.statements.tags.items.len;
    _ = try ast.stmt(.{ .branch = .{ .condition = cond, .yes = yes_block, .no = .{} } });
    _ = try ast.stmt(.{ .result = try ast.expr(.{ .boolean = true }) });

    const params = try ast.fields(&.{
        .{ .name = "T", .value = type_prim, .comptime_parameter = true },
        .{ .name = "idx", .value = usize_prim, .comptime_parameter = true },
        .{ .name = "a", .value = t_id },
        .{ .name = "b", .value = t_id },
    });

    _ = try ast.decl(.{ .function = .{
        .name = "eqlStructFields",
        .parameters = params,
        .return_type = bool_prim,
        .body = ast.addStmtRange(body_start),
        .exported = false,
        .abi_export = false,
        .inlined = false,
        .calling_convention = null,
    } });
}

fn emitEqlAnyFn(ast: Ast) Lower.Error!void {
    const a_id = try ast.ident("a");
    const b_id = try ast.ident("b");
    const bool_prim = try ast.prim(.bool);
    const anytype_prim = try ast.prim(.@"anytype");
    const u8_prim = try ast.prim(.u8);
    const usize_prim = try ast.prim(.usize);
    const zero = try ast.intLit(0);
    const one = try ast.intLit(1);
    const const_u8_slice = try ast.expr(.{ .const_slice = u8_prim });
    const t_expr = try ast.builtinExpr(.TypeOf, &.{a_id});
    const ti = try ast.builtinExpr(.typeInfo, &.{t_expr});
    const mem_eql = try ast.stdPath(&.{ "mem", "eql" });
    // Branch 1: []const u8
    const str_yes_start = ast.nodes.statements.tags.items.len;
    _ = try ast.stmt(.{ .result = try ast.callExpr(mem_eql, &.{ u8_prim, a_id, b_id }) });

    const str_yes = ast.addStmtRange(str_yes_start);
    const is_str = try ast.comptimeExpr(try ast.bin(.equal, t_expr, const_u8_slice));
    // Branch 2: struct
    const struct_yes_start = ast.nodes.statements.tags.items.len;

    _ = try ast.stmt(.{ .result = try ast.callExpr(try ast.ident("eqlStructFields"), &.{ t_expr, zero, a_id, b_id }) });

    const struct_yes = ast.addStmtRange(struct_yes_start);
    const is_struct = try ast.comptimeExpr(try ast.bin(.equal, ti, try ast.expr(.{ .enum_literal = "struct" })));
    // Branch 3: optional
    const av_id = try ast.ident("av");
    const bv_id = try ast.ident("bv");
    const b_some_start = ast.nodes.statements.tags.items.len;

    _ = try ast.stmt(.{ .result = try ast.callExpr(try ast.ident("eqlAny"), &.{ av_id, bv_id }) });

    const b_some = ast.addStmtRange(b_some_start);
    const a_some_start = ast.nodes.statements.tags.items.len;
    _ = try ast.stmt(.{ .branch = .{ .condition = b_id, .capture = "bv", .yes = b_some, .no = .{} } });
    _ = try ast.stmt(.{ .result = try ast.expr(.{ .boolean = false }) });
    const a_some = ast.addStmtRange(a_some_start);
    const opt_yes_start = ast.nodes.statements.tags.items.len;
    _ = try ast.stmt(.{ .branch = .{ .condition = a_id, .capture = "av", .yes = a_some, .no = .{} } });
    _ = try ast.stmt(.{ .result = try ast.bin(.equal, b_id, try ast.expr(.{ .null_value = {} })) });

    const opt_yes = ast.addStmtRange(opt_yes_start);
    const is_opt = try ast.comptimeExpr(try ast.bin(.equal, ti, try ast.expr(.{ .enum_literal = "optional" })));
    // Branch 4: array
    const arr_idx = try ast.ident("arr_i");
    const arr_neq = try ast.expr(.{ .unary = .{ .operator = .not, .operand = try ast.callExpr(try ast.ident("eqlAny"), &.{ try ast.idx(a_id, arr_idx), try ast.idx(b_id, arr_idx) }) } });
    const arr_false_start = ast.nodes.statements.tags.items.len;

    _ = try ast.stmt(.{ .result = try ast.expr(.{ .boolean = false }) });

    const arr_false = ast.addStmtRange(arr_false_start);
    const arr_loop_start = ast.nodes.statements.tags.items.len;
    _ = try ast.stmt(.{ .branch = .{ .condition = arr_neq, .yes = arr_false, .no = .{} } });
    _ = try ast.stmt(.{ .assignment = .{ .target = arr_idx, .value = try ast.bin(.add, arr_idx, one) } });
    const arr_loop = ast.addStmtRange(arr_loop_start);
    const arr_yes_start = ast.nodes.statements.tags.items.len;
    _ = try ast.stmt(.{ .variable = .{ .name = "arr_i", .type_expr = usize_prim, .value = zero } });
    _ = try ast.stmt(.{ .while_loop = .{ .condition = try ast.bin(.less, arr_idx, try ast.fld(a_id, "len")), .body = arr_loop } });
    _ = try ast.stmt(.{ .result = try ast.expr(.{ .boolean = true }) });

    const arr_yes = ast.addStmtRange(arr_yes_start);
    const is_arr = try ast.comptimeExpr(try ast.bin(.equal, ti, try ast.expr(.{ .enum_literal = "array" })));
    const fallback_start = ast.nodes.statements.tags.items.len;

    _ = try ast.stmt(.{ .result = try ast.bin(.equal, a_id, b_id) });

    var else_block = ast.addStmtRange(fallback_start);
    const conds = [_]node.ExpressionId{ is_arr, is_opt, is_struct, is_str };
    const yes_blocks = [_]node.Block{ arr_yes, opt_yes, struct_yes, str_yes };

    for (conds, yes_blocks) |cond, yes| {
        const s = ast.nodes.statements.tags.items.len;

        _ = try ast.stmt(.{ .branch = .{ .condition = cond, .yes = yes, .no = else_block } });
        else_block = ast.addStmtRange(s);
    }

    const params = try ast.fields(&.{
        .{ .name = "a", .value = anytype_prim },
        .{ .name = "b", .value = t_expr },
    });

    _ = try ast.decl(.{ .function = .{
        .name = "eqlAny",
        .parameters = params,
        .return_type = bool_prim,
        .body = else_block,
        .exported = false,
        .abi_export = false,
        .inlined = false,
        .calling_convention = null,
    } });
}

fn emitEqlKeyFn(ast: Ast) Lower.Error!void {
    const k_ident = try ast.ident("K");
    const bool_prim = try ast.prim(.bool);
    const body_start = ast.nodes.statements.tags.items.len;

    _ = try ast.stmt(.{ .result = try ast.callExpr(try ast.ident("eqlAny"), &.{ try ast.ident("a"), try ast.ident("b") }) });

    const params = try ast.fields(&.{
        .{ .name = "a", .value = k_ident },
        .{ .name = "b", .value = k_ident },
    });

    _ = try ast.decl(.{ .function = .{
        .name = "eqlKey",
        .parameters = params,
        .return_type = bool_prim,
        .body = ast.addStmtRange(body_start),
        .exported = false,
        .abi_export = false,
        .inlined = false,
        .calling_convention = null,
    } });
}

fn emitFindBucketFn(ast: Ast) Lower.Error!void {
    const this_type = try ast.builtinExpr(.This, &.{});
    const k_ident = try ast.ident("K");
    const u32_prim = try ast.prim(.u32);
    const u64_prim = try ast.prim(.u64);
    const opt_u32 = try ast.expr(.{ .optional_type = u32_prim });
    const self_id = try ast.ident("self");
    const key_id = try ast.ident("key");
    const h_id = try ast.ident("h");
    const zero = try ast.intLit(0);
    const one = try ast.intLit(1);
    const nil = try ast.expr(.{ .null_value = {} });
    const len_zero = try ast.bin(.equal, try ast.fld(self_id, "len"), zero);
    const ret_null_start = ast.nodes.statements.tags.items.len;

    _ = try ast.stmt(.{ .result = nil });

    const ret_null_yes = ast.addStmtRange(ret_null_start);
    const tag_id = try ast.ident("tag");
    const mask_id = try ast.ident("mask");
    const bcount_id = try ast.ident("bcount");
    const idx_id = try ast.ident("idx");
    const c_id = try ast.ident("c");
    const slot_id = try ast.ident("slot");
    const init_idx = try ast.asType(u32_prim, try ast.intCast(try ast.builtinExpr(.rem, &.{ h_id, try ast.asType(u64_prim, bcount_id) })));
    const ctrl_at = try ast.idx(try ast.fld(self_id, "ctrl"), idx_id);
    const c_zero_start = ast.nodes.statements.tags.items.len;
    _ = try ast.stmt(.{ .result = nil });

    const c_zero_yes = ast.addStmtRange(c_zero_start);
    const eql_yes_start = ast.nodes.statements.tags.items.len;

    _ = try ast.stmt(.{ .result = idx_id });

    const eql_yes = ast.addStmtRange(eql_yes_start);
    const entry_key = try ast.fld(try ast.idx(try ast.fld(self_id, "entries"), slot_id), "key");
    const key_match = try ast.callExpr(try ast.ident("eqlKey"), &.{ entry_key, key_id });
    const c_tag_start = ast.nodes.statements.tags.items.len;
    _ = try ast.stmt(.{ .constant = .{ .name = "slot", .value = try ast.idx(try ast.fld(self_id, "slots"), idx_id) } });
    _ = try ast.stmt(.{ .branch = .{ .condition = key_match, .yes = eql_yes, .no = .{} } });

    const c_tag_yes = ast.addStmtRange(c_tag_start);

    const next_idx = try ast.expr(.{ .conditional = .{
        .condition = try ast.bin(.equal, idx_id, mask_id),
        .yes = zero,
        .no = try ast.bin(.add, idx_id, one),
    } });

    const loop_body_start = ast.nodes.statements.tags.items.len;

    _ = try ast.stmt(.{ .constant = .{ .name = "c", .value = ctrl_at } });
    _ = try ast.stmt(.{ .branch = .{ .condition = try ast.bin(.equal, c_id, zero), .yes = c_zero_yes, .no = .{} } });
    _ = try ast.stmt(.{ .branch = .{ .condition = try ast.bin(.equal, c_id, tag_id), .yes = c_tag_yes, .no = .{} } });
    _ = try ast.stmt(.{ .assignment = .{ .target = idx_id, .value = next_idx } });
    const loop_body = ast.addStmtRange(loop_body_start);
    const body_start = ast.nodes.statements.tags.items.len;
    _ = try ast.stmt(.{ .branch = .{ .condition = len_zero, .yes = ret_null_yes, .no = .{} } });
    _ = try ast.stmt(.{ .constant = .{ .name = "tag", .value = try ast.callExpr(try ast.ident("h2"), &.{h_id}) } });
    _ = try ast.stmt(.{ .constant = .{ .name = "mask", .value = try ast.fld(self_id, "bucket_mask") } });
    _ = try ast.stmt(.{ .constant = .{ .name = "bcount", .value = try ast.bin(.add, mask_id, one) } });
    _ = try ast.stmt(.{ .variable = .{ .name = "idx", .type_expr = u32_prim, .value = init_idx } });
    _ = try ast.stmt(.{ .while_loop = .{ .condition = try ast.expr(.{ .boolean = true }), .body = loop_body } });

    const params = try ast.fields(&.{
        .{ .name = "self", .value = this_type },
        .{ .name = "key", .value = k_ident },
        .{ .name = "h", .value = u64_prim },
    });

    _ = try ast.decl(.{ .function = .{
        .name = "findBucket",
        .parameters = params,
        .return_type = opt_u32,
        .body = ast.addStmtRange(body_start),
        .exported = false,
        .abi_export = false,
        .inlined = false,
        .calling_convention = null,
    } });
}

fn emitRehashBucketsFn(ast: Ast) Lower.Error!void {
    const entry_ident = try ast.ident("Entry");
    const u8_prim = try ast.prim(.u8);
    const u32_prim = try ast.prim(.u32);
    const u64_prim = try ast.prim(.u64);
    const void_prim = try ast.prim(.void);
    const const_many_entry = try ast.expr(.{ .many_pointer = try ast.expr(.{ .const_pointer = entry_ident }) });

    // Note: `const [*]Entry` is not a valid Zig syntax; `[*]const Entry` doesn't have a separate node tag in node.zig?
    // Check node.zig: `const_pointer` wraps `*const T`, `many_pointer` wraps `[*]T`. Let's use `[*]Entry` or `[]const Entry`!
    // Actually `[]const Entry` (`const_slice` of `Entry`) is 100% standard in Zig (`entries: []const Entry`)!
    _ = const_many_entry;

    const entries_slice_type = try ast.expr(.{ .const_slice = entry_ident });
    const ctrl_ptr_type = try ast.expr(.{ .many_pointer = u8_prim });
    const slots_ptr_type = try ast.expr(.{ .many_pointer = u32_prim });
    const entries_id = try ast.ident("entries");
    const ctrl_id = try ast.ident("ctrl");
    const slots_id = try ast.ident("slots");
    const mask_id = try ast.ident("bucket_mask");
    const bcount_id = try ast.ident("bcount");
    const zero = try ast.intLit(0);
    const one = try ast.intLit(1);
    const z_id = try ast.ident("z");
    const i_id = try ast.ident("i");
    const idx_id = try ast.ident("idx");
    const h_id = try ast.ident("h");
    // Zero ctrl[0..bcount]
    const zero_loop_start = ast.nodes.statements.tags.items.len;

    _ = try ast.stmt(.{ .assignment = .{ .target = try ast.idx(ctrl_id, z_id), .value = zero } });
    _ = try ast.stmt(.{ .assignment = .{ .target = z_id, .value = try ast.bin(.add, z_id, one) } });

    const zero_loop = ast.addStmtRange(zero_loop_start);

    // Probe empty slot
    const next_idx = try ast.expr(.{ .conditional = .{
        .condition = try ast.bin(.equal, idx_id, mask_id),
        .yes = zero,
        .no = try ast.bin(.add, idx_id, one),
    } });

    const probe_loop_start = ast.nodes.statements.tags.items.len;

    _ = try ast.stmt(.{ .assignment = .{ .target = idx_id, .value = next_idx } });

    const probe_loop = ast.addStmtRange(probe_loop_start);
    const init_idx = try ast.asType(u32_prim, try ast.intCast(try ast.builtinExpr(.rem, &.{ h_id, try ast.asType(u64_prim, bcount_id) })));
    const entry_key = try ast.fld(try ast.idx(entries_id, i_id), "key");
    const fill_loop_start = ast.nodes.statements.tags.items.len;
    _ = try ast.stmt(.{ .constant = .{ .name = "h", .value = try ast.callExpr(try ast.ident("hashKey"), &.{entry_key}) } });
    _ = try ast.stmt(.{ .variable = .{ .name = "idx", .type_expr = u32_prim, .value = init_idx } });

    _ = try ast.stmt(.{ .while_loop = .{
        .condition = try ast.bin(.not_equal, try ast.idx(ctrl_id, idx_id), zero),
        .body = probe_loop,
    } });

    _ = try ast.stmt(.{ .assignment = .{
        .target = try ast.idx(ctrl_id, idx_id),
        .value = try ast.callExpr(try ast.ident("h2"), &.{h_id}),
    } });

    _ = try ast.stmt(.{ .assignment = .{ .target = try ast.idx(slots_id, idx_id), .value = try ast.asType(u32_prim, try ast.intCast(i_id)) } });
    _ = try ast.stmt(.{ .assignment = .{ .target = i_id, .value = try ast.bin(.add, i_id, one) } });

    const fill_loop = ast.addStmtRange(fill_loop_start);
    const body_start = ast.nodes.statements.tags.items.len;
    _ = try ast.stmt(.{ .constant = .{ .name = "bcount", .value = try ast.bin(.add, mask_id, one) } });
    _ = try ast.stmt(.{ .variable = .{ .name = "z", .type_expr = u32_prim, .value = zero } });
    _ = try ast.stmt(.{ .while_loop = .{ .condition = try ast.bin(.less, z_id, bcount_id), .body = zero_loop } });
    _ = try ast.stmt(.{ .variable = .{ .name = "i", .type_expr = try ast.prim(.usize), .value = zero } });
    _ = try ast.stmt(.{ .while_loop = .{ .condition = try ast.bin(.less, i_id, try ast.fld(entries_id, "len")), .body = fill_loop } });

    const params = try ast.fields(&.{
        .{ .name = "entries", .value = entries_slice_type },
        .{ .name = "ctrl", .value = ctrl_ptr_type },
        .{ .name = "slots", .value = slots_ptr_type },
        .{ .name = "bucket_mask", .value = u32_prim },
    });

    _ = try ast.decl(.{ .function = .{
        .name = "rehashBuckets",
        .parameters = params,
        .return_type = void_prim,
        .body = ast.addStmtRange(body_start),
        .exported = false,
        .abi_export = false,
        .inlined = false,
        .calling_convention = null,
    } });
}

fn emitSizeFn(ast: Ast) Lower.Error!void {
    const this_type = try ast.builtinExpr(.This, &.{});
    const u64_prim = try ast.prim(.u64);
    const body_start = ast.nodes.statements.tags.items.len;

    _ = try ast.stmt(.{ .result = try ast.fld(try ast.ident("self"), "len") });
    const params = try ast.fields(&.{.{ .name = "self", .value = this_type }});

    _ = try ast.decl(.{ .function = .{
        .name = "size",
        .parameters = params,
        .return_type = u64_prim,
        .body = ast.addStmtRange(body_start),
        .exported = true,
        .abi_export = false,
        .inlined = false,
        .calling_convention = null,
    } });
}

fn emitGetFn(ast: Ast) Lower.Error!void {
    const this_type = try ast.builtinExpr(.This, &.{});
    const k_ident = try ast.ident("K");
    const v_ident = try ast.ident("V");
    const opt_v = try ast.expr(.{ .optional_type = v_ident });
    const self_id = try ast.ident("self");
    const key_id = try ast.ident("key");
    const b_id = try ast.ident("b");

    const find_call = try ast.callExpr(try ast.fld(self_id, "findBucket"), &.{
        key_id,
        try ast.callExpr(try ast.ident("hashKey"), &.{key_id}),
    });

    const slot_val = try ast.idx(try ast.fld(self_id, "slots"), b_id);
    const entry_val = try ast.fld(try ast.idx(try ast.fld(self_id, "entries"), slot_val), "val");
    const hit_start = ast.nodes.statements.tags.items.len;
    _ = try ast.stmt(.{ .result = entry_val });

    const hit_block = ast.addStmtRange(hit_start);
    const body_start = ast.nodes.statements.tags.items.len;
    _ = try ast.stmt(.{ .branch = .{ .condition = find_call, .capture = "b", .yes = hit_block, .no = .{} } });
    _ = try ast.stmt(.{ .result = try ast.expr(.{ .null_value = {} }) });

    const params = try ast.fields(&.{
        .{ .name = "self", .value = this_type },
        .{ .name = "key", .value = k_ident },
    });

    _ = try ast.decl(.{ .function = .{
        .name = "get",
        .parameters = params,
        .return_type = opt_v,
        .body = ast.addStmtRange(body_start),
        .exported = true,
        .abi_export = false,
        .inlined = false,
        .calling_convention = null,
    } });
}

fn emitHasFn(ast: Ast) Lower.Error!void {
    const this_type = try ast.builtinExpr(.This, &.{});
    const k_ident = try ast.ident("K");
    const bool_prim = try ast.prim(.bool);
    const self_id = try ast.ident("self");
    const key_id = try ast.ident("key");

    const find_call = try ast.callExpr(try ast.fld(self_id, "findBucket"), &.{
        key_id,
        try ast.callExpr(try ast.ident("hashKey"), &.{key_id}),
    });

    const body_start = ast.nodes.statements.tags.items.len;

    _ = try ast.stmt(.{ .result = try ast.bin(.not_equal, find_call, try ast.expr(.{ .null_value = {} })) });

    const params = try ast.fields(&.{
        .{ .name = "self", .value = this_type },
        .{ .name = "key", .value = k_ident },
    });

    _ = try ast.decl(.{ .function = .{
        .name = "has",
        .parameters = params,
        .return_type = bool_prim,
        .body = ast.addStmtRange(body_start),
        .exported = true,
        .abi_export = false,
        .inlined = false,
        .calling_convention = null,
    } });
}

fn emitSetFn(ast: Ast) Lower.Error!void {
    const this_type = try ast.builtinExpr(.This, &.{});
    const k_ident = try ast.ident("K");
    const v_ident = try ast.ident("V");
    const entry_ident = try ast.ident("Entry");
    const alloc_type = try ast.stdPath(&.{ "mem", "Allocator" });
    const bool_prim = try ast.prim(.bool);
    const u8_prim = try ast.prim(.u8);
    const u32_prim = try ast.prim(.u32);
    const u64_prim = try ast.prim(.u64);
    const opt_v = try ast.expr(.{ .optional_type = v_ident });
    const ret_tuple = try ast.expr(.{ .tuple_type = try ast.exprs(&.{ this_type, opt_v }) });
    const ret_type = try ast.expr(.{ .error_union = .{ .payload = ret_tuple, .errors = &.{"OutOfMemory"} } });
    const self_id = try ast.ident("self");
    const alloc_id = try ast.ident("allocator");
    const key_id = try ast.ident("key");
    const val_id = try ast.ident("val");
    const excl_id = try ast.ident("exclusive");
    const h_id = try ast.ident("h");
    const zero = try ast.intLit(0);
    const one = try ast.intLit(1);
    const two = try ast.intLit(2);
    const three = try ast.intLit(3);
    const four = try ast.intLit(4);
    const eight = try ast.intLit(8);
    const nil = try ast.expr(.{ .null_value = {} });
    const alloc_fn = try ast.fld(alloc_id, "alloc");
    const self_entries = try ast.fld(self_id, "entries");
    const self_len = try ast.fld(self_id, "len");
    const self_cap = try ast.fld(self_id, "cap");
    const self_ctrl = try ast.fld(self_id, "ctrl");
    const self_slots = try ast.fld(self_id, "slots");
    const self_mask = try ast.fld(self_id, "bucket_mask");
    // --- Existing key hit branch ---
    const b_id = try ast.ident("bucket");
    const slot_idx_id = try ast.ident("slot_idx");
    const prev_id = try ast.ident("prev");
    const res_id = try ast.ident("res");
    const inplace_hit_start = ast.nodes.statements.tags.items.len;
    _ = try ast.stmt(.{ .variable = .{ .name = "res", .value = self_id } });
    _ = try ast.stmt(.{ .assignment = .{ .target = try ast.fld(try ast.idx(try ast.fld(res_id, "entries"), slot_idx_id), "val"), .value = val_id } });
    _ = try ast.stmt(.{ .result = try ast.expr(.{ .tuple = try ast.exprs(&.{ res_id, prev_id }) }) });

    const inplace_hit_block = ast.addStmtRange(inplace_hit_start);
    const hit_excl_cond = try ast.bin(.logical_and, excl_id, try ast.bin(.not_equal, self_cap, zero));
    const cow_bc_id = try ast.ident("cow_bc");
    const cow_entries_id = try ast.ident("cow_entries");
    const cow_ctrl_id = try ast.ident("cow_ctrl");
    const cow_slots_id = try ast.ident("cow_slots");

    const cow_ret_obj = try ast.expr(.{ .object = .{
        .type_expr = null,
        .fields = try ast.fields(&.{
            .{ .name = "entries", .value = try ast.fld(cow_entries_id, "ptr") },
            .{ .name = "len", .value = self_len },
            .{ .name = "cap", .value = self_len },
            .{ .name = "ctrl", .value = try ast.fld(cow_ctrl_id, "ptr") },
            .{ .name = "slots", .value = try ast.fld(cow_slots_id, "ptr") },
            .{ .name = "bucket_mask", .value = self_mask },
        }),
    } });

    const hit_yes_start = ast.nodes.statements.tags.items.len;

    _ = try ast.stmt(.{ .constant = .{ .name = "slot_idx", .value = try ast.idx(self_slots, b_id) } });
    _ = try ast.stmt(.{ .constant = .{ .name = "prev", .type_expr = opt_v, .value = try ast.fld(try ast.idx(self_entries, slot_idx_id), "val") } });
    _ = try ast.stmt(.{ .branch = .{ .condition = hit_excl_cond, .yes = inplace_hit_block, .no = .{} } });
    _ = try ast.stmt(.{ .constant = .{ .name = "cow_bc", .value = try ast.bin(.add, self_mask, one) } });
    _ = try ast.stmt(.{ .constant = .{ .name = "cow_entries", .value = try ast.expr(.{ .try_value = try ast.callExpr(alloc_fn, &.{ entry_ident, self_len }) }) } });
    _ = try ast.stmt(.{ .constant = .{ .name = "cow_ctrl", .value = try ast.expr(.{ .try_value = try ast.callExpr(alloc_fn, &.{ u8_prim, cow_bc_id }) }) } });
    _ = try ast.stmt(.{ .constant = .{ .name = "cow_slots", .value = try ast.expr(.{ .try_value = try ast.callExpr(alloc_fn, &.{ u32_prim, cow_bc_id }) }) } });
    _ = try ast.stmt(.{ .expression = try ast.builtinExpr(.memcpy, &.{ cow_entries_id, try ast.slc(self_entries, zero, self_len) }) });
    _ = try ast.stmt(.{ .expression = try ast.builtinExpr(.memcpy, &.{ cow_ctrl_id, try ast.slc(self_ctrl, zero, cow_bc_id) }) });
    _ = try ast.stmt(.{ .expression = try ast.builtinExpr(.memcpy, &.{ cow_slots_id, try ast.slc(self_slots, zero, cow_bc_id) }) });
    _ = try ast.stmt(.{ .assignment = .{ .target = try ast.fld(try ast.idx(cow_entries_id, slot_idx_id), "val"), .value = val_id } });
    _ = try ast.stmt(.{ .result = try ast.expr(.{ .tuple = try ast.exprs(&.{ cow_ret_obj, prev_id }) }) });

    const hit_yes_block = ast.addStmtRange(hit_yes_start);
    // --- Miss / insert branch ---
    const new_len_id = try ast.ident("new_len");
    const bcount_id = try ast.ident("bcount");
    const new_mask_id = try ast.ident("new_mask");
    const need_rehash_id = try ast.ident("need_rehash");
    const idx_id = try ast.ident("idx");

    const init_bcount = try ast.expr(.{ .conditional = .{
        .condition = try ast.bin(.equal, self_mask, zero),
        .yes = eight,
        .no = try ast.bin(.add, self_mask, one),
    } });

    const grow_cond = try ast.bin(
        .greater,
        try ast.bin(.multiply, try ast.asType(u64_prim, new_len_id), four),
        try ast.bin(.multiply, try ast.asType(u64_prim, bcount_id), three),
    );

    const grow_loop_start = ast.nodes.statements.tags.items.len;

    _ = try ast.stmt(.{ .assignment = .{ .target = bcount_id, .value = try ast.bin(.multiply, bcount_id, two) } });

    const grow_loop = ast.addStmtRange(grow_loop_start);
    // Exclusive in-place insert fast path (when exclusive and cap != 0 and new_len <= cap and !need_rehash)
    const excl_probe_start = ast.nodes.statements.tags.items.len;

    _ = try ast.stmt(.{ .assignment = .{
        .target = idx_id,
        .value = try ast.expr(.{ .conditional = .{
            .condition = try ast.bin(.equal, idx_id, new_mask_id),
            .yes = zero,
            .no = try ast.bin(.add, idx_id, one),
        } }),
    } });

    const excl_probe_loop = ast.addStmtRange(excl_probe_start);

    const new_entry_obj = try ast.expr(.{ .object = .{
        .type_expr = null,
        .fields = try ast.fields(&.{
            .{ .name = "key", .value = key_id },
            .{ .name = "val", .value = val_id },
        }),
    } });

    const init_idx = try ast.asType(u32_prim, try ast.intCast(try ast.builtinExpr(.rem, &.{ h_id, try ast.asType(u64_prim, bcount_id) })));
    const excl_ins_start = ast.nodes.statements.tags.items.len;
    _ = try ast.stmt(.{ .assignment = .{ .target = try ast.idx(self_entries, self_len), .value = new_entry_obj } });
    _ = try ast.stmt(.{ .variable = .{ .name = "idx", .type_expr = u32_prim, .value = init_idx } });

    _ = try ast.stmt(.{ .while_loop = .{
        .condition = try ast.bin(.not_equal, try ast.idx(self_ctrl, idx_id), zero),
        .body = excl_probe_loop,
    } });

    _ = try ast.stmt(.{ .assignment = .{ .target = try ast.idx(self_ctrl, idx_id), .value = try ast.callExpr(try ast.ident("h2"), &.{h_id}) } });
    _ = try ast.stmt(.{ .assignment = .{ .target = try ast.idx(self_slots, idx_id), .value = self_len } });
    _ = try ast.stmt(.{ .variable = .{ .name = "res", .value = self_id } });
    _ = try ast.stmt(.{ .assignment = .{ .target = try ast.fld(res_id, "len"), .value = new_len_id } });
    _ = try ast.stmt(.{ .result = try ast.expr(.{ .tuple = try ast.exprs(&.{ res_id, nil }) }) });

    const excl_ins_block = ast.addStmtRange(excl_ins_start);

    const can_inplace = try ast.bin(
        .logical_and,
        try ast.bin(.logical_and, excl_id, try ast.bin(.not_equal, self_cap, zero)),
        try ast.bin(
            .logical_and,
            try ast.bin(.less_equal, new_len_id, self_cap),
            try ast.expr(.{ .unary = .{ .operator = .not, .operand = need_rehash_id } }),
        ),
    );

    // Alloc / COW / Grow path
    const new_cap_id = try ast.ident("new_cap");
    const new_entries_id = try ast.ident("new_entries");
    const new_ctrl_id = try ast.ident("new_ctrl");
    const new_slots_id = try ast.ident("new_slots");
    const cap_grow_yes_start = ast.nodes.statements.tags.items.len;

    _ = try ast.stmt(.{ .assignment = .{
        .target = new_cap_id,
        .value = try ast.builtinExpr(.max, &.{ try ast.bin(.multiply, new_cap_id, two), new_len_id }),
    } });

    const cap_grow_yes = ast.addStmtRange(cap_grow_yes_start);
    const copy_prev_start = ast.nodes.statements.tags.items.len;

    _ = try ast.stmt(.{ .expression = try ast.builtinExpr(.memcpy, &.{
        try ast.slc(new_entries_id, zero, self_len),
        try ast.slc(self_entries, zero, self_len),
    }) });

    const copy_prev_yes = ast.addStmtRange(copy_prev_start);
    const rehash_yes_start = ast.nodes.statements.tags.items.len;

    _ = try ast.stmt(.{ .expression = try ast.callExpr(try ast.ident("rehashBuckets"), &.{
        try ast.slc(new_entries_id, zero, new_len_id),
        try ast.fld(new_ctrl_id, "ptr"),
        try ast.fld(new_slots_id, "ptr"),
        new_mask_id,
    }) });

    const rehash_yes = ast.addStmtRange(rehash_yes_start);
    const cow_probe_start = ast.nodes.statements.tags.items.len;

    _ = try ast.stmt(.{ .assignment = .{
        .target = idx_id,
        .value = try ast.expr(.{ .conditional = .{
            .condition = try ast.bin(.equal, idx_id, new_mask_id),
            .yes = zero,
            .no = try ast.bin(.add, idx_id, one),
        } }),
    } });

    const cow_probe_loop = ast.addStmtRange(cow_probe_start);
    const rehash_no_start = ast.nodes.statements.tags.items.len;
    _ = try ast.stmt(.{ .expression = try ast.builtinExpr(.memcpy, &.{ new_ctrl_id, try ast.slc(self_ctrl, zero, bcount_id) }) });
    _ = try ast.stmt(.{ .expression = try ast.builtinExpr(.memcpy, &.{ new_slots_id, try ast.slc(self_slots, zero, bcount_id) }) });
    _ = try ast.stmt(.{ .variable = .{ .name = "idx", .type_expr = u32_prim, .value = init_idx } });

    _ = try ast.stmt(.{ .while_loop = .{
        .condition = try ast.bin(.not_equal, try ast.idx(new_ctrl_id, idx_id), zero),
        .body = cow_probe_loop,
    } });

    _ = try ast.stmt(.{ .assignment = .{ .target = try ast.idx(new_ctrl_id, idx_id), .value = try ast.callExpr(try ast.ident("h2"), &.{h_id}) } });
    _ = try ast.stmt(.{ .assignment = .{ .target = try ast.idx(new_slots_id, idx_id), .value = self_len } });

    const rehash_no = ast.addStmtRange(rehash_no_start);

    const final_ret_obj = try ast.expr(.{ .object = .{
        .type_expr = null,
        .fields = try ast.fields(&.{
            .{ .name = "entries", .value = try ast.fld(new_entries_id, "ptr") },
            .{ .name = "len", .value = new_len_id },
            .{ .name = "cap", .value = new_cap_id },
            .{ .name = "ctrl", .value = try ast.fld(new_ctrl_id, "ptr") },
            .{ .name = "slots", .value = try ast.fld(new_slots_id, "ptr") },
            .{ .name = "bucket_mask", .value = new_mask_id },
        }),
    } });

    const body_start = ast.nodes.statements.tags.items.len;

    _ = try ast.stmt(.{ .constant = .{ .name = "h", .value = try ast.callExpr(try ast.ident("hashKey"), &.{key_id}) } });

    _ = try ast.stmt(.{ .branch = .{
        .condition = try ast.callExpr(try ast.fld(self_id, "findBucket"), &.{ key_id, h_id }),
        .capture = "bucket",
        .yes = hit_yes_block,
        .no = .{},
    } });

    _ = try ast.stmt(.{ .constant = .{ .name = "new_len", .type_expr = u32_prim, .value = try ast.bin(.add, self_len, one) } });
    _ = try ast.stmt(.{ .variable = .{ .name = "bcount", .type_expr = u32_prim, .value = init_bcount } });
    _ = try ast.stmt(.{ .while_loop = .{ .condition = grow_cond, .body = grow_loop } });
    _ = try ast.stmt(.{ .constant = .{ .name = "new_mask", .type_expr = u32_prim, .value = try ast.bin(.subtract, bcount_id, one) } });

    _ = try ast.stmt(.{ .constant = .{
        .name = "need_rehash",
        .value = try ast.bin(
            .logical_or,
            try ast.bin(.equal, self_mask, zero),
            try ast.bin(.not_equal, bcount_id, try ast.bin(.add, self_mask, one)),
        ),
    } });

    _ = try ast.stmt(.{ .branch = .{ .condition = can_inplace, .yes = excl_ins_block, .no = .{} } });

    const min_cap_expr = try ast.builtinExpr(.divTrunc, &.{ try ast.bin(.multiply, bcount_id, three), four });

    const init_cap_expr = try ast.builtinExpr(.max, &.{
        try ast.expr(.{ .conditional = .{
            .condition = try ast.bin(.equal, self_cap, zero),
            .yes = min_cap_expr,
            .no = self_cap,
        } }),
        min_cap_expr,
    });

    _ = try ast.stmt(.{ .variable = .{
        .name = "new_cap",
        .type_expr = u32_prim,
        .value = init_cap_expr,
    } });

    _ = try ast.stmt(.{ .branch = .{
        .condition = try ast.bin(.greater, new_len_id, new_cap_id),
        .yes = cap_grow_yes,
        .no = .{},
    } });

    _ = try ast.stmt(.{ .constant = .{ .name = "new_entries", .value = try ast.expr(.{ .try_value = try ast.callExpr(alloc_fn, &.{ entry_ident, new_cap_id }) }) } });

    _ = try ast.stmt(.{ .branch = .{
        .condition = try ast.bin(.greater, self_len, zero),
        .yes = copy_prev_yes,
        .no = .{},
    } });

    _ = try ast.stmt(.{ .assignment = .{ .target = try ast.idx(new_entries_id, self_len), .value = new_entry_obj } });
    _ = try ast.stmt(.{ .constant = .{ .name = "new_ctrl", .value = try ast.expr(.{ .try_value = try ast.callExpr(alloc_fn, &.{ u8_prim, bcount_id }) }) } });
    _ = try ast.stmt(.{ .constant = .{ .name = "new_slots", .value = try ast.expr(.{ .try_value = try ast.callExpr(alloc_fn, &.{ u32_prim, bcount_id }) }) } });
    _ = try ast.stmt(.{ .branch = .{ .condition = need_rehash_id, .yes = rehash_yes, .no = rehash_no } });
    _ = try ast.stmt(.{ .result = try ast.expr(.{ .tuple = try ast.exprs(&.{ final_ret_obj, nil }) }) });

    const params = try ast.fields(&.{
        .{ .name = "self", .value = this_type },
        .{ .name = "allocator", .value = alloc_type },
        .{ .name = "key", .value = k_ident },
        .{ .name = "val", .value = v_ident },
        .{ .name = "exclusive", .value = bool_prim, .comptime_parameter = true },
    });

    _ = try ast.decl(.{ .function = .{
        .name = "set",
        .parameters = params,
        .return_type = ret_type,
        .body = ast.addStmtRange(body_start),
        .exported = true,
        .abi_export = false,
        .inlined = false,
        .calling_convention = null,
    } });
}

fn emitDeleteFn(ast: Ast) Lower.Error!void {
    const this_type = try ast.builtinExpr(.This, &.{});
    const k_ident = try ast.ident("K");
    const v_ident = try ast.ident("V");
    const entry_ident = try ast.ident("Entry");
    const alloc_type = try ast.stdPath(&.{ "mem", "Allocator" });
    const bool_prim = try ast.prim(.bool);
    const u8_prim = try ast.prim(.u8);
    const u32_prim = try ast.prim(.u32);
    const u64_prim = try ast.prim(.u64);
    const opt_v = try ast.expr(.{ .optional_type = v_ident });
    const ret_tuple = try ast.expr(.{ .tuple_type = try ast.exprs(&.{ this_type, opt_v }) });
    const ret_type = try ast.expr(.{ .error_union = .{ .payload = ret_tuple, .errors = &.{"OutOfMemory"} } });
    const self_id = try ast.ident("self");
    const alloc_id = try ast.ident("allocator");
    const key_id = try ast.ident("key");
    const excl_id = try ast.ident("exclusive");
    const zero = try ast.intLit(0);
    const one = try ast.intLit(1);
    const nil = try ast.expr(.{ .null_value = {} });
    const empty_obj = try ast.expr(.{ .object = .{ .type_expr = null, .fields = .{ .start = 0, .len = 0 } } });
    const alloc_fn = try ast.fld(alloc_id, "alloc");
    const self_entries = try ast.fld(self_id, "entries");
    const self_len = try ast.fld(self_id, "len");
    const self_cap = try ast.fld(self_id, "cap");
    const self_ctrl = try ast.fld(self_id, "ctrl");
    const self_slots = try ast.fld(self_id, "slots");
    const self_mask = try ast.fld(self_id, "bucket_mask");
    const found_id = try ast.ident("found_bucket");
    const del_slot_id = try ast.ident("del_slot");
    const prev_id = try ast.ident("prev");
    const bcount_id = try ast.ident("bcount");
    const res_id = try ast.ident("res");
    // Miss fast path: 0 allocations; clear cap when non-exclusive so a later unique update cannot mutate shared storage.
    const out_id = try ast.ident("out");
    const miss_clear_start = ast.nodes.statements.tags.items.len;
    _ = try ast.stmt(.{ .variable = .{ .name = "out", .value = self_id } });
    _ = try ast.stmt(.{ .assignment = .{ .target = try ast.fld(out_id, "cap"), .value = zero } });
    _ = try ast.stmt(.{ .result = try ast.expr(.{ .tuple = try ast.exprs(&.{ out_id, nil }) }) });
    const miss_clear_block = ast.addStmtRange(miss_clear_start);
    const miss_start = ast.nodes.statements.tags.items.len;

    _ = try ast.stmt(.{ .branch = .{
        .condition = try ast.expr(.{ .unary = .{ .operator = .not, .operand = excl_id } }),
        .yes = miss_clear_block,
        .no = .{},
    } });

    _ = try ast.stmt(.{ .result = try ast.expr(.{ .tuple = try ast.exprs(&.{ self_id, nil }) }) });

    const miss_block = ast.addStmtRange(miss_start);

    const find_call = try ast.callExpr(try ast.fld(self_id, "findBucket"), &.{
        key_id,
        try ast.callExpr(try ast.ident("hashKey"), &.{key_id}),
    });

    const hit_found_start = ast.nodes.statements.tags.items.len;

    _ = try ast.stmt(.{ .result = try ast.ident("b") });

    const hit_found_block = ast.addStmtRange(hit_found_start);
    // len == 1 fast path
    const bi_zero_id = try ast.ident("zi");
    const zero_ctrl_loop_start = ast.nodes.statements.tags.items.len;
    _ = try ast.stmt(.{ .assignment = .{ .target = try ast.idx(self_ctrl, bi_zero_id), .value = zero } });
    _ = try ast.stmt(.{ .assignment = .{ .target = bi_zero_id, .value = try ast.bin(.add, bi_zero_id, one) } });
    const zero_ctrl_loop = ast.addStmtRange(zero_ctrl_loop_start);
    const one_excl_yes_start = ast.nodes.statements.tags.items.len;
    _ = try ast.stmt(.{ .variable = .{ .name = "zi", .type_expr = u32_prim, .value = zero } });
    _ = try ast.stmt(.{ .while_loop = .{ .condition = try ast.bin(.less_equal, bi_zero_id, self_mask), .body = zero_ctrl_loop } });
    _ = try ast.stmt(.{ .variable = .{ .name = "res", .value = self_id } });
    _ = try ast.stmt(.{ .assignment = .{ .target = try ast.fld(res_id, "len"), .value = zero } });
    _ = try ast.stmt(.{ .result = try ast.expr(.{ .tuple = try ast.exprs(&.{ res_id, prev_id }) }) });
    const one_excl_yes = ast.addStmtRange(one_excl_yes_start);
    const one_yes_start = ast.nodes.statements.tags.items.len;

    _ = try ast.stmt(.{ .branch = .{
        .condition = try ast.bin(.logical_and, excl_id, try ast.bin(.not_equal, self_cap, zero)),
        .yes = one_excl_yes,
        .no = .{},
    } });

    _ = try ast.stmt(.{ .result = try ast.expr(.{ .tuple = try ast.exprs(&.{ empty_obj, prev_id }) }) });

    const one_yes = ast.addStmtRange(one_yes_start);
    // Exclusive vs COW res initialization
    const new_entries_id = try ast.ident("new_entries");
    const new_ctrl_id = try ast.ident("new_ctrl");
    const new_slots_id = try ast.ident("new_slots");
    const res_excl_yes_start = ast.nodes.statements.tags.items.len;
    _ = try ast.stmt(.{ .assignment = .{ .target = res_id, .value = self_id } });

    const res_excl_yes = ast.addStmtRange(res_excl_yes_start);

    const cow_res_obj = try ast.expr(.{ .object = .{
        .type_expr = null,
        .fields = try ast.fields(&.{
            .{ .name = "entries", .value = try ast.fld(new_entries_id, "ptr") },
            .{ .name = "len", .value = self_len },
            .{ .name = "cap", .value = self_len },
            .{ .name = "ctrl", .value = try ast.fld(new_ctrl_id, "ptr") },
            .{ .name = "slots", .value = try ast.fld(new_slots_id, "ptr") },
            .{ .name = "bucket_mask", .value = self_mask },
        }),
    } });

    const res_excl_no_start = ast.nodes.statements.tags.items.len;
    _ = try ast.stmt(.{ .constant = .{ .name = "new_entries", .value = try ast.expr(.{ .try_value = try ast.callExpr(alloc_fn, &.{ entry_ident, self_len }) }) } });
    _ = try ast.stmt(.{ .constant = .{ .name = "new_ctrl", .value = try ast.expr(.{ .try_value = try ast.callExpr(alloc_fn, &.{ u8_prim, bcount_id }) }) } });
    _ = try ast.stmt(.{ .constant = .{ .name = "new_slots", .value = try ast.expr(.{ .try_value = try ast.callExpr(alloc_fn, &.{ u32_prim, bcount_id }) }) } });
    _ = try ast.stmt(.{ .expression = try ast.builtinExpr(.memcpy, &.{ new_entries_id, try ast.slc(self_entries, zero, self_len) }) });
    _ = try ast.stmt(.{ .expression = try ast.builtinExpr(.memcpy, &.{ new_ctrl_id, try ast.slc(self_ctrl, zero, bcount_id) }) });
    _ = try ast.stmt(.{ .expression = try ast.builtinExpr(.memcpy, &.{ new_slots_id, try ast.slc(self_slots, zero, bcount_id) }) });
    _ = try ast.stmt(.{ .assignment = .{ .target = res_id, .value = cow_res_obj } });
    const res_excl_no = ast.addStmtRange(res_excl_no_start);
    // Backward-shift delete in res.ctrl / res.slots before shifting res.entries
    const hole_id = try ast.ident("hole");
    const cur_id = try ast.ident("cur");
    const slot_id = try ast.ident("slot");
    const ideal_id = try ast.ident("ideal");
    const dcur_id = try ast.ident("dist_cur");
    const dhole_id = try ast.ident("dist_hole");
    const res_entries = try ast.fld(res_id, "entries");
    const res_ctrl = try ast.fld(res_id, "ctrl");
    const res_slots = try ast.fld(res_id, "slots");
    const res_mask = try ast.fld(res_id, "bucket_mask");
    const shift_yes_start = ast.nodes.statements.tags.items.len;
    _ = try ast.stmt(.{ .assignment = .{ .target = try ast.idx(res_ctrl, hole_id), .value = try ast.idx(res_ctrl, cur_id) } });
    _ = try ast.stmt(.{ .assignment = .{ .target = try ast.idx(res_slots, hole_id), .value = slot_id } });
    _ = try ast.stmt(.{ .assignment = .{ .target = hole_id, .value = cur_id } });

    const shift_yes = ast.addStmtRange(shift_yes_start);
    const entry_key_slot = try ast.fld(try ast.idx(res_entries, slot_id), "key");

    const ideal_expr = try ast.asType(u32_prim, try ast.intCast(try ast.builtinExpr(.rem, &.{
        try ast.callExpr(try ast.ident("hashKey"), &.{entry_key_slot}),
        try ast.asType(u64_prim, bcount_id),
    })));

    const dist_cur_expr = try ast.expr(.{ .conditional = .{
        .condition = try ast.bin(.greater_equal, cur_id, ideal_id),
        .yes = try ast.bin(.subtract, cur_id, ideal_id),
        .no = try ast.bin(.add, try ast.bin(.subtract, bcount_id, ideal_id), cur_id),
    } });

    const dist_hole_expr = try ast.expr(.{ .conditional = .{
        .condition = try ast.bin(.greater_equal, cur_id, hole_id),
        .yes = try ast.bin(.subtract, cur_id, hole_id),
        .no = try ast.bin(.add, try ast.bin(.subtract, bcount_id, hole_id), cur_id),
    } });

    const next_cur = try ast.expr(.{ .conditional = .{
        .condition = try ast.bin(.equal, cur_id, res_mask),
        .yes = zero,
        .no = try ast.bin(.add, cur_id, one),
    } });

    const bshift_loop_start = ast.nodes.statements.tags.items.len;

    _ = try ast.stmt(.{ .constant = .{ .name = "slot", .value = try ast.idx(res_slots, cur_id) } });
    _ = try ast.stmt(.{ .constant = .{ .name = "ideal", .type_expr = u32_prim, .value = ideal_expr } });
    _ = try ast.stmt(.{ .constant = .{ .name = "dist_cur", .type_expr = u32_prim, .value = dist_cur_expr } });
    _ = try ast.stmt(.{ .constant = .{ .name = "dist_hole", .type_expr = u32_prim, .value = dist_hole_expr } });

    _ = try ast.stmt(.{ .branch = .{
        .condition = try ast.bin(.greater_equal, dcur_id, dhole_id),
        .yes = shift_yes,
        .no = .{},
    } });

    _ = try ast.stmt(.{ .assignment = .{ .target = cur_id, .value = next_cur } });

    const bshift_loop = ast.addStmtRange(bshift_loop_start);
    // Shift res.entries[del_slot+1..res.len] left
    const ei_id = try ast.ident("ei");
    const e_shift_start = ast.nodes.statements.tags.items.len;

    _ = try ast.stmt(.{ .assignment = .{ .target = try ast.idx(res_entries, ei_id), .value = try ast.idx(res_entries, try ast.bin(.add, ei_id, one)) } });
    _ = try ast.stmt(.{ .assignment = .{ .target = ei_id, .value = try ast.bin(.add, ei_id, one) } });
    const e_shift_loop = ast.addStmtRange(e_shift_start);
    // Update shifted slot indices in res.slots
    const bi_id = try ast.ident("bi");
    const dec_slot_start = ast.nodes.statements.tags.items.len;

    _ = try ast.stmt(.{ .assignment = .{ .target = try ast.idx(res_slots, bi_id), .value = try ast.bin(.subtract, try ast.idx(res_slots, bi_id), one) } });

    const dec_slot_yes = ast.addStmtRange(dec_slot_start);
    const slot_upd_start = ast.nodes.statements.tags.items.len;

    _ = try ast.stmt(.{ .branch = .{
        .condition = try ast.bin(
            .logical_and,
            try ast.bin(.not_equal, try ast.idx(res_ctrl, bi_id), zero),
            try ast.bin(.greater, try ast.idx(res_slots, bi_id), del_slot_id),
        ),
        .yes = dec_slot_yes,
        .no = .{},
    } });

    _ = try ast.stmt(.{ .assignment = .{ .target = bi_id, .value = try ast.bin(.add, bi_id, one) } });

    const slot_upd_loop = ast.addStmtRange(slot_upd_start);

    const init_cur = try ast.expr(.{ .conditional = .{
        .condition = try ast.bin(.equal, hole_id, res_mask),
        .yes = zero,
        .no = try ast.bin(.add, hole_id, one),
    } });

    const body_start = ast.nodes.statements.tags.items.len;

    _ = try ast.stmt(.{ .constant = .{
        .name = "found_bucket",
        .value = try ast.expr(.{ .conditional = .{
            .condition = find_call,
            .capture = "b",
            .yes = try ast.ident("b"),
            .no = try ast.expr(.{ .block = .{ .label = "", .statements = miss_block } }),
        } }),
    } });

    _ = hit_found_block;
    _ = try ast.stmt(.{ .constant = .{ .name = "del_slot", .value = try ast.idx(self_slots, found_id) } });
    _ = try ast.stmt(.{ .constant = .{ .name = "prev", .type_expr = opt_v, .value = try ast.fld(try ast.idx(self_entries, del_slot_id), "val") } });
    _ = try ast.stmt(.{ .branch = .{ .condition = try ast.bin(.equal, self_len, one), .yes = one_yes, .no = .{} } });
    _ = try ast.stmt(.{ .constant = .{ .name = "bcount", .type_expr = u32_prim, .value = try ast.bin(.add, self_mask, one) } });
    _ = try ast.stmt(.{ .variable = .{ .name = "res", .type_expr = this_type, .value = try ast.expr(.{ .undefined_value = {} }) } });

    _ = try ast.stmt(.{ .branch = .{
        .condition = try ast.bin(.logical_and, excl_id, try ast.bin(.not_equal, self_cap, zero)),
        .yes = res_excl_yes,
        .no = res_excl_no,
    } });

    _ = try ast.stmt(.{ .variable = .{ .name = "hole", .type_expr = u32_prim, .value = found_id } });
    _ = try ast.stmt(.{ .variable = .{ .name = "cur", .type_expr = u32_prim, .value = init_cur } });
    _ = try ast.stmt(.{ .while_loop = .{ .condition = try ast.bin(.not_equal, try ast.idx(res_ctrl, cur_id), zero), .body = bshift_loop } });
    _ = try ast.stmt(.{ .assignment = .{ .target = try ast.idx(res_ctrl, hole_id), .value = zero } });
    _ = try ast.stmt(.{ .variable = .{ .name = "ei", .type_expr = u32_prim, .value = del_slot_id } });

    _ = try ast.stmt(.{ .while_loop = .{
        .condition = try ast.bin(.less, try ast.bin(.add, ei_id, one), try ast.fld(res_id, "len")),
        .body = e_shift_loop,
    } });

    _ = try ast.stmt(.{ .assignment = .{ .target = try ast.fld(res_id, "len"), .value = try ast.bin(.subtract, try ast.fld(res_id, "len"), one) } });
    _ = try ast.stmt(.{ .variable = .{ .name = "bi", .type_expr = u32_prim, .value = zero } });
    _ = try ast.stmt(.{ .while_loop = .{ .condition = try ast.bin(.less, bi_id, bcount_id), .body = slot_upd_loop } });
    _ = try ast.stmt(.{ .result = try ast.expr(.{ .tuple = try ast.exprs(&.{ res_id, prev_id }) }) });

    const params = try ast.fields(&.{
        .{ .name = "self", .value = this_type },
        .{ .name = "allocator", .value = alloc_type },
        .{ .name = "key", .value = k_ident },
        .{ .name = "exclusive", .value = bool_prim, .comptime_parameter = true },
    });

    _ = try ast.decl(.{ .function = .{
        .name = "delete",
        .parameters = params,
        .return_type = ret_type,
        .body = ast.addStmtRange(body_start),
        .exported = true,
        .abi_export = false,
        .inlined = false,
        .calling_convention = null,
    } });
}

fn emitPromoteEpochFn(ast: Ast) Lower.Error!void {
    const this_type = try ast.builtinExpr(.This, &.{});
    const k_ident = try ast.ident("K");
    const v_ident = try ast.ident("V");
    const entry_ident = try ast.ident("Entry");
    const alloc_type = try ast.stdPath(&.{ "mem", "Allocator" });
    const anytype_prim = try ast.prim(.@"anytype");
    const u8_prim = try ast.prim(.u8);
    const u32_prim = try ast.prim(.u32);
    const usize_prim = try ast.prim(.usize);
    const ret_type = try ast.expr(.{ .error_union = .{ .payload = this_type, .errors = null, .inferred = true } });
    const self_id = try ast.ident("self");
    const dst_id = try ast.ident("dst");
    const src_id = try ast.ident("src_arena");
    const map_id = try ast.ident("map");
    const map_alloc_id = try ast.ident("map_alloc");
    const stats_id = try ast.ident("stats");
    const claim_id = try ast.ident("claim");
    const promote_fn_id = try ast.ident("promoteFn");
    const ac_fn_id = try ast.ident("arenaContainsFn");
    const zero = try ast.intLit(0);
    const one = try ast.intLit(1);
    const empty_obj = try ast.expr(.{ .object = .{ .type_expr = null, .fields = .{ .start = 0, .len = 0 } } });
    const self_entries = try ast.fld(self_id, "entries");
    const self_len = try ast.fld(self_id, "len");
    const self_ctrl = try ast.fld(self_id, "ctrl");
    const self_slots = try ast.fld(self_id, "slots");
    const self_mask = try ast.fld(self_id, "bucket_mask");
    const len_zero_yes_start = ast.nodes.statements.tags.items.len;
    _ = try ast.stmt(.{ .result = empty_obj });

    const len_zero_yes = ast.addStmtRange(len_zero_yes_start);

    const not_in_arena = try ast.expr(.{ .unary = .{
        .operator = .not,
        .operand = try ast.callExpr(ac_fn_id, &.{ src_id, try ast.builtinExpr(.intFromPtr, &.{self_entries}) }),
    } });

    const not_arena_yes_start = ast.nodes.statements.tags.items.len;

    _ = try ast.stmt(.{ .result = self_id });

    const not_arena_yes = ast.addStmtRange(not_arena_yes_start);
    const dst_alloc = try ast.fld(dst_id, "alloc");
    const bcount_id = try ast.ident("bcount");
    const new_entries_id = try ast.ident("new_entries");
    const new_ctrl_id = try ast.ident("new_ctrl");
    const new_slots_id = try ast.ident("new_slots");
    const i_id = try ast.ident("i");

    const prom_key = try ast.expr(.{ .try_value = try ast.callExpr(promote_fn_id, &.{
        k_ident,
        dst_id,
        src_id,
        map_id,
        map_alloc_id,
        try ast.fld(try ast.idx(self_entries, i_id), "key"),
        stats_id,
        claim_id,
    }) });

    const prom_val = try ast.expr(.{ .try_value = try ast.callExpr(promote_fn_id, &.{
        v_ident,
        dst_id,
        src_id,
        map_id,
        map_alloc_id,
        try ast.fld(try ast.idx(self_entries, i_id), "val"),
        stats_id,
        claim_id,
    }) });

    const prom_entry = try ast.expr(.{ .object = .{
        .type_expr = null,
        .fields = try ast.fields(&.{
            .{ .name = "key", .value = prom_key },
            .{ .name = "val", .value = prom_val },
        }),
    } });

    const prom_loop_start = ast.nodes.statements.tags.items.len;

    _ = try ast.stmt(.{ .assignment = .{ .target = try ast.idx(new_entries_id, i_id), .value = prom_entry } });
    _ = try ast.stmt(.{ .assignment = .{ .target = i_id, .value = try ast.bin(.add, i_id, one) } });

    const prom_loop = ast.addStmtRange(prom_loop_start);
    const stats_bytes = try ast.fld(stats_id, "bytes");

    const added_bytes = try ast.bin(
        .add,
        try ast.bin(.multiply, try ast.builtinExpr(.sizeOf, &.{entry_ident}), try ast.asType(usize_prim, self_len)),
        try ast.bin(.add, bcount_id, try ast.bin(.multiply, try ast.builtinExpr(.sizeOf, &.{u32_prim}), bcount_id)),
    );

    const ret_obj = try ast.expr(.{ .object = .{
        .type_expr = null,
        .fields = try ast.fields(&.{
            .{ .name = "entries", .value = try ast.fld(new_entries_id, "ptr") },
            .{ .name = "len", .value = self_len },
            .{ .name = "cap", .value = zero },
            .{ .name = "ctrl", .value = try ast.fld(new_ctrl_id, "ptr") },
            .{ .name = "slots", .value = try ast.fld(new_slots_id, "ptr") },
            .{ .name = "bucket_mask", .value = self_mask },
        }),
    } });

    const body_start = ast.nodes.statements.tags.items.len;

    _ = try ast.stmt(.{ .branch = .{ .condition = try ast.bin(.equal, self_len, zero), .yes = len_zero_yes, .no = .{} } });
    _ = try ast.stmt(.{ .branch = .{ .condition = not_in_arena, .yes = not_arena_yes, .no = .{} } });
    _ = try ast.stmt(.{ .constant = .{ .name = "bcount", .type_expr = usize_prim, .value = try ast.bin(.add, try ast.asType(usize_prim, self_mask), one) } });
    _ = try ast.stmt(.{ .constant = .{ .name = "new_entries", .value = try ast.expr(.{ .try_value = try ast.callExpr(dst_alloc, &.{ entry_ident, self_len }) }) } });
    _ = try ast.stmt(.{ .constant = .{ .name = "new_ctrl", .value = try ast.expr(.{ .try_value = try ast.callExpr(dst_alloc, &.{ u8_prim, bcount_id }) }) } });
    _ = try ast.stmt(.{ .constant = .{ .name = "new_slots", .value = try ast.expr(.{ .try_value = try ast.callExpr(dst_alloc, &.{ u32_prim, bcount_id }) }) } });
    _ = try ast.stmt(.{ .expression = try ast.builtinExpr(.memcpy, &.{ new_ctrl_id, try ast.slc(self_ctrl, zero, bcount_id) }) });
    _ = try ast.stmt(.{ .expression = try ast.builtinExpr(.memcpy, &.{ new_slots_id, try ast.slc(self_slots, zero, bcount_id) }) });
    _ = try ast.stmt(.{ .variable = .{ .name = "i", .type_expr = u32_prim, .value = zero } });
    _ = try ast.stmt(.{ .while_loop = .{ .condition = try ast.bin(.less, i_id, self_len), .body = prom_loop } });
    _ = try ast.stmt(.{ .assignment = .{ .target = stats_bytes, .value = try ast.bin(.add, stats_bytes, added_bytes) } });
    _ = try ast.stmt(.{ .result = ret_obj });

    const params = try ast.fields(&.{
        .{ .name = "self", .value = this_type },
        .{ .name = "dst", .value = alloc_type },
        .{ .name = "src_arena", .value = anytype_prim },
        .{ .name = "map", .value = anytype_prim },
        .{ .name = "map_alloc", .value = alloc_type },
        .{ .name = "stats", .value = anytype_prim },
        .{ .name = "claim", .value = anytype_prim },
        .{ .name = "promoteFn", .value = anytype_prim, .comptime_parameter = true },
        .{ .name = "arenaContainsFn", .value = anytype_prim, .comptime_parameter = true },
    });

    _ = try ast.decl(.{ .function = .{
        .name = "promoteEpoch",
        .parameters = params,
        .return_type = ret_type,
        .body = ast.addStmtRange(body_start),
        .exported = true,
        .abi_export = false,
        .inlined = false,
        .calling_convention = null,
    } });
}

fn buildZxSetContainer(ast: Ast) Lower.Error!node.ExpressionId {
    const k_ident = try ast.ident("K");
    const void_prim = try ast.prim(.void);
    const bool_prim = try ast.prim(.bool);
    const u64_prim = try ast.prim(.u64);
    const this_type = try ast.builtinExpr(.This, &.{});
    const alloc_type = try ast.stdPath(&.{ "mem", "Allocator" });
    const inner_type = try ast.callExpr(try ast.ident("ZxMap"), &.{ k_ident, void_prim });
    const empty_obj = try ast.expr(.{ .object = .{ .type_expr = null, .fields = .{ .start = 0, .len = 0 } } });
    const ret_tuple = try ast.expr(.{ .tuple_type = try ast.exprs(&.{ this_type, bool_prim }) });
    const ret_fallible = try ast.expr(.{ .error_union = .{ .payload = ret_tuple, .errors = &.{"OutOfMemory"} } });
    const self_id = try ast.ident("self");
    const alloc_id = try ast.ident("allocator");
    const key_id = try ast.ident("key");
    const excl_id = try ast.ident("exclusive");
    const self_inner = try ast.fld(self_id, "inner");
    const unit_val = try ast.expr(.{ .unit = {} });
    const nil = try ast.expr(.{ .null_value = {} });
    const set_decls_start: u32 = @intCast(ast.nodes.declaration_rows.tags.items.len);
    // 1. size(self) u64
    const sz_start = ast.nodes.statements.tags.items.len;

    _ = try ast.stmt(.{ .result = try ast.callExpr(try ast.fld(self_inner, "size"), &.{}) });
    const sz_params = try ast.fields(&.{.{ .name = "self", .value = this_type }});
    _ = try ast.decl(.{ .function = .{ .name = "size", .parameters = sz_params, .return_type = u64_prim, .body = ast.addStmtRange(sz_start), .exported = true, .abi_export = false, .inlined = false, .calling_convention = null } });

    // 2. has(self, key) bool
    const has_start = ast.nodes.statements.tags.items.len;

    _ = try ast.stmt(.{ .result = try ast.callExpr(try ast.fld(self_inner, "has"), &.{key_id}) });

    const has_params = try ast.fields(&.{
        .{ .name = "self", .value = this_type },
        .{ .name = "key", .value = k_ident },
    });

    _ = try ast.decl(.{ .function = .{ .name = "has", .parameters = has_params, .return_type = bool_prim, .body = ast.addStmtRange(has_start), .exported = true, .abi_export = false, .inlined = false, .calling_convention = null } });

    // 3. add(self, allocator, key, comptime exclusive) error{OutOfMemory}!struct { @This(), bool }
    const add_res_id = try ast.ident("res");
    const add_call = try ast.expr(.{ .try_value = try ast.callExpr(try ast.fld(self_inner, "set"), &.{ alloc_id, key_id, unit_val, excl_id }) });

    const add_wrap = try ast.expr(.{ .object = .{
        .type_expr = null,
        .fields = try ast.fields(&.{.{ .name = "inner", .value = try ast.idx(add_res_id, try ast.intLit(0)) }}),
    } });

    const add_inserted = try ast.bin(.equal, try ast.idx(add_res_id, try ast.intLit(1)), nil);
    const add_start = ast.nodes.statements.tags.items.len;
    _ = try ast.stmt(.{ .constant = .{ .name = "res", .value = add_call } });
    _ = try ast.stmt(.{ .result = try ast.expr(.{ .tuple = try ast.exprs(&.{ add_wrap, add_inserted }) }) });

    const add_params = try ast.fields(&.{
        .{ .name = "self", .value = this_type },
        .{ .name = "allocator", .value = alloc_type },
        .{ .name = "key", .value = k_ident },
        .{ .name = "exclusive", .value = bool_prim, .comptime_parameter = true },
    });

    _ = try ast.decl(.{ .function = .{ .name = "add", .parameters = add_params, .return_type = ret_fallible, .body = ast.addStmtRange(add_start), .exported = true, .abi_export = false, .inlined = false, .calling_convention = null } });

    // 4. delete(self, allocator, key, comptime exclusive) error{OutOfMemory}!struct { @This(), bool }
    const del_res_id = try ast.ident("res");
    const del_call = try ast.expr(.{ .try_value = try ast.callExpr(try ast.fld(self_inner, "delete"), &.{ alloc_id, key_id, excl_id }) });

    const del_wrap = try ast.expr(.{ .object = .{
        .type_expr = null,
        .fields = try ast.fields(&.{.{ .name = "inner", .value = try ast.idx(del_res_id, try ast.intLit(0)) }}),
    } });

    const del_removed = try ast.bin(.not_equal, try ast.idx(del_res_id, try ast.intLit(1)), nil);
    const del_start = ast.nodes.statements.tags.items.len;
    _ = try ast.stmt(.{ .constant = .{ .name = "res", .value = del_call } });
    _ = try ast.stmt(.{ .result = try ast.expr(.{ .tuple = try ast.exprs(&.{ del_wrap, del_removed }) }) });

    const del_params = try ast.fields(&.{
        .{ .name = "self", .value = this_type },
        .{ .name = "allocator", .value = alloc_type },
        .{ .name = "key", .value = k_ident },
        .{ .name = "exclusive", .value = bool_prim, .comptime_parameter = true },
    });

    _ = try ast.decl(.{ .function = .{ .name = "delete", .parameters = del_params, .return_type = ret_fallible, .body = ast.addStmtRange(del_start), .exported = true, .abi_export = false, .inlined = false, .calling_convention = null } });

    const set_fields = try ast.fields(&.{
        .{ .name = "inner", .value = inner_type, .default_value = empty_obj },
    });

    return ast.expr(.{ .container_type = .{
        .fields = set_fields,
        .declarations = .{ .start = set_decls_start, .len = 4 },
    } });
}

/// Lowers `ExpressionKind.Map` (`Map.empty()` / `Set.empty()` or non-empty map literals).
pub fn emitMapLiteral(lowering: *Lower, id: ir.ExprId) Lower.Error!node.ExpressionId {
    const ast = Ast{ .nodes = lowering.builder.nodes, .allocator = lowering.allocator };
    const row = lowering.program.expression(id);
    const entries = row.value.map;

    if (entries.len == 0) {
        return ast.expr(.{ .object = .{ .type_expr = null, .fields = .{ .start = 0, .len = 0 } } });
    }

    lowering.uses_allocator = true;

    const serial = lowering.serial;
    lowering.serial += 1;

    const label = try std.fmt.allocPrint(lowering.allocator, "zx_map_lit_{d}", .{serial});
    const map_var_name = try std.fmt.allocPrint(lowering.allocator, "zx_map_acc_{d}", .{serial});
    const map_var_id = try ast.ident(map_var_name);
    const alloc_id = try ast.ident("allocator");
    const true_val = try ast.expr(.{ .boolean = true });
    const zero_idx = try ast.intLit(0);
    const map_type_expr = try lowering.typeExpr(row.type_id);
    const k_vals = try lowering.allocator.alloc(node.ExpressionId, entries.len);
    const v_vals = try lowering.allocator.alloc(node.ExpressionId, entries.len);

    for (0..entries.len) |i| {
        const entry = entries.at(i);
        k_vals[i] = try lowerArgToAbi(lowering, ast, entry.key);
        v_vals[i] = try lowerArgToAbi(lowering, ast, entry.value);
    }

    const stmts_start = ast.nodes.statements.tags.items.len;
    const empty_obj = try ast.expr(.{ .object = .{ .type_expr = null, .fields = .{ .start = 0, .len = 0 } } });

    _ = try ast.stmt(.{ .variable = .{ .name = map_var_name, .type_expr = map_type_expr, .value = empty_obj } });

    for (0..entries.len) |i| {
        const set_fn = try ast.fld(map_var_id, "set");
        const set_call = try ast.callExpr(set_fn, &.{ alloc_id, k_vals[i], v_vals[i], true_val });
        const checked = try ast.fallible(lowering, set_call);
        const next_map = try ast.idx(checked, zero_idx);

        _ = try ast.stmt(.{ .assignment = .{ .target = map_var_id, .value = next_map } });
    }

    _ = try ast.stmt(.{ .break_value = .{ .label = label, .value = map_var_id } });

    return ast.expr(.{ .block = .{ .label = label, .statements = ast.addStmtRange(stmts_start) } });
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

fn isExclusiveTarget(lowering: *const Lower, id: ir.ExprId, target: ir.ExprId) bool {
    const target_idx = @backingInt(target);

    if (lowering.placement.store_backed.len != 0 and target_idx < lowering.placement.store_backed.len and lowering.placement.store_backed[target_idx]) {
        return false;
    }

    return lowering.plan.get(id).in_place and isTransferred(lowering.plan, target);
}

/// Lowers `ExpressionKind.Length` when target is `.map` or `.set` -> `(target).size()`.
pub fn emitLength(lowering: *Lower, target_expr: ir.ExprId) Lower.Error!node.ExpressionId {
    const ast = Ast{ .nodes = lowering.builder.nodes, .allocator = lowering.allocator };
    const lowered_target = try lowering.expr(target_expr);
    const size_fn = try ast.fld(lowered_target, "size");

    return ast.callExpr(size_fn, &.{});
}

/// Lowers `map_get`, `map_has`, `map_set`, `map_delete`, `set_add`, `set_has`, `set_delete`.
pub fn emitOperation(lowering: *Lower, id: ir.ExprId, op_val: @FieldType(@FieldType(ir.Expression, "value"), "list_operation")) Lower.Error!node.ExpressionId {
    const ast = Ast{ .nodes = lowering.builder.nodes, .allocator = lowering.allocator };
    const op_kind = op_val.kind;
    const target_type = lowering.program.expression(op_val.target).type_id;
    const target_lowered = try lowering.expr(op_val.target);

    switch (op_kind) {
        .map_get => {
            const key_lowered = try lowerArgToAbi(lowering, ast, op_val.arguments[0]);
            const call_node = try ast.callExpr(try ast.fld(target_lowered, "get"), &.{key_lowered});
            const val_type = lowering.program.types.get(target_type).map.value;

            return convertOptionalAbiToState(lowering, ast, val_type, call_node);
        },
        .map_has, .set_has => {
            const key_lowered = try lowerArgToAbi(lowering, ast, op_val.arguments[0]);

            return ast.callExpr(try ast.fld(target_lowered, "has"), &.{key_lowered});
        },
        .map_set => {
            lowering.uses_allocator = true;

            const key_lowered = try lowerArgToAbi(lowering, ast, op_val.arguments[0]);
            const val_lowered = try lowerArgToAbi(lowering, ast, op_val.arguments[1]);
            const alloc_id = try ast.ident("allocator");
            const exclusive_val = try ast.expr(.{ .boolean = isExclusiveTarget(lowering, id, op_val.target) });
            const raw_call = try ast.callExpr(try ast.fld(target_lowered, "set"), &.{ alloc_id, key_lowered, val_lowered, exclusive_val });
            const fallible_call = try ast.fallible(lowering, raw_call);
            const val_type = lowering.program.types.get(target_type).map.value;

            return wrapPairResult(lowering, ast, fallible_call, val_type);
        },
        .map_delete => {
            lowering.uses_allocator = true;

            const key_lowered = try lowerArgToAbi(lowering, ast, op_val.arguments[0]);
            const alloc_id = try ast.ident("allocator");
            const exclusive_val = try ast.expr(.{ .boolean = isExclusiveTarget(lowering, id, op_val.target) });
            const raw_call = try ast.callExpr(try ast.fld(target_lowered, "delete"), &.{ alloc_id, key_lowered, exclusive_val });
            const fallible_call = try ast.fallible(lowering, raw_call);
            const val_type = lowering.program.types.get(target_type).map.value;

            return wrapPairResult(lowering, ast, fallible_call, val_type);
        },
        .set_add, .set_delete => {
            lowering.uses_allocator = true;

            const key_lowered = try lowerArgToAbi(lowering, ast, op_val.arguments[0]);
            const alloc_id = try ast.ident("allocator");
            const exclusive_val = try ast.expr(.{ .boolean = isExclusiveTarget(lowering, id, op_val.target) });
            const method_name = if (op_kind == .set_add) "add" else "delete";
            const raw_call = try ast.callExpr(try ast.fld(target_lowered, method_name), &.{ alloc_id, key_lowered, exclusive_val });
            const fallible_call = try ast.fallible(lowering, raw_call);

            return wrapPairResult(lowering, ast, fallible_call, null);
        },
        else => unreachable,
    }
}

fn wrapPairResult(lowering: *Lower, ast: Ast, pair_expr: node.ExpressionId, opt_val_type: ?ir.TypeId) Lower.Error!node.ExpressionId {
    const serial = lowering.serial;
    lowering.serial += 1;

    const label = try std.fmt.allocPrint(lowering.allocator, "zx_map_op_{d}", .{serial});
    const res_name = try std.fmt.allocPrint(lowering.allocator, "zx_map_res_{d}", .{serial});
    const res_id = try ast.ident(res_name);
    const first_elem = try ast.idx(res_id, try ast.intLit(0));
    const raw_second = try ast.idx(res_id, try ast.intLit(1));
    const second_elem = if (opt_val_type) |vt| try convertOptionalAbiToState(lowering, ast, vt, raw_second) else raw_second;
    const tuple_val = try ast.expr(.{ .tuple = try ast.exprs(&.{ first_elem, second_elem }) });
    const stmts_start = ast.nodes.statements.tags.items.len;
    _ = try ast.stmt(.{ .constant = .{ .name = res_name, .value = pair_expr } });
    _ = try ast.stmt(.{ .break_value = .{ .label = label, .value = tuple_val } });

    return ast.expr(.{ .block = .{ .label = label, .statements = ast.addStmtRange(stmts_start) } });
}

fn lowerArgToAbi(lowering: *Lower, ast: Ast, arg_id: ir.ExprId) Lower.Error!node.ExpressionId {
    const raw = try lowering.expr(arg_id);

    if (!lowering.state_active) return raw;

    const arg_type = lowering.program.expression(arg_id).type_id;
    const type_row = lowering.program.types.get(arg_type);

    if (type_row == .list) {
        return ast.callExpr(try ast.fld(raw, "view"), &.{});
    }

    if (type_row == .optional) {
        const inner = type_row.optional;

        if (lowering.program.types.get(inner) == .list) {
            const serial = lowering.serial;
            lowering.serial += 1;
            const cap_name = try std.fmt.allocPrint(lowering.allocator, "zx_map_opt_{d}", .{serial});
            const view_call = try ast.callExpr(try ast.fld(try ast.ident(cap_name), "view"), &.{});

            return ast.expr(.{ .conditional = .{
                .condition = raw,
                .capture = cap_name,
                .yes = view_call,
                .no = try ast.expr(.{ .null_value = {} }),
            } });
        }
    }

    return raw;
}

fn convertOptionalAbiToState(lowering: *Lower, ast: Ast, val_type: ir.TypeId, opt_expr: node.ExpressionId) Lower.Error!node.ExpressionId {
    if (!lowering.state_active) return opt_expr;

    const type_row = lowering.program.types.get(val_type);

    if (type_row == .list) {
        const elem_type_expr = try lowering.typeExpr(type_row.list);
        const slice_ctor = try ast.callExpr(try ast.namedRef(lowering, "ZxSlice"), &.{elem_type_expr});
        const from_slice = try ast.fld(slice_ctor, "fromSlice");
        const serial = lowering.serial;
        lowering.serial += 1;
        const cap_name = try std.fmt.allocPrint(lowering.allocator, "zx_map_slice_{d}", .{serial});
        const converted = try ast.callExpr(from_slice, &.{ try ast.ident(cap_name), try ast.expr(.{ .null_value = {} }) });

        return ast.expr(.{ .conditional = .{
            .condition = opt_expr,
            .capture = cap_name,
            .yes = converted,
            .no = try ast.expr(.{ .null_value = {} }),
        } });
    }

    return opt_expr;
}
