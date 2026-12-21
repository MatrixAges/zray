const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");
const types = @import("../types.zig");
const scope = @import("../functions/scope.zig");
const publication = @import("../construction/publication.zig");
const Conversion = @import("../state_value/conversion.zig").Emission;
const BuiltinTag = @import("../../node/columns.zig").Schema.element(@import("../../node/columns.zig").Schema.Expressions, "builtin_name");

/// Lowers `items.parallelMap(ctx, (item, idx, ctx) => body)` into a local worker struct and `zx.parallelMap(...)` call.
pub fn lower(self: *Lower, id: ir.ExprId, transform: ir.Transform) Lower.Error!node.ExpressionId {
    self.uses_allocator = true;

    const target_type_id: ir.TypeId = @fromBackingInt(self.program.expressions.types[@backingInt(transform.target)]);
    const in_type_id: ir.TypeId = @fromBackingInt(self.program.types.first[@backingInt(target_type_id)]);
    const out_list_type_id: ir.TypeId = @fromBackingInt(self.program.expressions.types[@backingInt(id)]);
    const out_type_id: ir.TypeId = @fromBackingInt(self.program.types.first[@backingInt(out_list_type_id)]);
    const init_id = transform.initial.?;
    const ctx_type_id: ir.TypeId = @fromBackingInt(self.program.expressions.types[@backingInt(init_id)]);
    const in_type = try types.get(self, self.abi_types, in_type_id);
    const out_type = try types.get(self, self.abi_types, out_type_id);
    const ctx_type = try types.get(self, self.abi_types, ctx_type_id);
    const target_raw = try self.expr(transform.target);
    const ctx_raw = try self.expr(init_id);
    var block_seq = self.builder.statementSequence(self.workspace);

    defer block_seq.deinit();

    const target_expr = try convertToAbiLayout(self, target_type_id, target_raw, &block_seq);
    const ctx_expr = try convertToAbiLayout(self, ctx_type_id, ctx_raw, &block_seq);
    var worker: Lower = scope.inherit(self, .Sort);

    try scope.reserve(&worker, self.allocator, .Sort);

    worker.state_active = false;
    worker.value_output = false;
    worker.public_value_output = false;
    worker.abi_state = false;
    worker.borrow_input = false;
    worker.thread_state = false;
    worker.thread_return = false;
    worker.allows_allocation = true;
    worker.uses_allocator = false;
    worker.placement.used = 0;
    const elem_sym = @backingInt(transform.parameters[0]);
    const idx_sym = @backingInt(transform.parameters[1]);
    const ctx_sym = @backingInt(transform.parameters[2]);

    worker.names[elem_sym] = "__zx_pm_item";
    worker.names[idx_sym] = "__zx_pm_idx";
    worker.names[ctx_sym] = "__zx_pm_ctx";
    worker.used[elem_sym] = false;
    worker.used[idx_sym] = false;
    worker.used[ctx_sym] = false;

    const body_expr = try worker.expr(transform.body);
    self.serial = worker.serial + 1;

    const serial_id = self.serial;
    const label = try std.fmt.allocPrint(self.allocator, "zx_pm_{d}", .{serial_id});
    const worker_name = try std.fmt.allocPrint(self.allocator, "__zx_pm_work_{d}", .{self.task_declarations.count()});
    const std_alloc_type = try emitStdAllocatorType(self);
    const u64_type = try emitPrimitive(self, .U64);
    const ret_type = try emitInferredErrorUnion(self, out_type);

    try emitWorkerFunction(self, &worker, worker_name, body_expr, .{
        .alloc_type = std_alloc_type,
        .ctx_type = ctx_type,
        .in_type = in_type,
        .u64_type = u64_type,
        .ret_type = ret_type,
        .used_alloc = worker.uses_allocator,
        .used_scratch = worker.placement.used != 0,
        .used_ctx = worker.used[ctx_sym],
        .used_item = worker.used[elem_sym],
        .used_idx = worker.used[idx_sym],
    });

    const zx_ref = if (self.shared_types) blk: {
        const abi_id = try emitIdentifier(self, "zx_abi");

        break :blk try emitField(self, abi_id, "zx");
    } else try emitIdentifier(self, "zx");

    const pm_fn = try emitField(self, zx_ref, "parallelMap");
    const alloc_ident = try emitIdentifier(self, "allocator");
    const work_ref = try emitIdentifier(self, worker_name);
    const call_expr = try emitCall(self, pm_fn, &.{ in_type, out_type, ctx_type, alloc_ident, target_expr, ctx_expr, work_ref });
    const try_expr = try emitTryValue(self, call_expr);
    const result_expr = try convertToStateValue(self, out_list_type_id, try_expr, &block_seq);
    const stmts = &self.builder.nodes.statements;
    const block_emit_start: u32 = @intCast(stmts.tags.items.len);

    try emitBreakValueStmt(self, label, result_expr);
    try block_seq.append(.{ .start = block_emit_start, .len = 1 });

    const final_block = try block_seq.finish(self.allocator);

    return emitBlock(self, label, final_block.start, final_block.len);
}

