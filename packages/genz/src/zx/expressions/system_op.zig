const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const types = @import("../types.zig");
const SystemOpKind = ir.SystemOpKind;

pub fn lower(self: *Lower, id: ir.ExprId) Lower.Error!node.ExpressionId {
    const exprs = &self.program.expressions;
    const row = @backingInt(id);
    const cursor = exprs.lhs[row];
    const count = exprs.rhs[row];
    const op: SystemOpKind = @fromBackingInt(@intCast(exprs.extra[cursor]));
    const flags = exprs.extra[cursor + 1];
    const args = exprs.extra[cursor + 2 .. cursor + 2 + count];
    const result_type: ir.TypeId = @fromBackingInt(exprs.types[row]);

    return switch (op) {
        .spin_loop_hint => try lowerSpinLoopHint(self),
        .atomic_init => try lowerAtomicInit(self, result_type, @fromBackingInt(args[0])),
        .atomic_load => try lowerAtomicLoad(self, @fromBackingInt(args[0]), flags),
        .atomic_store => try lowerAtomicStore(self, @fromBackingInt(args[0]), @fromBackingInt(args[1]), flags),
        .atomic_fetch_add => try lowerAtomicRmw(self, @fromBackingInt(args[0]), @fromBackingInt(args[1]), "Add", flags),
        .atomic_fetch_sub => try lowerAtomicRmw(self, @fromBackingInt(args[0]), @fromBackingInt(args[1]), "Sub", flags),
        .atomic_fetch_or => try lowerAtomicRmw(self, @fromBackingInt(args[0]), @fromBackingInt(args[1]), "Or", flags),
        .atomic_fetch_and => try lowerAtomicRmw(self, @fromBackingInt(args[0]), @fromBackingInt(args[1]), "And", flags),
        .atomic_fetch_xor => try lowerAtomicRmw(self, @fromBackingInt(args[0]), @fromBackingInt(args[1]), "Xor", flags),
        .atomic_cmp_xchg_weak => try lowerAtomicCmpXchg(self, @fromBackingInt(args[0]), @fromBackingInt(args[1]), @fromBackingInt(args[2]), .CmpxchgWeak, flags),
        .atomic_cmp_xchg_strong => try lowerAtomicCmpXchg(self, @fromBackingInt(args[0]), @fromBackingInt(args[1]), @fromBackingInt(args[2]), .CmpxchgStrong, flags),
        .aligned_slice_alloc => try lowerAlignedSliceAlloc(self, result_type, @fromBackingInt(args[0])),
        .aligned_slice_as_slice => try self.expr(@fromBackingInt(args[0])),
        .page_region_map => try lowerPageRegionMap(self, @fromBackingInt(args[0])),
        .page_region_commit => try lowerPageRegionCommit(self, @fromBackingInt(args[0]), @fromBackingInt(args[1]), @fromBackingInt(args[2])),
        .page_region_release => try lowerPageRegionRelease(self, @fromBackingInt(args[0])),
        .page_region_as_aligned_slice => try lowerPageRegionAsAlignedSlice(self, @fromBackingInt(args[0])),
        .aligned_slice_write => try lowerAlignedSliceWrite(self, id, @fromBackingInt(args[0]), @fromBackingInt(args[1]), @fromBackingInt(args[2])),
        .aligned_slice_copy_from => try lowerAlignedSliceCopyFrom(self, id, @fromBackingInt(args[0]), @fromBackingInt(args[1]), @fromBackingInt(args[2])),
        .aligned_slice_fill => try lowerAlignedSliceFill(self, id, @fromBackingInt(args[0]), @fromBackingInt(args[1])),
        .page_region_write => try lowerPageRegionWrite(self, @fromBackingInt(args[0]), @fromBackingInt(args[1]), @fromBackingInt(args[2])),
        .page_region_set_byte => try lowerPageRegionSetByte(self, @fromBackingInt(args[0]), @fromBackingInt(args[1]), @fromBackingInt(args[2])),
        .page_region_into_aligned_slice => try lowerPageRegionIntoAlignedSlice(self, @fromBackingInt(args[0])),
        .fixed_array_filled => try lowerFixedArrayFilled(self, result_type, @fromBackingInt(args[0])),
        .fixed_array_to_array => try lowerFixedArrayToArray(self, @fromBackingInt(args[0])),
    };
}

fn orderName(code: u32) []const u8 {
    return switch (code & 0xff) {
        0 => "unordered",
        1 => "monotonic",
        2 => "acquire",
        3 => "release",
        4 => "acq_rel",
        5 => "seq_cst",
        else => "seq_cst",
    };
}

