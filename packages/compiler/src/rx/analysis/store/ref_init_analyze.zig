const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
const zx = @import("zx");
const target = @import("../call/target.zig");
pub const Res = union(enum) { ir: zx.ir.Program, diag: target.Diagnostic };
const empty_ctrl: zx.ir.ControlTable = .{};

pub fn borrowedProgram(alloc: std.mem.Allocator, path: []const u8, vt: zx.ir.TypeId, ctx: *const frontend.Context) std.mem.Allocator.Error!zx.ir.Program {
    const exps = try alloc.alloc(zx.ir.Export, 1);
    exps[0] = .{ .name = "Output", .type_id = vt };

    return .{ .file_name = path, .types = ctx.types, .exports = exps, .symbols = .{}, .expressions = .{}, .input_type = frontend.types.scalarId(.void), .output_type = vt, .body = .{ .control = &empty_ctrl, .root = null }, .native_modules = ctx.native_modules, .type_only = true };
}

pub fn compileInit(alloc: std.mem.Allocator, backing: std.mem.Allocator, path: []const u8, body_src: []const u8, is_block: bool, vt: zx.ir.TypeId, cap: ?frontend.expressions.Binding, bindings: []const frontend.expressions.Binding, aliases: []const zx.ir.Export, imps: []const frontend.project.FunctionImport, ctx: *frontend.Context, fns: zx.ir.FunctionTable) rx.HostError!Res {
    var parsed = if (is_block) try frontend.parseStateBlockInput(backing, body_src, path) else try frontend.parseExpressionInput(backing, body_src, path);

    defer parsed.deinit();

    if (parsed.diagnostic()) |d| return .{ .diag = .{ .path = path, .location = rx.sourceLocation(body_src, @intCast(d.span.start)), .code = @tagName(d.code), .message = try alloc.dupe(u8, d.message) } };

    const res = try frontend.expressions.compileInput(alloc, &parsed, .{ .types = ctx.types, .native_modules = ctx.native_modules, .aliases = aliases, .function_imports = imps, .functions = fns, .bindings = bindings, .capability_binding = cap, .expected = vt, .scratch_backing = backing }, false);

    if (res.value == .diagnostic) {
        const d = res.value.diagnostic;

        return .{ .diag = .{ .path = path, .location = rx.sourceLocation(body_src, @intCast(d.span.start)), .code = @tagName(d.code), .message = try alloc.dupe(u8, d.message) } };
    }

    ctx.types = res.value.ir.types;

    return .{ .ir = res.value.ir };
}

pub fn disposeProgram(alloc: std.mem.Allocator, path: []const u8, vt: zx.ir.TypeId, dispose_fn_id: zx.ir.FunctionId, ctx: *const frontend.Context, fns: zx.ir.FunctionTable) rx.HostError!Res {
    const syms = try zx.ir.SymbolTable.fromValues(alloc, &.{.{ .name = "in", .type_id = vt, .span = .{ .start = 0, .end = 0 }, .ownership = .owned }});

    const exprs = try zx.ir.ExpressionTable.fromValues(alloc, &.{
        .{ .type_id = vt, .span = .{ .start = 0, .end = 0 }, .value = .{ .reference = @fromBackingInt(0) } },
        .{ .type_id = frontend.types.scalarId(.void), .span = .{ .start = 0, .end = 0 }, .value = .{ .call = .{ .function = dispose_fn_id, .argument = @fromBackingInt(0), .stores = &.{} } } },
    });

    const ctrl = try alloc.create(zx.ir.ControlTable);

    ctrl.* = .{ .statement_kinds = &.{ .Evaluate, .Result }, .statement_payloads = &.{ 0, 0 }, .evaluations = &.{1}, .results = &.{null}, .block_first = &.{0}, .block_count = &.{2} };

    const prog: zx.ir.Program = .{ .file_name = path, .types = ctx.types, .symbols = syms, .expressions = exprs, .input_type = vt, .output_type = frontend.types.scalarId(.void), .output_ownership = .copy, .body = .{ .control = ctrl, .root = @fromBackingInt(0) }, .functions = fns, .native_modules = ctx.native_modules };

    if (try frontend.validateIr(alloc, prog)) |d| return .{ .diag = .{ .path = path, .location = .{ .offset = 0, .line = 1, .column = 1 }, .code = @tagName(d.code), .message = try alloc.dupe(u8, d.message) } };

    return .{ .ir = prog };
}
