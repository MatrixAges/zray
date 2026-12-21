const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Lower = @import("lower.zig");
const Frame = @import("module/execution/frame.zig");
const Storage = @import("../node/storage.zig");
const Body = @import("functions/body.zig");
const scope = @import("functions/scope.zig");
const types_mod = @import("types.zig");
const publication = @import("construction/publication.zig");
const requests_facade = @import("generated_requests_facade");
const RequestsRequest = @typeInfo(@TypeOf(requests_facade.executeState)).@"fn".param_types[1].?;
const PushPayload = @typeInfo(@FieldType(RequestsRequest, "function_requests_push")).optional.child;

const FnSigInfo = struct {
    name: []const u8,
    takes_ptr: bool,
    returns_error: bool,
    param_count: u32,
};

pub fn emit(self: *Lower, frame: *Frame) Lower.Error!void {
    if (self.program.c_exports.len == 0) return;

    const prior_output = self.module_output;

    self.module_output = &frame.output;
    defer self.module_output = prior_output;

    var body_scratch = std.heap.ArenaAllocator.init(self.workspace);

    defer body_scratch.deinit();

    const start_cursor = frame.requests.?.queue.ids.len;

    for (self.program.c_exports) |c_export| {
        const fid: u32 = @backingInt(c_export.function_id);

        const pushed = requests_facade.executeState(self.allocator, zx.columns.zeroInit(RequestsRequest, .{
            .op = .FunctionRequestsPush,
            .state = frame.requests.?.queue,
            .function_requests_push = PushPayload{
                .id = fid,
                .variant = @fromBackingInt(0), // Regular
            },
        })) catch |err| return publication.failure(err);

        frame.requests.?.queue = pushed.state;
    }

    var emitted_alloc = std.AutoHashMap(u32, bool).init(self.allocator);
    var cursor: usize = start_cursor;

    while (cursor < frame.requests.?.queue.ids.len) : (cursor += 1) {
        const id = frame.requests.?.queue.ids.view()[cursor];
        const is_local = self.program.functions.externals[id] == null;
        const form = if (is_local) frame.requests.?.queue.forms.view()[cursor] else .Native;

        if (form == .Done) continue;

        if (form == .Native) {
            try emitNativeWrapper(self, frame, id);

            continue;
        }

        const is_value = form == .Value or form == .FirstValue;
        const is_thread = form == .Thread or form == .FirstThread;
        const is_aggregate = is_value or is_thread;

        const fn_name = if (is_thread)
            try std.fmt.allocPrint(self.allocator, "function_{d}_thread", .{id})

        else if (is_value)
            try std.fmt.allocPrint(self.allocator, "function_{d}_value", .{id})
        else
            try std.fmt.allocPrint(self.allocator, "function_{d}", .{id});

        const helper = &frame.requests.?.selected;
        helper.* = scope.inherit(self, .Function);
        helper.thread_state = is_thread;
        helper.pending_name = try std.fmt.allocPrint(self.allocator, "zx_pending_{d}", .{id});

        try Frame.openTarget(helper, @fromBackingInt(id));

        _ = body_scratch.reset(.retain_capacity);

        const body = try Body.run(helper, body_scratch.allocator(), .{
            .name = fn_name,
            .exported = false,
            .internal = true,
            .aggregate = is_aggregate,
        });

        if (!is_aggregate) {
            try emitted_alloc.put(id, helper.uses_allocator);
        }

        try publishBodyDecl(self, frame, body);

        scope.publish(self, helper, .Function);
    }

    const nodes = self.builder.nodes;

    for (self.program.c_exports) |c_export| {
        const fid: u32 = @backingInt(c_export.function_id);
        const fn_name = try std.fmt.allocPrint(self.allocator, "function_{d}", .{fid});
        const sig = findFunctionSig(nodes, fn_name);
        const uses_alloc = emitted_alloc.get(fid) orelse false;
        const is_value_fn = fid < self.value_functions.len and self.value_functions[fid];
        const needs_arena = !is_value_fn or uses_alloc;

        try emitWrapper(self, frame, c_export, sig, needs_arena);
    }
}

