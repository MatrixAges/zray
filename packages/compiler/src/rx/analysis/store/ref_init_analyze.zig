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

pub fn buildAliases(tmp: std.mem.Allocator, base: []const zx.ir.Export, vt: zx.ir.TypeId, fn_names: []const []const u8) std.mem.Allocator.Error!struct { []const zx.ir.Export, []const []const u8 } {
    var out: std.ArrayList(zx.ir.Export), var names: std.ArrayList([]const u8) = .{ .empty, .empty };

    for (base) |a| {
        if (std.mem.eql(u8, a.name, "__ZxRefValue") or hasName(fn_names, a.name) or hasName(names.items, a.name)) continue;
        try out.append(tmp, a);
        try names.append(tmp, a.name);
    }

    try out.append(tmp, .{ .name = "__ZxRefValue", .type_id = vt });
    try names.append(tmp, "__ZxRefValue");

    return .{ out.items, names.items };
}

fn hasName(list: []const []const u8, needle: []const u8) bool {
    for (list) |item| if (std.mem.eql(u8, item, needle)) return true;

    return false;
}

pub fn analyze(alloc: std.mem.Allocator, backing: std.mem.Allocator, path: []const u8, src: []const u8, aliases: []const zx.ir.Export, imps: []const frontend.project.FunctionImport, ctx: *frontend.Context, fns: zx.ir.FunctionTable) rx.HostError!Res {
    var parsed = try frontend.parseModule(backing, src, path);

    defer parsed.deinit();

    if (parsed.diagnostic()) |d| return .{ .diag = .{ .path = path, .location = rx.sourceLocation(src, @intCast(d.span.start)), .code = @tagName(d.code), .message = try alloc.dupe(u8, d.message) } };

    const res = try frontend.analyzeResolvedIn(alloc, &parsed, .{ .types = ctx.types, .nominal_types = ctx.nominal_types, .native_modules = ctx.native_modules, .stores = &.{} }, .{ .aliases = aliases, .imports = imps, .functions = fns });

    if (res.value == .diagnostic) {
        const d = res.value.diagnostic;

        return .{ .diag = .{ .path = path, .location = rx.sourceLocation(src, @intCast(d.span.start)), .code = @tagName(d.code), .message = try alloc.dupe(u8, d.message) } };
    }

    ctx.types, ctx.nominal_types = .{ res.value.ir.types, res.nominal_types };

    return .{ .ir = res.value.ir };
}