fn convertToStateValue(
    self: *Lower,
    type_id: ir.TypeId,
    abi_expr: node.ExpressionId,
    seq: *@import("../../node/blocks.zig").Sequence,
) Lower.Error!node.ExpressionId {
    if (!self.state_active) return abi_expr;

    const conv = try Conversion.lower(self, self.allocator, type_id, abi_expr, .Value, false, null);

    for (conv.parts) |part| try seq.append(publication.unpackSpan(part));

    if (conv.last != 0) try seq.append(publication.unpackSpan(conv.last));

    return @fromBackingInt(conv.root);
}

fn convertToAbiLayout(
    self: *Lower,
    type_id: ir.TypeId,
    raw_expr: node.ExpressionId,
    seq: *@import("../../node/blocks.zig").Sequence,
) Lower.Error!node.ExpressionId {
    if (!self.state_active) return raw_expr;

    const conv = try Conversion.lower(self, self.allocator, type_id, raw_expr, .Layout, false, null);

    for (conv.parts) |part| try seq.append(publication.unpackSpan(part));

    if (conv.last != 0) try seq.append(publication.unpackSpan(conv.last));

    return @fromBackingInt(conv.root);
}

const WorkerSig = struct {
    alloc_type: node.ExpressionId,
    ctx_type: node.ExpressionId,
    in_type: node.ExpressionId,
    u64_type: node.ExpressionId,
    ret_type: node.ExpressionId,
    used_alloc: bool,
    used_scratch: bool,
    used_ctx: bool,
    used_item: bool,
    used_idx: bool,
};

fn emitWorkerFunction(
    self: *Lower,
    worker: *Lower,
    worker_name: []const u8,
    body_expr: node.ExpressionId,
    sig: WorkerSig,
) Lower.Error!void {
    const param_names: [5][]const u8 = .{
        "allocator",
        "zx_scratch_allocator",
        "__zx_pm_ctx",
        "__zx_pm_item",
        "__zx_pm_idx",
    };

    const param_types: [5]node.ExpressionId = .{
        sig.alloc_type,
        sig.alloc_type,
        sig.ctx_type,
        sig.in_type,
        sig.u64_type,
    };

    const param_used: [5]bool = .{
        sig.used_alloc,
        sig.used_scratch,
        sig.used_ctx,
        sig.used_item,
        sig.used_idx,
    };

    const param_start: u32 = @intCast(self.builder.nodes.field_columns.count());

    for (param_names, param_types) |name, ty| try appendField(self, name, ty);

    var work_body = self.builder.statementSequence(self.workspace);

    defer work_body.deinit();

    const stmts = &self.builder.nodes.statements;
    const discard_start: u32 = @intCast(stmts.tags.items.len);
    var discard_count: u32 = 0;

    for (param_names, param_used) |name, is_used| {
        if (is_used) continue;

        const ref = try emitIdentifier(self, name);

        try emitDiscardStmt(self, ref);

        discard_count += 1;
    }

    if (discard_count != 0) try work_body.append(.{ .start = discard_start, .len = discard_count });

    for (worker.reference_storage.items) |packed_span| {
        try work_body.append(publication.unpackSpan(packed_span));
    }

    const ret_start: u32 = @intCast(stmts.tags.items.len);

    try emitResultStmt(self, body_expr);
    try work_body.append(.{ .start = ret_start, .len = 1 });

    const body_block = try work_body.finish(self.allocator);
    const DeclTag = std.meta.Elem(@TypeOf(self.builder.nodes.declaration_rows.tags.items));

    const fn_row = .{
        .tags = @as([]const DeclTag, &.{.Function}),
        .offsets = @as([]const u32, &.{0}),
        .function_name = @as([]const []const u8, &.{worker_name}),
        .function_parameters_start = @as([]const u32, &.{0}),
        .function_parameters_len = @as([]const u32, &.{5}),
        .function_return_type = @as([]const u32, &.{@backingInt(sig.ret_type)}),
        .function_body_start = @as([]const u32, &.{body_block.start}),
        .function_body_len = @as([]const u32, &.{body_block.len}),
        .function_exported = @as([]const bool, &.{false}),
        .function_abi_export = @as([]const bool, &.{false}),
        .function_inlined = @as([]const bool, &.{false}),
        .function_no_inline = @as([]const bool, &.{false}),
        .function_calling_convention = @as([]const ?u32, &.{null}),
    };

    try self.task_declarations.appendFunction(self.allocator, &fn_row, param_start);
}