fn emitNativeWrapper(self: *Lower, frame: *Frame, id: u32) Lower.Error!void {
    const ext_idx = self.program.functions.externals[id] orelse return;
    const mod_idx = self.program.functions.external.modules[ext_idx];
    const mod_name = self.program.native_modules.import_names[mod_idx];
    const alias = findNativeAlias(self.builder.nodes, mod_name) orelse return;
    const members = self.program.functions.external.members[ext_idx];

    if (members.len == 0) return;

    const fn_name = try std.fmt.allocPrint(self.allocator, "function_{d}", .{id});
    const nodes = self.builder.nodes;
    const alloc = self.allocator;
    var callee_expr = try pushIdent(alloc, nodes, alias);

    for (members) |member_name| {
        callee_expr = try pushField(alloc, nodes, callee_expr, member_name);
    }

    const decl_id = try pushConstDecl(alloc, nodes, fn_name, callee_expr);

    try frame.output.spans.append(.{ .start = decl_id, .len = 1 });
}

fn findNativeAlias(nodes: *const Storage, mod_name: []const u8) ?[]const u8 {
    const decls = &nodes.declaration_rows;
    const exprs = &nodes.expressions;
    var i: usize = 0;

    while (i < decls.tags.items.len) : (i += 1) {
        if (decls.tags.items[i] != .Constant) continue;

        const off = decls.offsets.items[i];
        const val_id = decls.payloads.constant.fields.value.values.items[off];

        if (exprs.tags.items[val_id] != .Builtin) continue;

        const b_off = exprs.offsets.items[val_id];

        if (exprs.payloads.builtin.fields.name.values.items[b_off] != .Import) continue;

        const args = exprs.payloads.builtin.fields.arguments.values.items[b_off];

        if (args.len != 1) continue;

        const arg_id = args[0];

        if (exprs.tags.items[arg_id] != .String) continue;

        const arg_off = exprs.offsets.items[arg_id];
        const text = exprs.payloads.string.values.items[arg_off];

        if (std.mem.eql(u8, text, mod_name)) {
            return decls.payloads.constant.fields.name.values.items[off];
        }
    }

    return null;
}

fn publishBodyDecl(self: *Lower, frame: *Frame, body: Body.Result) Lower.Error!void {
    const nodes = self.builder.nodes;
    const alloc = self.allocator;
    const param_start: u32 = @intCast(nodes.field_columns.count());
    const src = body.parameters;
    const param_count = src.name.len;

    try nodes.field_columns.reserve(alloc, param_count);

    var i: usize = 0;

    while (i < param_count) : (i += 1) {
        nodes.field_columns.fields.name.values.appendAssumeCapacity(src.name[i]);
        nodes.field_columns.fields.value.values.appendAssumeCapacity(src.value[i]);
        nodes.field_columns.fields.default_value.values.appendAssumeCapacity(src.default_value[i]);
        nodes.field_columns.fields.comptime_parameter.values.appendAssumeCapacity(src.comptime_parameter[i]);
        nodes.field_columns.fields.alignment.values.appendAssumeCapacity(if (@hasField(@TypeOf(src), "alignment")) src.alignment[i] else 0);
    }

    const decls = &nodes.declaration_rows;
    const decl_id: u32 = @intCast(decls.tags.items.len);
    const fn_off: u32 = @intCast(decls.payloads.function.fields.name.values.items.len);

    try decls.tags.append(alloc, .Function);
    try decls.offsets.append(alloc, fn_off);
    try decls.payloads.function.fields.name.values.append(alloc, body.name);
    try decls.payloads.function.fields.parameters.fields.start.values.append(alloc, param_start);
    try decls.payloads.function.fields.parameters.fields.len.values.append(alloc, @intCast(param_count));
    try decls.payloads.function.fields.return_type.values.append(alloc, body.return_type);
    try decls.payloads.function.fields.body.fields.start.values.append(alloc, body.start);
    try decls.payloads.function.fields.body.fields.len.values.append(alloc, body.count);
    try decls.payloads.function.fields.exported.values.append(alloc, false);
    try decls.payloads.function.fields.abi_export.values.append(alloc, false);
    try decls.payloads.function.fields.inlined.values.append(alloc, body.inlined);
    try decls.payloads.function.fields.no_inline.values.append(alloc, false);
    try decls.payloads.function.fields.calling_convention.values.append(alloc, null);
    try frame.output.spans.append(.{ .start = decl_id, .len = 1 });
}