fn atomicElemType(self: *Lower, atomic_type_id: ir.TypeId) Lower.Error!node.ExpressionId {
    const elem_id: ir.TypeId = @fromBackingInt(self.program.types.first[@backingInt(atomic_type_id)]);

    return types.get(self, self.abi_types, elem_id);
}

fn lowerSpinLoopHint(self: *Lower) Lower.Error!node.ExpressionId {
    const std_id = try emitStd(self);
    const atomic_id = try emitField(self, std_id, "atomic");
    const hint_id = try emitField(self, atomic_id, "spinLoopHint");

    return emitCall(self, hint_id, &.{});
}

fn lowerAtomicInit(self: *Lower, atomic_type_id: ir.TypeId, value_id: ir.ExprId) Lower.Error!node.ExpressionId {
    const val_expr = try self.expr(value_id);
    const elem_type = try atomicElemType(self, atomic_type_id);
    const std_id = try emitStd(self);
    const atomic_id = try emitField(self, std_id, "atomic");
    const value_fn = try emitField(self, atomic_id, "Value");
    const value_type = try emitCall(self, value_fn, &.{elem_type});
    const init_fn = try emitField(self, value_type, "init");

    return emitCall(self, init_fn, &.{val_expr});
}

fn atomicTargetRawPtr(self: *Lower, target_id: ir.ExprId) Lower.Error!struct { elem_type: node.ExpressionId, raw_ptr: node.ExpressionId } {
    const target_type: ir.TypeId = @fromBackingInt(self.program.expressions.types[@backingInt(target_id)]);
    const elem_type = try atomicElemType(self, target_type);
    const target_expr = try self.expr(target_id);
    const raw_field = try emitField(self, target_expr, "raw");
    const raw_ptr = try emitAddressOf(self, raw_field);

    return .{ .elem_type = elem_type, .raw_ptr = raw_ptr };
}

fn lowerAtomicLoad(self: *Lower, target_id: ir.ExprId, flags: u32) Lower.Error!node.ExpressionId {
    const target = try atomicTargetRawPtr(self, target_id);
    const order = try emitEnumLiteral(self, orderName(flags));

    return emitBuiltin(self, .AtomicLoad, &.{ target.elem_type, target.raw_ptr, order });
}

fn lowerAtomicStore(self: *Lower, target_id: ir.ExprId, value_id: ir.ExprId, flags: u32) Lower.Error!node.ExpressionId {
    const target = try atomicTargetRawPtr(self, target_id);
    const val_expr = try self.expr(value_id);
    const order = try emitEnumLiteral(self, orderName(flags));

    return emitBuiltin(self, .AtomicStore, &.{ target.elem_type, target.raw_ptr, val_expr, order });
}

fn lowerAtomicRmw(self: *Lower, target_id: ir.ExprId, value_id: ir.ExprId, op_name: []const u8, flags: u32) Lower.Error!node.ExpressionId {
    const target = try atomicTargetRawPtr(self, target_id);
    const val_expr = try self.expr(value_id);
    const rmw_op = try emitEnumLiteral(self, op_name);
    const order = try emitEnumLiteral(self, orderName(flags));

    return emitBuiltin(self, .AtomicRmw, &.{ target.elem_type, target.raw_ptr, rmw_op, val_expr, order });
}

fn lowerAtomicCmpXchg(self: *Lower, target_id: ir.ExprId, expected_id: ir.ExprId, desired_id: ir.ExprId, builtin_tag: BuiltinTag, flags: u32) Lower.Error!node.ExpressionId {
    const target = try atomicTargetRawPtr(self, target_id);
    const expected_expr = try self.expr(expected_id);
    const desired_expr = try self.expr(desired_id);
    const ok_order = try emitEnumLiteral(self, orderName(flags));
    const fail_order = try emitEnumLiteral(self, orderName(flags >> 8));

    return emitBuiltin(self, builtin_tag, &.{ target.elem_type, target.raw_ptr, expected_expr, desired_expr, ok_order, fail_order });
}