fn appendField(self: *Lower, name: []const u8, type_expr: node.ExpressionId) Lower.Error!void {
    const fields = &self.builder.nodes.field_columns.fields;

    try fields.name.values.append(self.allocator, name);
    try fields.value.values.append(self.allocator, @backingInt(type_expr));
    try fields.default_value.values.append(self.allocator, null);
    try fields.comptime_parameter.values.append(self.allocator, false);
    try fields.alignment.values.append(self.allocator, 0);
}

fn emitInferredErrorUnion(self: *Lower, payload: node.ExpressionId) Lower.Error!node.ExpressionId {
    const fields = &self.builder.nodes.expressions.payloads.error_union.fields;
    const off = fields.payload.values.items.len;

    try fields.payload.values.append(self.allocator, @backingInt(payload));
    try fields.errors.values.append(self.allocator, null);
    try fields.inferred.values.append(self.allocator, true);

    return pushExprHeader(self, .ErrorUnion, off);
}

fn emitStdAllocatorType(self: *Lower) Lower.Error!node.ExpressionId {
    const std_str = try emitString(self, "std");
    const std_imp = try emitBuiltin(self, .Import, &.{std_str});
    const mem_fld = try emitField(self, std_imp, "mem");

    return emitField(self, mem_fld, "Allocator");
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

fn emitPrimitive(
    self: *Lower,
    prim: @import("../../node/columns.zig").Schema.element(@import("../../node/columns.zig").Schema.Expressions, "primitive"),
) Lower.Error!node.ExpressionId {
    const col = &self.builder.nodes.expressions.payloads.primitive.values;
    const off = col.items.len;

    try col.append(self.allocator, prim);

    return pushExprHeader(self, .Primitive, off);
}

fn emitField(self: *Lower, target: node.ExpressionId, name: []const u8) Lower.Error!node.ExpressionId {
    const fields = &self.builder.nodes.expressions.payloads.field.fields;
    const off = fields.target.values.items.len;

    try fields.target.values.append(self.allocator, @backingInt(target));
    try fields.name.values.append(self.allocator, name);

    return pushExprHeader(self, .Field, off);
}

fn emitBuiltin(self: *Lower, name: BuiltinTag, args: []const node.ExpressionId) Lower.Error!node.ExpressionId {
    const fields = &self.builder.nodes.expressions.payloads.builtin.fields;
    const off = fields.name.values.items.len;
    const dup = try self.allocator.alloc(u32, args.len);

    for (args, dup) |src, *dst| dst.* = @backingInt(src);
    try fields.name.values.append(self.allocator, name);
    try fields.arguments.values.append(self.allocator, dup);

    return pushExprHeader(self, .Builtin, off);
}

fn emitCall(self: *Lower, callee: node.ExpressionId, args: []const node.ExpressionId) Lower.Error!node.ExpressionId {
    const fields = &self.builder.nodes.expressions.payloads.call.fields;
    const off = fields.callee.values.items.len;
    const dup = try self.allocator.alloc(u32, args.len);

    for (args, dup) |src, *dst| dst.* = @backingInt(src);
    try fields.callee.values.append(self.allocator, @backingInt(callee));
    try fields.arguments.values.append(self.allocator, dup);

    return pushExprHeader(self, .Call, off);
}

fn emitTryValue(self: *Lower, value: node.ExpressionId) Lower.Error!node.ExpressionId {
    const col = &self.builder.nodes.expressions.payloads.try_value.values;
    const off = col.items.len;

    try col.append(self.allocator, @backingInt(value));

    return pushExprHeader(self, .TryValue, off);
}

fn emitBlock(self: *Lower, label: []const u8, start: u32, len: u32) Lower.Error!node.ExpressionId {
    const fields = &self.builder.nodes.expressions.payloads.block.fields;
    const off = fields.label.values.items.len;

    try fields.label.values.append(self.allocator, label);
    try fields.statements.fields.start.values.append(self.allocator, start);
    try fields.statements.fields.len.values.append(self.allocator, len);

    return pushExprHeader(self, .Block, off);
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

fn emitDiscardStmt(self: *Lower, value: node.ExpressionId) Lower.Error!void {
    const stmts = &self.builder.nodes.statements;
    const col = &stmts.payloads.discard.values;
    const off = col.items.len;

    try col.append(self.allocator, @backingInt(value));
    try stmts.tags.append(self.allocator, .Discard);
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
