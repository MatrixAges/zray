const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const State = @import("state.zig");
const history = @import("../history.zig");
const Cutoff = @import("cutoff.zig");

pub const no_map: u32 = std.math.maxInt(u32);

pub fn run(r: anytype, state: *State, first: usize, limit: usize) std.mem.Allocator.Error!usize {
    const prev, const prefix = .{ r.previous orelse return first, r.prefix orelse return first };
    const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxMixedRelocatePlan", "rx_mixed_relocate_plan");
    const Input = std.meta.Child(rule.Input);
    const BodyAbi = std.meta.Child(@FieldType(Input, "body_layout"));
    const prev_types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "prev_types")), prev.types);

    const body_layout = comptime &BodyAbi{
        .pointer_size = @sizeOf(*const ir.SymbolTable), .symbol_size = @sizeOf(ir.SymbolTable), .symbol_types = @offsetOf(ir.SymbolTable, "types"),
        .expr_size = @sizeOf(ir.ExpressionTable), .expr_kinds = @offsetOf(ir.ExpressionTable, "kinds"), .expr_lhs = @offsetOf(ir.ExpressionTable, "lhs"), .expr_types = @offsetOf(ir.ExpressionTable, "types"), .expr_extra = @offsetOf(ir.ExpressionTable, "extra"), .call_kind = @intFromEnum(@as(std.meta.Elem(@FieldType(ir.ExpressionTable, "kinds")), .Call)),
        .contract_size = @sizeOf(ir.ContractTable), .contract_symbols = @offsetOf(ir.ContractTable, "symbols"), .contract_expressions = @offsetOf(ir.ContractTable, "expressions"),
        .store_size = @sizeOf(ir.StoreTable), .store_types = @offsetOf(ir.StoreTable, "types"),
        .fn_symbols = @offsetOf(ir.FunctionTable, "symbols"), .fn_expressions = @offsetOf(ir.FunctionTable, "expressions"), .fn_contracts = @offsetOf(ir.FunctionTable, "contracts"), .fn_stores = @offsetOf(ir.FunctionTable, "stores"),
        .little_endian = @import("builtin").target.cpu.arch.endian() == .little,
    };

    const slot, const alloc, var pos = .{ history.Checkpoint.function_slot, state.allocator, first };

    while (pos < limit) : (pos += 1) {
        const idx, const bw0, const bw1, const edges, const ps = .{ state.graph.order[pos], prev.boundaries[pos].words, prev.boundaries[pos + 1].words, prefix.dependencies, prev.derived.dependencies.sources };

        const plan = rule.executeIn(alloc, &.{
            .index = idx, .entry = state.graph.entry, .compiled_dependency = state.graph.modules.items(.compiled_dependency)[idx], .zx_count = state.graph.sources.zx_count, .rx_end = state.graph.sources.rx_end, .prev_zx_count = ps.zx_count, .prev_rx_end = ps.rx_end, .has_signatures = prefix.history.signatures != null,
            .dep_targets = edges.targets, .dep_start = edges.starts[idx], .dep_end = edges.ends[idx], .interface_changed = r.interface_changed, .prev_finished_present = prev.finished.present[idx], .prev_digest_present = prev.digests.present[idx], .curr_digest_present = r.digests.present[idx], .prev_digest = prev.digests.data[idx * 32 ..][0..32], .curr_digest = r.digests.data[idx * 32 ..][0..32],
            .bounds = &.{ .t0 = bw0[0], .t1 = bw1[0], .o0 = bw0[history.Checkpoint.type_count], .o1 = bw1[history.Checkpoint.type_count], .f0 = bw0[slot], .f1 = bw1[slot], .prev_natives0 = bw0[slot + 1], .prev_natives1 = bw1[slot + 1], .prev_inits0 = bw0[slot + 2], .prev_inits1 = bw1[slot + 2], .prev_libs0 = bw0[slot + 3], .prev_libs1 = bw1[slot + 3] },
            .extents = &.{ .types_count = @intCast(state.types.items.count()), .children_count = @intCast(state.types.items.children.items.len), .fields_count = @intCast(state.types.items.field_types.items.len), .names_count = @intCast(state.types.items.names.items.len), .functions_count = @intCast(state.functions.count()), .native_modules_count = state.native_modules.count(), .initializers_count = state.initializers.items.len, .libraries_count = state.libraries.count() },
            .type_map = r.local_to_global_type, .func_map = r.local_to_global_func, .prev_types = &prev_types, .prev_origin_ids = prev.origins.ids, .prev_fn_bytes = std.mem.asBytes(&prev.functions), .prev_fn_input_types = prev.functions.input_types, .prev_fn_output_types = prev.functions.output_types, .prev_fn_native_modules = prev.functions.native_modules,
            .prev_surface = &.{ .bytes = std.mem.asBytes(&prev.finished.surfaces[idx]), .function = prev.finished.functions[idx] }, .surface_layout = Cutoff.surfaceLayout(std.meta.Child(@FieldType(Input, "surface_layout"))), .initializer_layout = Cutoff.initializerLayout(std.meta.Child(@FieldType(Input, "initializer_layout"))), .body_layout = body_layout,
        }) catch |err| switch (@as(anyerror, err)) { error.OutOfMemory, error.Overflow => return error.OutOfMemory, else => unreachable };

        if (!plan.reusable) break;

        const before_t, const before_f = .{ state.types.items.count(), state.functions.count() };

        for (bw0[0]..bw1[0]) |gid| r.local_to_global_type[gid] = @intCast(before_t + (gid - bw0[0]));
        for (bw0[slot]..bw1[slot]) |fid| r.local_to_global_func[fid] = @intCast(before_f + (fid - bw0[slot]));

        inline for (@typeInfo(ir.TypeStorage).@"struct".field_names) |name| try @field(state.types.items, name).appendSlice(alloc, @field(plan.types.?, name));
        try state.types.origins.items.ids.appendSlice(alloc, plan.origin_ids.?);

        inline for (.{ "kinds", "owners", "members", "names" }) |name| try @field(state.types.origins.items, name).appendSlice(alloc, @field(prev.origins, name)[bw0[history.Checkpoint.type_count]..bw1[history.Checkpoint.type_count]]);

        for (bw0[slot]..bw1[slot], plan.functions.?) |fid, rf| {
            var f = prev.functions.at(fid);
            f.input_type, f.output_type, f.symbols.types, f.expressions.types, f.expressions.extra, f.stores.types = .{ @fromBackingInt(rf.input_type), @fromBackingInt(rf.output_type), rf.symbol_types, rf.expr_types, rf.expr_extra, rf.store_types };
            const syms, const exprs = .{ try alloc.alloc(*const ir.SymbolTable, rf.contracts.len), try alloc.alloc(*const ir.ExpressionTable, rf.contracts.len) };

            for (f.contracts.symbols, f.contracts.expressions, rf.contracts, syms, exprs) |cs, ce, rc, *ds, *de| { const sp = try alloc.create(ir.SymbolTable); sp.* = cs.*; sp.types = rc.symbol_types; ds.* = sp; const ep = try alloc.create(ir.ExpressionTable); ep.* = ce.*; ep.types = rc.expr_types; ep.extra = rc.expr_extra; de.* = ep; }

            f.contracts.symbols, f.contracts.expressions = .{ syms, exprs };

            try state.functions.append(alloc, f);
        }

        if (state.verified == before_f) state.verified = state.functions.count();

        var s = prev.finished.surfaces[idx];
        const rs = plan.surface.?;
        s.input_type, s.output_type = .{ @fromBackingInt(rs.input_type), @fromBackingInt(rs.output_type) };
        const ex = try alloc.dupe(ir.Export, s.exports); for (ex, rs.export_types) |*e, t| e.type_id = @fromBackingInt(t);
        const ce = try alloc.dupe(ir.Constant, s.constant_exports); for (ce, rs.constant_types) |*c, t| c.type_id = @fromBackingInt(t);
        const si = try alloc.dupe(@TypeOf(s.store_initializers[0]), s.store_initializers); for (si, rs.initializer_fns) |*x, fn_id| x.function = @fromBackingInt(fn_id);
        const mb = try alloc.dupe(@TypeOf(s.members[0]), s.members); for (mb, rs.members) |*m, rm| { m.id = if (rm.id) |v| @fromBackingInt(v) else null; m.input_type = if (rm.input_type) |v| @fromBackingInt(v) else null; m.output_type = if (rm.output_type) |v| @fromBackingInt(v) else null; }
        s.exports, s.constant_exports, s.store_initializers, s.members = .{ ex, ce, si, mb };
        state.finished.surfaces[idx], state.finished.functions[idx], state.finished.present[idx], r.interface_digests[idx], r.interface_changed[idx] = .{ s, plan.finished_function, true, prev.interface_digests[idx], false };
        r.record.?.reused += 1;

        inline for (@typeInfo(ir.TypeStorage).@"struct".field_names, 0..) |name, i| r.boundaries[pos + 1].words[i] = @field(state.types.items, name).items.len;
        inline for (@typeInfo(history.OriginStorage).@"struct".field_names, 0..) |name, i| r.boundaries[pos + 1].words[history.Checkpoint.type_count + i] = @field(state.types.origins.items, name).items.len;

        const ext = history.Checkpoint.extent(struct { functions: usize, native_modules: usize, initializers: usize, libraries: usize }, state);
        r.boundaries[pos + 1].words[slot..][0..4].* = .{ ext.functions, ext.native_modules, ext.initializers, ext.libraries };
    }

    return pos;
}