fn findFunctionSig(nodes: *const Storage, fn_name: []const u8) FnSigInfo {
    const decls = &nodes.declaration_rows;
    var i = decls.tags.items.len;

    while (i > 0) {
        i -= 1;

        if (decls.tags.items[i] != .Function) continue;

        const off = decls.offsets.items[i];
        const name = decls.payloads.function.fields.name.values.items[off];

        if (!std.mem.eql(u8, name, fn_name)) continue;

        const p_start = decls.payloads.function.fields.parameters.fields.start.values.items[off];
        const p_len = decls.payloads.function.fields.parameters.fields.len.values.items[off];
        const ret_id = decls.payloads.function.fields.return_type.values.items[off];
        const returns_error = nodes.expressions.tags.items[ret_id] == .ErrorUnion;

        const takes_ptr = if (p_len >= 2) blk: {
            const p1_type = nodes.field_columns.fields.value.values.items[p_start + 1];

            break :blk nodes.expressions.tags.items[p1_type] == .ConstPointer;
        } else false;

        return .{
            .name = fn_name,
            .takes_ptr = takes_ptr,
            .returns_error = returns_error,
            .param_count = p_len,
        };
    }

    return .{
        .name = fn_name,
        .takes_ptr = false,
        .returns_error = false,
        .param_count = 2,
    };
}

