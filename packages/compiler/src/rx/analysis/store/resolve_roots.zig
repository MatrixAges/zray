const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
const zx = @import("zx");
const Store = @import("../store.zig");
const target = @import("../call/target.zig");

pub fn resolve(alloc: std.mem.Allocator, backing: std.mem.Allocator, defs: []Store.Definition, docs: []const frontend.project.Source, base_off: usize) rx.HostError!?target.Diagnostic {
    var rc, var sc = .{ @as(usize, 0), @as(usize, 0) };

    for (defs) |d| {
        rc += d.roots.len;
        sc += d.slices.len;
    }

    if (rc == 0) return null;

    const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxResolveStateRoots", "rx_resolve_state_roots");
    var arena = std.heap.ArenaAllocator.init(backing);

    defer arena.deinit();

    const a = arena.allocator();
    const di, const ds = .{ try a.alloc(std.meta.Elem(@FieldType(rule.ValueInput, "defs")), defs.len), try a.alloc(bool, defs.len) };
    const si, const ri = .{ try a.alloc(std.meta.Elem(@FieldType(rule.ValueInput, "slices")), sc), try a.alloc(std.meta.Elem(@FieldType(rule.ValueInput, "roots")), rc) };
    var s_i, var r_i = .{ @as(usize, 0), @as(usize, 0) };

    for (defs, di, ds, 0..) |d, *dst_d, *dst_s, d_i| {
        dst_d.*, dst_s.* = .{ .{ .name = d.name, .source_path = d.source_path, .non_empty = d.slices.len != 0 or d.contexts.len != 0 or d.roots.len != 0 or d.refs.len != 0 }, d.default_slice };

        for (d.slices) |sl| {
            si[s_i] = .{ .def_idx = d_i, .owner = d.source_path, .default_slice = d.default_slice, .name = sl.name, .export_name = sl.export_name, .is_default = d.default_slice, .identity = sl.identity };
            s_i += 1;
        }

        for (d.roots) |rt| {
            const refs = try a.alloc(std.meta.Elem(@FieldType(@TypeOf(ri[0]), "refs")), rt.slice_refs.len);

            for (rt.slice_refs, refs) |rf, *dst| dst.* = .{ .local_name = rf.local_name, .import_source = rf.import_source, .import_export = rf.import_export, .import_is_default = rf.import_is_default, .offset = rf.location.offset };

            ri[r_i] = .{ .def_idx = d_i, .owner = d.source_path, .refs = refs };
            r_i += 1;
        }
    }

    const res = rule.executeCanonical(a, .{ .defs = di, .def_default_slices = ds, .slices = si, .roots = ri }) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Overflow, error.IntegerOverflow, error.TableFull => return error.InternalOverflow,
        else => unreachable,
    };

    if (!res.ok) return .{ .path = defs[@intCast(res.error_def_idx)].source_path, .location = rx.sourceLocation(docs[@intCast(res.error_def_idx - base_off)].source, @intCast(res.error_offset)), .code = try alloc.dupe(u8, res.error_code), .message = try alloc.dupe(u8, res.error_message) };

    r_i = 0;

    for (defs) |d| for (d.roots) |*rt| {
        const duped = try alloc.alloc([]const u8, res.resolved[r_i].identities.len);

        for (res.resolved[r_i].identities, duped) |id, *dst| dst.* = try alloc.dupe(u8, id);

        rt.slice_identities = duped;
        r_i += 1;
    };

    return null;
}