fn lowerAlignedSliceAlloc(self: *Lower, slice_type_id: ir.TypeId, count_id: ir.ExprId) Lower.Error!node.ExpressionId {
    self.uses_allocator = true;

    const type_row = @backingInt(slice_type_id);
    const elem_id: ir.TypeId = @fromBackingInt(self.program.types.first[type_row]);
    const alignment: u64 = self.program.types.second[type_row];
    const elem_type = try types.get(self, self.abi_types, elem_id);
    const count_expr = try self.expr(count_id);
    const alloc_id = try emitIdentifier(self, "allocator");
    const aligned_alloc_fn = try emitField(self, alloc_id, "alignedAlloc");
    const from_units = try emitEnumLiteral(self, "fromByteUnits");
    const align_lit = try emitInteger(self, alignment);
    const align_expr = try emitCall(self, from_units, &.{align_lit});
    const cast_count = try emitBuiltin(self, .IntCast, &.{count_expr});
    const alloc_call = try emitCall(self, aligned_alloc_fn, &.{ elem_type, align_expr, cast_count });
    const try_alloc = try emitTryValue(self, alloc_call);
    const raw_ref = try emitIdentifier(self, "raw");
    const std_id = try emitStd(self);
    const mem_id = try emitField(self, std_id, "mem");
    const zeroes_fn = try emitField(self, mem_id, "zeroes");
    const zero_val = try emitCall(self, zeroes_fn, &.{elem_type});
    const memset_call = try emitBuiltin(self, .Memset, &.{ raw_ref, zero_val });
    self.serial += 1;

    const label = try std.fmt.allocPrint(self.allocator, "zx_aligned_{d}", .{self.serial});
    const stmts = &self.builder.nodes.statements;
    const start: u32 = @intCast(stmts.tags.items.len);

    try emitConstantStmt(self, "raw", try_alloc);
    try emitExpressionStmt(self, memset_call);
    try emitBreakValueStmt(self, label, raw_ref);

    return emitBlock(self, label, start, 3);
}

fn lowerPageRegionMap(self: *Lower, size_id: ir.ExprId) Lower.Error!node.ExpressionId {
    const size_expr = try self.expr(size_id);
    const zx_id = try emitIdentifier(self, "zx");
    const pr_id = try emitField(self, zx_id, "PageRegion");
    const map_fn = try emitField(self, pr_id, "map");
    const call_expr = try emitCall(self, map_fn, &.{size_expr});

    return emitTryValue(self, call_expr);
}

fn lowerPageRegionCommit(self: *Lower, target_id: ir.ExprId, offset_id: ir.ExprId, size_id: ir.ExprId) Lower.Error!node.ExpressionId {
    const target_expr = try self.expr(target_id);
    const offset_expr = try self.expr(offset_id);
    const size_expr = try self.expr(size_id);
    const commit_fn = try emitField(self, target_expr, "commit");
    const call_expr = try emitCall(self, commit_fn, &.{ offset_expr, size_expr });

    return emitTryValue(self, call_expr);
}

fn lowerPageRegionRelease(self: *Lower, target_id: ir.ExprId) Lower.Error!node.ExpressionId {
    const target_expr = try self.expr(target_id);
    const release_fn = try emitField(self, target_expr, "release");

    return emitCall(self, release_fn, &.{});
}

fn lowerPageRegionAsAlignedSlice(self: *Lower, target_id: ir.ExprId) Lower.Error!node.ExpressionId {
    const target_expr = try self.expr(target_id);
    const as_fn = try emitField(self, target_expr, "asAlignedSlice");

    return emitCall(self, as_fn, &.{});
}

fn lowerAlignedSliceWrite(
    self: *Lower,
    op_id: ir.ExprId,
    target_id: ir.ExprId,
    index_id: ir.ExprId,
    value_id: ir.ExprId,
) Lower.Error!node.ExpressionId {
    if (!self.plan.get(op_id).in_place) {
        return emitCompileError(self, "error[ownership-conflict]: cannot mutate non-unique AlignedSlice");
    }

    const target_expr = try self.expr(target_id);
    const index_expr = try self.expr(index_id);
    const value_expr = try self.expr(value_id);

    self.serial += 1;

    const label = try std.fmt.allocPrint(self.allocator, "zx_aligned_w_{d}", .{self.serial});
    const slice_name = try std.fmt.allocPrint(self.allocator, "__zx_as_slice_{d}", .{self.serial});
    const idx_name = try std.fmt.allocPrint(self.allocator, "__zx_as_idx_{d}", .{self.serial});
    const slice_ref = try emitIdentifier(self, slice_name);
    const idx_ref = try emitIdentifier(self, idx_name);
    const slice_len = try emitField(self, slice_ref, "len");
    const oob_cond = try emitBinary(self, .GreaterEqual, idx_ref, slice_len);
    const err_val = try emitErrorValue(self, "IndexOutOfBounds");
    const mutable_slice = try emitBuiltin(self, .ConstCast, &.{slice_ref});
    const cast_idx = try emitBuiltin(self, .IntCast, &.{idx_ref});
    const slot = try emitIndex(self, mutable_slice, cast_idx);
    const unit_val = try emitUnit(self);
    const stmts = &self.builder.nodes.statements;
    const yes_start: u32 = @intCast(stmts.tags.items.len);

    try emitResultStmt(self, err_val);

    const block_start: u32 = @intCast(stmts.tags.items.len);

    try emitConstantStmt(self, slice_name, target_expr);
    try emitConstantStmt(self, idx_name, index_expr);
    try emitBranchStmt(self, oob_cond, yes_start, 1);
    try emitAssignmentStmt(self, slot, value_expr);
    try emitBreakValueStmt(self, label, unit_val);

    return emitBlock(self, label, block_start, 5);
}