fn emitWrapper(self: *Lower, frame: *Frame, c_export: ir.CExport, sig: FnSigInfo, needs_arena: bool) Lower.Error!void {
    const nodes = self.builder.nodes;
    const alloc = self.allocator;
    const fid = c_export.function_id;
    const param_start: u32 = @intCast(nodes.field_columns.count());

    try nodes.field_columns.reserve(alloc, c_export.param_names.len);

    for (c_export.param_names, c_export.param_types) |pname, ptype| {
        const ptype_expr = @backingInt(try types_mod.get(self, self.types, ptype));

        nodes.field_columns.fields.name.values.appendAssumeCapacity(pname);
        nodes.field_columns.fields.value.values.appendAssumeCapacity(ptype_expr);
        nodes.field_columns.fields.default_value.values.appendAssumeCapacity(null);
        nodes.field_columns.fields.comptime_parameter.values.appendAssumeCapacity(false);
        nodes.field_columns.fields.alignment.values.appendAssumeCapacity(0);
    }

    const ret_expr = @backingInt(try types_mod.get(self, self.types, c_export.return_type));
    const is_void = isVoidExpr(nodes, ret_expr);
    const c_conv_expr = try pushEnumLiteral(alloc, nodes, "c");

    const u_start: u32 = if (sig.returns_error) blk: {
        const start: u32 = @intCast(nodes.statements.tags.items.len);

        try pushUnreachableStmt(alloc, nodes);

        break :blk start;
    } else 0;

    const stmt_start: u32 = @intCast(nodes.statements.tags.items.len);
    var stmt_count: u32 = 0;

    const alloc_arg = if (needs_arena) arena_blk: {
        const std_id = try pushIdent(alloc, nodes, "std");
        const heap_id = try pushField(alloc, nodes, std_id, "heap");
        const arena_t = try pushField(alloc, nodes, heap_id, "ArenaAllocator");
        const init_fn = try pushField(alloc, nodes, arena_t, "init");
        const std_id2 = try pushIdent(alloc, nodes, "std");
        const heap_id2 = try pushField(alloc, nodes, std_id2, "heap");
        const page_alloc = try pushField(alloc, nodes, heap_id2, "page_allocator");
        const init_args = try alloc.dupe(u32, &.{page_alloc});
        const init_call = try pushCall(alloc, nodes, init_fn, init_args);

        try pushVarStmt(alloc, nodes, "zx_c_arena", null, init_call);

        stmt_count += 1;

        const arena_ref = try pushIdent(alloc, nodes, "zx_c_arena");
        const deinit_fn = try pushField(alloc, nodes, arena_ref, "deinit");
        const deinit_call = try pushCall(alloc, nodes, deinit_fn, &.{});

        try pushDeferStmt(alloc, nodes, deinit_call);

        stmt_count += 1;

        const arena_ref2 = try pushIdent(alloc, nodes, "zx_c_arena");
        const alloc_fn = try pushField(alloc, nodes, arena_ref2, "allocator");

        break :arena_blk try pushCall(alloc, nodes, alloc_fn, &.{});
    } else page_blk: {
        const std_id = try pushIdent(alloc, nodes, "std");
        const heap_id = try pushField(alloc, nodes, std_id, "heap");

        break :page_blk try pushField(alloc, nodes, heap_id, "page_allocator");
    };

    const input_arg = if (c_export.param_names.len == 0)
        try pushUnit(alloc, nodes)

    else if (c_export.param_names.len == 1) single_blk: {
        const ident = try pushIdent(alloc, nodes, c_export.param_names[0]);

        break :single_blk if (sig.takes_ptr) try pushAddressOf(alloc, nodes, ident) else ident;
    } else multi_blk: {
        const items = try alloc.alloc(u32, c_export.param_names.len);

        for (c_export.param_names, items) |pname, *slot| {
            slot.* = try pushIdent(alloc, nodes, pname);
        }

        const tuple_expr = try pushTuple(alloc, nodes, items);

        if (sig.takes_ptr) {
            const in_type_id = self.program.functions.input_types[@backingInt(fid)];
            const in_type_expr = @backingInt(try types_mod.get(self, self.types, @fromBackingInt(in_type_id)));

            try pushConstStmt(alloc, nodes, "zx_c_in", in_type_expr, tuple_expr);

            stmt_count += 1;

            const in_ident = try pushIdent(alloc, nodes, "zx_c_in");

            break :multi_blk try pushAddressOf(alloc, nodes, in_ident);
        }

        break :multi_blk tuple_expr;
    };

    const callee = try pushIdent(alloc, nodes, sig.name);

    const call_args = if (sig.param_count >= 2)
        try alloc.dupe(u32, &.{ alloc_arg, input_arg })
    else
        try alloc.dupe(u32, &.{input_arg});

    const raw_call = try pushCall(alloc, nodes, callee, call_args);

    const call_expr = if (sig.returns_error)
        try pushCatchUnreachable(alloc, nodes, raw_call, u_start)
    else
        raw_call;

    if (is_void) {
        try pushExprStmt(alloc, nodes, call_expr);
    } else {
        try pushResultStmt(alloc, nodes, call_expr);
    }

    stmt_count += 1;
    const decls = &nodes.declaration_rows;
    const decl_id: u32 = @intCast(decls.tags.items.len);
    const fn_off: u32 = @intCast(decls.payloads.function.fields.name.values.items.len);

    try decls.tags.append(alloc, .Function);
    try decls.offsets.append(alloc, fn_off);
    try decls.payloads.function.fields.name.values.append(alloc, c_export.symbol_name);
    try decls.payloads.function.fields.parameters.fields.start.values.append(alloc, param_start);
    try decls.payloads.function.fields.parameters.fields.len.values.append(alloc, @intCast(c_export.param_names.len));
    try decls.payloads.function.fields.return_type.values.append(alloc, ret_expr);
    try decls.payloads.function.fields.body.fields.start.values.append(alloc, stmt_start);
    try decls.payloads.function.fields.body.fields.len.values.append(alloc, stmt_count);
    try decls.payloads.function.fields.exported.values.append(alloc, true);
    try decls.payloads.function.fields.abi_export.values.append(alloc, true);
    try decls.payloads.function.fields.inlined.values.append(alloc, false);
    try decls.payloads.function.fields.no_inline.values.append(alloc, false);
    try decls.payloads.function.fields.calling_convention.values.append(alloc, c_conv_expr);
    try frame.output.spans.append(.{ .start = decl_id, .len = 1 });
}

