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

    const scope = try LocalStates.collectPureScopePub(temp, prepared, f_bindings);
    const alias_names = try temp.alloc([]const u8, scope.aliases.len);
    const alias_ids = try temp.alloc(u32, scope.aliases.len);

    for (scope.aliases, alias_names, alias_ids) |a, *name, *id| name.*, id.* = .{ a.name, @backingInt(a.type_id) };

    const edges = try LocalStates.callEdgesPub(temp, state.functions.view());
    const out = try temp.alloc(AppState.StateRef, specs.len);

    for (specs, out, 0..) |spec, *dst, slot| {
        const loc = zx.source.locate(prepared.source, @intCast(spec.offset));
        const rloc: rx.ast.Location = .{ .offset = @intCast(spec.offset), .line = loc.line, .column = loc.column };
        const resolved = init_rule.executeCanonical(temp, .{ .ResolveType = .{ .name = spec.type_source, .alias_names = alias_names, .alias_ids = alias_ids } }) catch |err| return Ahead.Preparation.mapFacadeError(err);
        const expected: zx.ir.TypeId = @fromBackingInt(resolved.TypeId orelse return state.reject(rloc, "type_mismatch", "unknown type in local useRef<T>"));
        var prog = try LocalStates.compilePureInitPub(temp, state, path, spec.initial_source, expected, scope, rloc, edges, true);
        prog.types = state.types.items.view();
        dst.* = .{ .name = try std.fmt.allocPrint(state.allocator, "__lref_{d}", .{slot}), .is_default = false, .identity = try std.fmt.allocPrint(state.allocator, "$lref.{s}:{d}", .{ path, slot }), .value_type = prog.output_type, .owned = false, .sync = true, .is_atomic = true, .init_program = prog, .location = rloc };

        try state.local_refs.append(state.allocator, dst.*);
    }

    return out;
}