fn lowerAlignedSliceCopyFrom(
    self: *Lower,
    op_id: ir.ExprId,
    target_id: ir.ExprId,
    offset_id: ir.ExprId,
    src_id: ir.ExprId,
) Lower.Error!node.ExpressionId {
    if (!self.plan.get(op_id).in_place) {
        return emitCompileError(self, "error[ownership-conflict]: cannot mutate non-unique AlignedSlice");
    }

    const target_type_row = self.program.expressions.types[@backingInt(target_id)];
    const elem_id: ir.TypeId = @fromBackingInt(self.program.types.first[target_type_row]);
    const elem_type = try types.get(self, self.abi_types, elem_id);
    const src_slice_type = try emitConstSlice(self, elem_type);
    const target_expr = try self.expr(target_id);
    const offset_expr = try self.expr(offset_id);
    const src_expr = try self.expr(src_id);
    self.serial += 1;

    const label = try std.fmt.allocPrint(self.allocator, "zx_aligned_c_{d}", .{self.serial});
    const slice_name = try std.fmt.allocPrint(self.allocator, "__zx_as_slice_{d}", .{self.serial});
    const off_name = try std.fmt.allocPrint(self.allocator, "__zx_as_off_{d}", .{self.serial});
    const src_name = try std.fmt.allocPrint(self.allocator, "__zx_as_src_{d}", .{self.serial});
    const dst_name = try std.fmt.allocPrint(self.allocator, "__zx_as_dst_{d}", .{self.serial});
    const slice_ref = try emitIdentifier(self, slice_name);
    const off_ref = try emitIdentifier(self, off_name);
    const src_ref = try emitIdentifier(self, src_name);
    const dst_ref = try emitIdentifier(self, dst_name);
    const slice_len = try emitField(self, slice_ref, "len");
    const src_len = try emitField(self, src_ref, "len");
    const off_gt_len = try emitBinary(self, .Greater, off_ref, slice_len);
    const usize_type = try emitPrimitive(self, .Usize);
    const cast_off = try emitBuiltin(self, .IntCast, &.{off_ref});
    const off_usize = try emitBuiltin(self, .As, &.{ usize_type, cast_off });
    const remaining = try emitBinary(self, .Subtract, slice_len, off_usize);
    const src_gt_rem = try emitBinary(self, .Greater, src_len, remaining);
    const oob_cond = try emitBinary(self, .LogicalOr, off_gt_len, src_gt_rem);
    const err_val = try emitErrorValue(self, "IndexOutOfBounds");
    const mutable_slice = try emitBuiltin(self, .ConstCast, &.{slice_ref});
    const tail_slice = try emitSlice(self, mutable_slice, cast_off, null);
    const zero_lit = try emitInteger(self, 0);
    const dst_slice = try emitSlice(self, tail_slice, zero_lit, src_len);
    const src_nonempty = try emitBinary(self, .Greater, src_len, zero_lit);
    const dst_ptr = try emitField(self, dst_ref, "ptr");
    const src_ptr = try emitField(self, src_ref, "ptr");
    const dst_addr = try emitBuiltin(self, .IntFromPtr, &.{dst_ptr});
    const src_addr = try emitBuiltin(self, .IntFromPtr, &.{src_ptr});
    const fwd_cond = try emitBinary(self, .LessEqual, dst_addr, src_addr);
    const std_id = try emitStd(self);
    const mem_id = try emitField(self, std_id, "mem");
    const copy_fwd_fn = try emitField(self, mem_id, "copyForwards");
    const copy_bwd_fn = try emitField(self, mem_id, "copyBackwards");
    const copy_fwd_call = try emitCall(self, copy_fwd_fn, &.{ elem_type, dst_ref, src_ref });
    const copy_bwd_call = try emitCall(self, copy_bwd_fn, &.{ elem_type, dst_ref, src_ref });
    const unit_val = try emitUnit(self);
    const stmts = &self.builder.nodes.statements;
    const oob_yes_start: u32 = @intCast(stmts.tags.items.len);

    try emitResultStmt(self, err_val);

    const fwd_start: u32 = @intCast(stmts.tags.items.len);

    try emitExpressionStmt(self, copy_fwd_call);

    const bwd_start: u32 = @intCast(stmts.tags.items.len);

    try emitExpressionStmt(self, copy_bwd_call);

    const copy_yes_start: u32 = @intCast(stmts.tags.items.len);

    try emitConstantStmt(self, dst_name, dst_slice);
    try emitIfElseStmt(self, fwd_cond, fwd_start, 1, bwd_start, 1);

    const block_start: u32 = @intCast(stmts.tags.items.len);

    try emitConstantStmt(self, slice_name, target_expr);
    try emitConstantStmt(self, off_name, offset_expr);
    try emitConstantStmtWithType(self, src_name, src_slice_type, src_expr);
    try emitBranchStmt(self, oob_cond, oob_yes_start, 1);
    try emitBranchStmt(self, src_nonempty, copy_yes_start, 2);
    try emitBreakValueStmt(self, label, unit_val);

    return emitBlock(self, label, block_start, 6);
}