fn isVoidExpr(nodes: *const Storage, id: u32) bool {
    if (nodes.expressions.tags.items[id] != .Primitive) return false;

    const off = nodes.expressions.offsets.items[id];

    return nodes.expressions.payloads.primitive.values.items[off] == .Void;
}

fn pushIdent(alloc: std.mem.Allocator, nodes: *Storage, name: []const u8) Lower.Error!u32 {
    const e = &nodes.expressions;
    const id: u32 = @intCast(e.tags.items.len);
    const off: u32 = @intCast(e.payloads.identifier.values.items.len);

    try e.tags.append(alloc, .Identifier);
    try e.offsets.append(alloc, off);
    try e.payloads.identifier.values.append(alloc, name);

    return id;
}

fn pushEnumLiteral(alloc: std.mem.Allocator, nodes: *Storage, name: []const u8) Lower.Error!u32 {
    const e = &nodes.expressions;
    const id: u32 = @intCast(e.tags.items.len);
    const off: u32 = @intCast(e.payloads.enum_literal.values.items.len);

    try e.tags.append(alloc, .EnumLiteral);
    try e.offsets.append(alloc, off);
    try e.payloads.enum_literal.values.append(alloc, name);

    return id;
}

fn pushUnit(alloc: std.mem.Allocator, nodes: *Storage) Lower.Error!u32 {
    const e = &nodes.expressions;
    const id: u32 = @intCast(e.tags.items.len);
    const off: u32 = @intCast(e.payloads.unit.values.items.len);

    try e.tags.append(alloc, .Unit);
    try e.offsets.append(alloc, off);
    try e.payloads.unit.values.append(alloc, {});

    return id;
}

fn pushAddressOf(alloc: std.mem.Allocator, nodes: *Storage, target: u32) Lower.Error!u32 {
    const e = &nodes.expressions;
    const id: u32 = @intCast(e.tags.items.len);
    const off: u32 = @intCast(e.payloads.address_of.values.items.len);

    try e.tags.append(alloc, .AddressOf);
    try e.offsets.append(alloc, off);
    try e.payloads.address_of.values.append(alloc, target);

    return id;
}

fn pushTuple(alloc: std.mem.Allocator, nodes: *Storage, items: []const u32) Lower.Error!u32 {
    const e = &nodes.expressions;
    const id: u32 = @intCast(e.tags.items.len);
    const off: u32 = @intCast(e.payloads.tuple.values.items.len);

    try e.tags.append(alloc, .Tuple);
    try e.offsets.append(alloc, off);
    try e.payloads.tuple.values.append(alloc, items);

    return id;
}

fn pushField(alloc: std.mem.Allocator, nodes: *Storage, target: u32, name: []const u8) Lower.Error!u32 {
    const e = &nodes.expressions;
    const id: u32 = @intCast(e.tags.items.len);
    const off: u32 = @intCast(e.payloads.field.fields.target.values.items.len);

    try e.tags.append(alloc, .Field);
    try e.offsets.append(alloc, off);
    try e.payloads.field.fields.target.values.append(alloc, target);
    try e.payloads.field.fields.name.values.append(alloc, name);

    return id;
}

fn pushCall(alloc: std.mem.Allocator, nodes: *Storage, callee: u32, args: []const u32) Lower.Error!u32 {
    const e = &nodes.expressions;
    const id: u32 = @intCast(e.tags.items.len);
    const off: u32 = @intCast(e.payloads.call.fields.callee.values.items.len);

    try e.tags.append(alloc, .Call);
    try e.offsets.append(alloc, off);
    try e.payloads.call.fields.callee.values.append(alloc, callee);
    try e.payloads.call.fields.arguments.values.append(alloc, args);

    return id;
}

