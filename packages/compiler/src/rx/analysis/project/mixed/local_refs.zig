const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
const zx = @import("zx");
const State = @import("state.zig");
const Zx = @import("zx.zig");
const AppState = @import("../../app_state.zig");
const Ahead = @import("ahead.zig");
const LocalStates = @import("local_states.zig");
const init_rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxCheckLocalInit", "rx_check_local_init");

pub fn compile(temp: std.mem.Allocator, state: *State, path: []const u8, prepared: Zx.Prepared, specs: anytype, f_bindings: []const frontend.project.FunctionImport) State.Error![]const AppState.StateRef {
    if (specs.len == 0) return &.{};

    var aliases, var funcs = .{ std.ArrayList(zx.ir.Export).empty, std.ArrayList(frontend.project.FunctionImport).empty };

    for ([_][]const zx.ir.Export{ prepared.signature.type_imports, prepared.signature.signature.exports }) |list| for (list) |a| {
        if (!std.mem.eql(u8, a.name, "Input") and !std.mem.eql(u8, a.name, "Output")) try aliases.append(temp, a);
    };

    const consts = try std.mem.concat(temp, zx.ir.Constant, &.{ prepared.signature.constant_imports, prepared.signature.signature.constant_exports });

    for (f_bindings) |b| if (!std.mem.startsWith(u8, b.name, "__zx_")) try funcs.append(temp, b);

    const alias_names = try temp.alloc([]const u8, aliases.items.len);
    const alias_ids = try temp.alloc(u32, aliases.items.len);

    for (aliases.items, alias_names, alias_ids) |a, *name, *id| name.*, id.* = .{ a.name, @backingInt(a.type_id) };

    const edges = try Ahead.Preparation.collectCallEdges(state, temp);
    const out = try temp.alloc(AppState.StateRef, specs.len);

    // Parallel entries share the edge table, but only Call participates in purity.
    for (state.functions.expressions.items, edges.starts, edges.counts) |exprs, start, *count| {
        if (std.mem.indexOfScalar(@TypeOf(exprs.kinds[0]), exprs.kinds, .Parallel) == null) continue;

        count.* = 0;

        for (exprs.kinds, exprs.lhs) |kind, lhs| if (kind == .Call) {
            edges.ids[start + count.*] = exprs.extra[lhs];
            count.* += 1;
        };
    }

    for (specs, out, 0..) |spec, *dst, slot| {
        const loc = zx.source.locate(prepared.source, @intCast(spec.offset));
        const rloc: rx.ast.Location = .{ .offset = @intCast(spec.offset), .line = loc.line, .column = loc.column };
        const resolved = init_rule.executeCanonical(temp, .{ .ResolveType = .{ .name = spec.type_source, .alias_names = alias_names, .alias_ids = alias_ids } }) catch |err| return Ahead.Preparation.mapFacadeError(err);
        const expected: zx.ir.TypeId = @fromBackingInt(resolved.TypeId orelse return state.reject(rloc, "type_mismatch", "unknown type in local useRef<T>"));
        var parsed = try frontend.parseExpressionInput(temp, spec.initial_source, path);

        defer parsed.deinit();

        if (parsed.diagnostic()) |d| return state.reject(rloc, @tagName(d.code), d.message);

        const p = try frontend.expressions.compileInput(state.allocator, &parsed, .{ .types = state.types.items.view(), .borrow_types = true, .type_storage = &state.types.items, .type_allocator = state.allocator, .native_modules = state.native_modules.view(), .borrow_native_modules = true, .aliases = aliases.items, .constants = consts, .function_imports = funcs.items, .functions = state.functions.view(), .expected = expected, .scratch_backing = temp }, false);

        if (p.value == .diagnostic) return state.reject(rloc, @tagName(p.value.diagnostic.code), p.value.diagnostic.message);

        var prog = p.value.ir;
        const res = init_rule.executeCanonical(temp, .{ .CheckInit = LocalStates.initRequest(state, prog, edges, true) }) catch |err| return Ahead.Preparation.mapFacadeError(err);

        if (!res.Flag) return state.reject(rloc, "contract", "Local useRef<T> only supports pure scalar, enum, or ref initializers");

        prog.types = state.types.items.view();
        dst.* = .{ .name = try std.fmt.allocPrint(state.allocator, "__lref_{d}", .{slot}), .is_default = false, .identity = try std.fmt.allocPrint(state.allocator, "$lref.{s}:{d}", .{ path, slot }), .value_type = prog.output_type, .owned = false, .sync = true, .is_atomic = true, .init_program = prog, .location = rloc };

        try state.local_refs.append(state.allocator, dst.*);
    }

    return out;
}