fn lowerAlignedSliceFill(
    self: *Lower,
    op_id: ir.ExprId,
    target_id: ir.ExprId,
    value_id: ir.ExprId,
) Lower.Error!node.ExpressionId {
    if (!self.plan.get(op_id).in_place) {
        return emitCompileError(self, "error[ownership-conflict]: cannot mutate non-unique AlignedSlice");
    }

    const target_expr = try self.expr(target_id);
    const value_expr = try self.expr(value_id);
    const mutable_slice = try emitBuiltin(self, .ConstCast, &.{target_expr});

    return emitBuiltin(self, .Memset, &.{ mutable_slice, value_expr });
}

fn lowerPageRegionWrite(
    self: *Lower,
    target_id: ir.ExprId,
    offset_id: ir.ExprId,
    src_id: ir.ExprId,
) Lower.Error!node.ExpressionId {
    const target_expr = try self.expr(target_id);
    const offset_expr = try self.expr(offset_id);
    const src_expr = try self.expr(src_id);
    const write_fn = try emitField(self, target_expr, "write");
    const call_expr = try emitCall(self, write_fn, &.{ offset_expr, src_expr });

    return emitTryValue(self, call_expr);
}

fn lowerPageRegionSetByte(
    self: *Lower,
    target_id: ir.ExprId,
    offset_id: ir.ExprId,
    value_id: ir.ExprId,
) Lower.Error!node.ExpressionId {
    const target_expr = try self.expr(target_id);
    const offset_expr = try self.expr(offset_id);
    const value_expr = try self.expr(value_id);
    const set_fn = try emitField(self, target_expr, "setByte");
    const call_expr = try emitCall(self, set_fn, &.{ offset_expr, value_expr });

    return emitTryValue(self, call_expr);
}

fn lowerPageRegionIntoAlignedSlice(self: *Lower, target_id: ir.ExprId) Lower.Error!node.ExpressionId {
    const target_expr = try self.expr(target_id);
    const into_fn = try emitField(self, target_expr, "intoAlignedSlice");

    return emitCall(self, into_fn, &.{});
}

fn lowerFixedArrayFilled(
    self: *Lower,
    result_type_id: ir.TypeId,
    value_id: ir.ExprId,
) Lower.Error!node.ExpressionId {
    const arr_type = try types.get(self, self.abi_types, result_type_id);
    const value_expr = try self.expr(value_id);
    const undef_val = try emitUndefined(self);
    self.serial += 1;

    const label = try std.fmt.allocPrint(self.allocator, "zx_fixed_{d}", .{self.serial});
    const arr_name = try std.fmt.allocPrint(self.allocator, "__zx_fa_{d}", .{self.serial});
    const arr_ref = try emitIdentifier(self, arr_name);
    const arr_ptr = try emitAddressOf(self, arr_ref);
    const memset_call = try emitBuiltin(self, .Memset, &.{ arr_ptr, value_expr });
    const stmts = &self.builder.nodes.statements;
    const block_start: u32 = @intCast(stmts.tags.items.len);

    try emitVariableStmt(self, arr_name, arr_type, undef_val);
    try emitExpressionStmt(self, memset_call);
    try emitBreakValueStmt(self, label, arr_ref);

    return emitBlock(self, label, block_start, 3);
}