fn pushCatchUnreachable(alloc: std.mem.Allocator, nodes: *Storage, value: u32, u_start: u32) Lower.Error!u32 {
    const e = &nodes.expressions;
    const id: u32 = @intCast(e.tags.items.len);
    const off: u32 = @intCast(e.payloads.catch_scope.fields.value.values.items.len);

    try e.tags.append(alloc, .CatchScope);
    try e.offsets.append(alloc, off);
    try e.payloads.catch_scope.fields.value.values.append(alloc, value);
    try e.payloads.catch_scope.fields.capture.values.append(alloc, null);
    try e.payloads.catch_scope.fields.body.fields.start.values.append(alloc, u_start);
    try e.payloads.catch_scope.fields.body.fields.len.values.append(alloc, 1);

    return id;
}

fn pushConstDecl(alloc: std.mem.Allocator, nodes: *Storage, name: []const u8, value: u32) Lower.Error!u32 {
    const d = &nodes.declaration_rows;
    const id: u32 = @intCast(d.tags.items.len);
    const off: u32 = @intCast(d.payloads.constant.fields.name.values.items.len);

    try d.tags.append(alloc, .Constant);
    try d.offsets.append(alloc, off);
    try d.payloads.constant.fields.name.values.append(alloc, name);
    try d.payloads.constant.fields.type_expr.values.append(alloc, null);
    try d.payloads.constant.fields.value.values.append(alloc, value);
    try d.payloads.constant.fields.exported.values.append(alloc, false);

    return id;
}

fn pushVarStmt(alloc: std.mem.Allocator, nodes: *Storage, name: []const u8, type_expr: ?u32, value: u32) Lower.Error!void {
    const s = &nodes.statements;
    const off: u32 = @intCast(s.payloads.variable.fields.name.values.items.len);

    try s.tags.append(alloc, .Variable);
    try s.offsets.append(alloc, off);
    try s.payloads.variable.fields.name.values.append(alloc, name);
    try s.payloads.variable.fields.type_expr.values.append(alloc, type_expr);
    try s.payloads.variable.fields.value.values.append(alloc, value);
    try s.payloads.variable.fields.exported.values.append(alloc, false);
}

fn pushConstStmt(alloc: std.mem.Allocator, nodes: *Storage, name: []const u8, type_expr: ?u32, value: u32) Lower.Error!void {
    const s = &nodes.statements;
    const off: u32 = @intCast(s.payloads.constant.fields.name.values.items.len);

    try s.tags.append(alloc, .Constant);
    try s.offsets.append(alloc, off);
    try s.payloads.constant.fields.name.values.append(alloc, name);
    try s.payloads.constant.fields.type_expr.values.append(alloc, type_expr);
    try s.payloads.constant.fields.value.values.append(alloc, value);
    try s.payloads.constant.fields.exported.values.append(alloc, false);
}

fn pushDeferStmt(alloc: std.mem.Allocator, nodes: *Storage, expr: u32) Lower.Error!void {
    const s = &nodes.statements;
    const off: u32 = @intCast(s.payloads.defer_expression.values.items.len);

    try s.tags.append(alloc, .DeferExpression);
    try s.offsets.append(alloc, off);
    try s.payloads.defer_expression.values.append(alloc, expr);
}

fn pushUnreachableStmt(alloc: std.mem.Allocator, nodes: *Storage) Lower.Error!void {
    const s = &nodes.statements;
    const off: u32 = @intCast(s.payloads.unreachable_stmt.values.items.len);

    try s.tags.append(alloc, .UnreachableStmt);
    try s.offsets.append(alloc, off);
    try s.payloads.unreachable_stmt.values.append(alloc, {});
}

fn pushExprStmt(alloc: std.mem.Allocator, nodes: *Storage, expr: u32) Lower.Error!void {
    const s = &nodes.statements;
    const off: u32 = @intCast(s.payloads.expression.values.items.len);

    try s.tags.append(alloc, .Expression);
    try s.offsets.append(alloc, off);
    try s.payloads.expression.values.append(alloc, expr);
}

fn pushResultStmt(alloc: std.mem.Allocator, nodes: *Storage, expr: ?u32) Lower.Error!void {
    const s = &nodes.statements;
    const off: u32 = @intCast(s.payloads.result.values.items.len);

    try s.tags.append(alloc, .Result);
    try s.offsets.append(alloc, off);
    try s.payloads.result.values.append(alloc, expr);
}
