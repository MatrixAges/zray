const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
const zx = @import("zx");
const State = @import("state.zig");
const Zx = @import("zx.zig");
const AppState = @import("../../app_state.zig");
const init_helper = @import("local_ref_init.zig");

pub fn compile(temp: std.mem.Allocator, state: *State, path: []const u8, prepared: Zx.Prepared, specs: anytype, f_bindings: []const frontend.project.FunctionImport) State.Error![]const AppState.StateRef {
    if (specs.len == 0) return &.{};

    var aliases, var funcs = .{ std.ArrayList(zx.ir.Export).empty, std.ArrayList(frontend.project.FunctionImport).empty };

    for ([_][]const zx.ir.Export{ prepared.signature.type_imports, prepared.signature.signature.exports }) |list| for (list) |a| {
        if (!std.mem.eql(u8, a.name, "Input") and !std.mem.eql(u8, a.name, "Output")) try aliases.append(temp, a);
    };

    const consts = try std.mem.concat(temp, zx.ir.Constant, &.{ prepared.signature.constant_imports, prepared.signature.signature.constant_exports });

    for (f_bindings) |b| if (!std.mem.startsWith(u8, b.name, "__zx_")) try funcs.append(temp, b);

    const out = try temp.alloc(AppState.StateRef, specs.len);

    for (specs, out, 0..) |spec, *dst, slot| {
        const loc = zx.source.locate(prepared.source, @intCast(spec.offset));
        const rloc: rx.ast.Location = .{ .offset = @intCast(spec.offset), .line = loc.line, .column = loc.column };
        const expected = init_helper.resolveTypeName(spec.type_source, aliases.items) orelse return state.reject(rloc, "type_mismatch", "unknown type in local useRef<T>");
        var parsed = try frontend.parseExpressionInput(temp, spec.initial_source, path);

        defer parsed.deinit();

        if (parsed.diagnostic()) |d| return state.reject(rloc, @tagName(d.code), d.message);

        const p = try frontend.expressions.compileInput(state.allocator, &parsed, .{ .types = state.types.items.view(), .borrow_types = true, .type_storage = &state.types.items, .type_allocator = state.allocator, .native_modules = state.native_modules.view(), .borrow_native_modules = true, .aliases = aliases.items, .constants = consts, .function_imports = funcs.items, .functions = state.functions.view(), .expected = expected, .scratch_backing = temp }, false);

        if (p.value == .diagnostic) return state.reject(rloc, @tagName(p.value.diagnostic.code), p.value.diagnostic.message);

        const prog = try init_helper.finalize(state, p.value.ir, rloc);

        dst.* = .{ .name = try std.fmt.allocPrint(state.allocator, "__lref_{d}", .{slot}), .is_default = false, .identity = try std.fmt.allocPrint(state.allocator, "$lref.{s}:{d}", .{ path, slot }), .value_type = prog.output_type, .owned = false, .sync = true, .is_atomic = true, .init_program = prog, .location = rloc };

        try state.local_refs.append(state.allocator, dst.*);
    }

    return out;
}