fn lowerFixedArrayToArray(self: *Lower, target_id: ir.ExprId) Lower.Error!node.ExpressionId {
    self.uses_allocator = true;

    const target_expr = try self.expr(target_id);
    const target_type_row = self.program.expressions.types[@backingInt(target_id)];
    const elem_id: ir.TypeId = @fromBackingInt(self.program.types.first[target_type_row]);
    const elem_type = try types.get(self, self.abi_types, elem_id);

    self.serial += 1;

    const label = try std.fmt.allocPrint(self.allocator, "zx_fixed_arr_{d}", .{self.serial});
    const tmp_name = try std.fmt.allocPrint(self.allocator, "__zx_fa_tmp_{d}", .{self.serial});
    const tmp_ref = try emitIdentifier(self, tmp_name);
    const tmp_ptr = try emitAddressOf(self, tmp_ref);
    const alloc_id = try emitIdentifier(self, "allocator");
    const dupe_fn = try emitField(self, alloc_id, "dupe");
    const dupe_call = try emitCall(self, dupe_fn, &.{ elem_type, tmp_ptr });
    const try_dupe = try emitTryValue(self, dupe_call);
    const stmts = &self.builder.nodes.statements;
    const block_start: u32 = @intCast(stmts.tags.items.len);

    try emitConstantStmt(self, tmp_name, target_expr);
    try emitBreakValueStmt(self, label, try_dupe);

    return emitBlock(self, label, block_start, 2);
}

const BuiltinTag = @import("../../node/columns.zig").Schema.element(@import("../../node/columns.zig").Schema.Expressions, "builtin_name");
const BinaryOperator = @import("../../node/columns.zig").Schema.element(@import("../../node/columns.zig").Schema.Expressions, "binary_operator");
const PrimitiveTag = @import("../../node/columns.zig").Schema.element(@import("../../node/columns.zig").Schema.Expressions, "primitive");

fn emitCompileError(self: *Lower, msg: []const u8) Lower.Error!node.ExpressionId {
    const str_id = try emitString(self, msg);

    return emitBuiltin(self, .CompileError, &.{str_id});
}

fn emitStd(self: *Lower) Lower.Error!node.ExpressionId {
    const str_id = try emitString(self, "std");

    return emitBuiltin(self, .Import, &.{str_id});
}

fn dupIds(self: *Lower, items: []const node.ExpressionId) Lower.Error![]const u32 {
    const copy = try self.allocator.alloc(u32, items.len);

    for (items, copy) |src, *dst| dst.* = @backingInt(src);

    return copy;
}

fn pushExprHeader(self: *Lower, tag: anytype, offset: usize) Lower.Error!node.ExpressionId {
    const exprs = &self.builder.nodes.expressions;
    const id: u32 = @intCast(exprs.tags.items.len);

    try exprs.tags.append(self.allocator, tag);
    try exprs.offsets.append(self.allocator, @intCast(offset));

    return @fromBackingInt(id);
}

fn emitIdentifier(self: *Lower, name: []const u8) Lower.Error!node.ExpressionId {
    const col = &self.builder.nodes.expressions.payloads.identifier.values;
    const off = col.items.len;

    try col.append(self.allocator, name);

    return pushExprHeader(self, .Identifier, off);
}

fn emitString(self: *Lower, value: []const u8) Lower.Error!node.ExpressionId {
    const col = &self.builder.nodes.expressions.payloads.string.values;
    const off = col.items.len;

    try col.append(self.allocator, value);

    return pushExprHeader(self, .String, off);
}

fn emitEnumLiteral(self: *Lower, value: []const u8) Lower.Error!node.ExpressionId {
    const col = &self.builder.nodes.expressions.payloads.enum_literal.values;
    const off = col.items.len;

    try col.append(self.allocator, value);

    return pushExprHeader(self, .EnumLiteral, off);
}

fn emitInteger(self: *Lower, value: u64) Lower.Error!node.ExpressionId {
    const col = &self.builder.nodes.expressions.payloads.integer.values;
    const off = col.items.len;

    try col.append(self.allocator, value);

    return pushExprHeader(self, .Integer, off);
}

fn emitAddressOf(self: *Lower, target: node.ExpressionId) Lower.Error!node.ExpressionId {
    const col = &self.builder.nodes.expressions.payloads.address_of.values;
    const off = col.items.len;

    try col.append(self.allocator, @backingInt(target));

    return pushExprHeader(self, .AddressOf, off);
}

fn emitTryValue(self: *Lower, value: node.ExpressionId) Lower.Error!node.ExpressionId {
    const col = &self.builder.nodes.expressions.payloads.try_value.values;
    const off = col.items.len;

    try col.append(self.allocator, @backingInt(value));

    return pushExprHeader(self, .TryValue, off);
}

