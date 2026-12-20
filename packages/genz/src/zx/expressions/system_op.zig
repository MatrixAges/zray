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

const BuiltinTag = @import("../../node/columns.zig").Schema.element(@import("../../node/columns.zig").Schema.Expressions, "builtin_name");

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
    const stmts = &self.builder.nodes.statements;
    const fields = &stmts.payloads.constant.fields;
    const off = fields.name.values.items.len;

    try fields.name.values.append(self.allocator, name);
    try fields.type_expr.values.append(self.allocator, null);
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