fn emitField(self: *Lower, target: node.ExpressionId, name: []const u8) Lower.Error!node.ExpressionId {
    const fields = &self.builder.nodes.expressions.payloads.field.fields;
    const off = fields.target.values.items.len;

    try fields.target.values.append(self.allocator, @backingInt(target));
    try fields.name.values.append(self.allocator, name);

    return pushExprHeader(self, .Field, off);
}

fn emitCall(self: *Lower, callee: node.ExpressionId, args: []const node.ExpressionId) Lower.Error!node.ExpressionId {
    const fields = &self.builder.nodes.expressions.payloads.call.fields;
    const off = fields.callee.values.items.len;
    const dup = try dupIds(self, args);

    try fields.callee.values.append(self.allocator, @backingInt(callee));
    try fields.arguments.values.append(self.allocator, dup);

    return pushExprHeader(self, .Call, off);
}

fn emitBuiltin(self: *Lower, name: BuiltinTag, args: []const node.ExpressionId) Lower.Error!node.ExpressionId {
    const fields = &self.builder.nodes.expressions.payloads.builtin.fields;
    const off = fields.name.values.items.len;
    const dup = try dupIds(self, args);

    try fields.name.values.append(self.allocator, name);
    try fields.arguments.values.append(self.allocator, dup);

    return pushExprHeader(self, .Builtin, off);
}

fn emitBlock(self: *Lower, label: []const u8, start: u32, len: u32) Lower.Error!node.ExpressionId {
    const fields = &self.builder.nodes.expressions.payloads.block.fields;
    const off = fields.label.values.items.len;

    try fields.label.values.append(self.allocator, label);
    try fields.statements.fields.start.values.append(self.allocator, start);
    try fields.statements.fields.len.values.append(self.allocator, len);

    return pushExprHeader(self, .Block, off);
}

fn emitConstantStmt(self: *Lower, name: []const u8, value: node.ExpressionId) Lower.Error!void {
    return emitConstantStmtWithType(self, name, null, value);
}

fn emitConstantStmtWithType(
    self: *Lower,
    name: []const u8,
    type_expr: ?node.ExpressionId,
    value: node.ExpressionId,
) Lower.Error!void {
    const stmts = &self.builder.nodes.statements;
    const fields = &stmts.payloads.constant.fields;
    const off = fields.name.values.items.len;

    try fields.name.values.append(self.allocator, name);
    try fields.type_expr.values.append(self.allocator, if (type_expr) |t| @backingInt(t) else null);
    try fields.value.values.append(self.allocator, @backingInt(value));
    try fields.exported.values.append(self.allocator, false);
    try stmts.tags.append(self.allocator, .Constant);
    try stmts.offsets.append(self.allocator, @intCast(off));
}

fn emitExpressionStmt(self: *Lower, value: node.ExpressionId) Lower.Error!void {
    const stmts = &self.builder.nodes.statements;
    const col = &stmts.payloads.expression.values;
    const off = col.items.len;

    try col.append(self.allocator, @backingInt(value));
    try stmts.tags.append(self.allocator, .Expression);
    try stmts.offsets.append(self.allocator, @intCast(off));
}

fn emitBreakValueStmt(self: *Lower, label: []const u8, value: node.ExpressionId) Lower.Error!void {
    const stmts = &self.builder.nodes.statements;
    const fields = &stmts.payloads.break_value.fields;
    const off = fields.label.values.items.len;

    try fields.label.values.append(self.allocator, label);
    try fields.value.values.append(self.allocator, @backingInt(value));
    try stmts.tags.append(self.allocator, .BreakValue);
    try stmts.offsets.append(self.allocator, @intCast(off));
}

fn emitUnit(self: *Lower) Lower.Error!node.ExpressionId {
    return pushExprHeader(self, .Unit, 0);
}

fn emitUndefined(self: *Lower) Lower.Error!node.ExpressionId {
    return pushExprHeader(self, .UndefinedValue, 0);
}

fn emitErrorValue(self: *Lower, name: []const u8) Lower.Error!node.ExpressionId {
    const col = &self.builder.nodes.expressions.payloads.error_value.values;
    const off = col.items.len;

    try col.append(self.allocator, name);

    return pushExprHeader(self, .ErrorValue, off);
}

fn emitPrimitive(self: *Lower, prim: PrimitiveTag) Lower.Error!node.ExpressionId {
    const col = &self.builder.nodes.expressions.payloads.primitive.values;
    const off = col.items.len;

    try col.append(self.allocator, prim);

    return pushExprHeader(self, .Primitive, off);
}

fn emitBinary(
    self: *Lower,
    op: BinaryOperator,
    left: node.ExpressionId,
    right: node.ExpressionId,
) Lower.Error!node.ExpressionId {
    const fields = &self.builder.nodes.expressions.payloads.binary.fields;
    const off = fields.operator.values.items.len;

    try fields.operator.values.append(self.allocator, op);
    try fields.left.values.append(self.allocator, @backingInt(left));
    try fields.right.values.append(self.allocator, @backingInt(right));

    return pushExprHeader(self, .Binary, off);
}

fn emitIndex(self: *Lower, target: node.ExpressionId, index: node.ExpressionId) Lower.Error!node.ExpressionId {
    const fields = &self.builder.nodes.expressions.payloads.index.fields;
    const off = fields.target.values.items.len;

    try fields.target.values.append(self.allocator, @backingInt(target));
    try fields.index.values.append(self.allocator, @backingInt(index));

    return pushExprHeader(self, .Index, off);
}

fn emitConstSlice(self: *Lower, elem: node.ExpressionId) Lower.Error!node.ExpressionId {
    const col = &self.builder.nodes.expressions.payloads.const_slice.values;
    const off = col.items.len;

    try col.append(self.allocator, @backingInt(elem));

    return pushExprHeader(self, .ConstSlice, off);
}

fn emitSlice(
    self: *Lower,
    target: node.ExpressionId,
    start: ?node.ExpressionId,
    end: ?node.ExpressionId,
) Lower.Error!node.ExpressionId {
    const fields = &self.builder.nodes.expressions.payloads.slice.fields;
    const off = fields.target.values.items.len;

    try fields.target.values.append(self.allocator, @backingInt(target));
    try fields.start.values.append(self.allocator, if (start) |s| @backingInt(s) else null);
    try fields.end.values.append(self.allocator, if (end) |e| @backingInt(e) else null);

    return pushExprHeader(self, .Slice, off);
}

fn emitVariableStmt(
    self: *Lower,
    name: []const u8,
    type_expr: node.ExpressionId,
    value: node.ExpressionId,
) Lower.Error!void {
    const stmts = &self.builder.nodes.statements;
    const fields = &stmts.payloads.variable.fields;
    const off = fields.name.values.items.len;

    try fields.name.values.append(self.allocator, name);
    try fields.type_expr.values.append(self.allocator, @backingInt(type_expr));
    try fields.value.values.append(self.allocator, @backingInt(value));
    try fields.exported.values.append(self.allocator, false);
    try stmts.tags.append(self.allocator, .Variable);
    try stmts.offsets.append(self.allocator, @intCast(off));
}

fn emitAssignmentStmt(self: *Lower, target: node.ExpressionId, value: node.ExpressionId) Lower.Error!void {
    const stmts = &self.builder.nodes.statements;
    const fields = &stmts.payloads.assignment.fields;
    const off = fields.target.values.items.len;

    try fields.target.values.append(self.allocator, @backingInt(target));
    try fields.value.values.append(self.allocator, @backingInt(value));
    try stmts.tags.append(self.allocator, .Assignment);
    try stmts.offsets.append(self.allocator, @intCast(off));
}

fn emitResultStmt(self: *Lower, value: node.ExpressionId) Lower.Error!void {
    const stmts = &self.builder.nodes.statements;
    const col = &stmts.payloads.result.values;
    const off = col.items.len;

    try col.append(self.allocator, @backingInt(value));
    try stmts.tags.append(self.allocator, .Result);
    try stmts.offsets.append(self.allocator, @intCast(off));
}

fn emitBranchStmt(self: *Lower, condition: node.ExpressionId, yes_start: u32, yes_len: u32) Lower.Error!void {
    return emitIfElseStmt(self, condition, yes_start, yes_len, 0, 0);
}

fn emitIfElseStmt(
    self: *Lower,
    condition: node.ExpressionId,
    yes_start: u32,
    yes_len: u32,
    no_start: u32,
    no_len: u32,
) Lower.Error!void {
    const stmts = &self.builder.nodes.statements;
    const fields = &stmts.payloads.branch.fields;
    const off = fields.condition.values.items.len;

    try fields.condition.values.append(self.allocator, @backingInt(condition));
    try fields.yes.fields.start.values.append(self.allocator, yes_start);
    try fields.yes.fields.len.values.append(self.allocator, yes_len);
    try fields.no.fields.start.values.append(self.allocator, no_start);
    try fields.no.fields.len.values.append(self.allocator, no_len);
    try fields.capture.values.append(self.allocator, null);
    try fields.capture_reference.values.append(self.allocator, false);
    try fields.error_capture.values.append(self.allocator, null);
    try stmts.tags.append(self.allocator, .Branch);
    try stmts.offsets.append(self.allocator, @intCast(off));
}
