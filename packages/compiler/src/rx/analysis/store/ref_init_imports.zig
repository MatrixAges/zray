const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
const zx = @import("zx");
const Graph = @import("../project/source_graph/model.zig");
pub const Collected = struct { imports: []const frontend.project.FunctionImport, names: []const []const u8 };

const scan_rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxScanAppStateImports", "rx_scan_app_state_imports");

pub fn collect(alloc: std.mem.Allocator, doc: frontend.project.Source, edges: []const Graph.Edge, natives: zx.ir.NativeModuleTable, fns: zx.ir.FunctionTable) rx.HostError!Collected {
    const sc = scan_rule.executeCanonical(alloc, doc.source) catch |e| return if (e == error.OutOfMemory) error.OutOfMemory else error.InternalOverflow;
    var imps: std.ArrayList(frontend.project.FunctionImport), var names: std.ArrayList([]const u8) = .{ .empty, .empty };

    for (sc.imports) |imp| {
        if (imp.kind == .TypeOnly) continue;

        const edge = for (edges) |e| {
            if (e.location.offset == imp.span.start) break e;
        } else continue;

        if (edge.target != .native or std.mem.eql(u8, edge.target.native, "std:state")) continue;

        const mod_i = for (natives.specifiers, 0..) |s, idx| {
            if (std.mem.eql(u8, s, edge.target.native)) break idx;
        } else continue;

        if (imp.kind == .Function) {
            if (imp.count == 0) continue;

            const k: usize = @intCast(imp.first);
            const dst_n = doc.source[@intCast(sc.names[k].start)..@intCast(sc.names[k].end)];

            for (0..fns.count()) |fi| if (fns.readExternal(fi)) |ext| if (@backingInt(ext.module) == mod_i) {
                const clean = if (ext.export_name) |en| (stripCapMethodName(en) orelse en) else if (ext.member.len == 1) ext.member[0] else continue;

                try imps.append(alloc, .{ .namespace = dst_n, .name = clean, .id = @fromBackingInt(@intCast(fi)), .input_type = @fromBackingInt(fns.input_types[fi]), .output_type = @fromBackingInt(fns.output_types[fi]) });
            };

            try names.append(alloc, dst_n);

            continue;
        }

        for (0..@intCast(imp.count)) |i| {
            const k: usize = @intCast(imp.first + i);
            const src_n = doc.source[@intCast(sc.sources[k].start)..@intCast(sc.sources[k].end)];
            const dst_n = doc.source[@intCast(sc.names[k].start)..@intCast(sc.names[k].end)];
            const fi = findExtFn(mod_i, src_n, fns) orelse continue;

            try imps.append(alloc, .{ .name = dst_n, .id = @fromBackingInt(@intCast(fi)), .input_type = @fromBackingInt(fns.input_types[fi]), .output_type = @fromBackingInt(fns.output_types[fi]) });
            try names.append(alloc, dst_n);
        }
    }

    return .{ .imports = imps.items, .names = names.items };
}

pub fn findCapType(types: zx.ir.TypeTable, natives: zx.ir.NativeModuleTable, vt_idx: u32) ?zx.ir.TypeId {
    for (natives.type_ids) |ids| if (std.mem.indexOfScalar(u32, ids, vt_idx) != null) {
        for (ids) |tid| if (types.at(tid) == .enumeration and types.second[tid] == 1 and std.mem.eql(u8, types.names[types.first[tid]], "capability")) return @fromBackingInt(tid);
    };

    return null;
}

pub fn stripCapMethodName(en: []const u8) ?[]const u8 {
    const prefix = "__zx_cap_";

    if (!std.mem.startsWith(u8, en, prefix)) return null;

    const sep = std.mem.indexOfPos(u8, en, prefix.len, "__") orelse return null;

    if (sep <= prefix.len or sep + 2 >= en.len) return null;

    return en[sep + 2 ..];
}

fn findExtFn(mod_i: usize, name: []const u8, fns: zx.ir.FunctionTable) ?usize {
    if (std.mem.startsWith(u8, name, "__zx_cap_")) return null;

    for (0..fns.count()) |fi| if (fns.readExternal(fi)) |ext| if (@backingInt(ext.module) == mod_i) {
        if (ext.export_name) |en| {
            if (std.mem.eql(u8, en, name)) return fi;
            if (stripCapMethodName(en)) |clean| if (std.mem.eql(u8, clean, name)) return fi;
        } else if (ext.member.len == 1 and std.mem.eql(u8, ext.member[0], name)) {
            return fi;
        }
    };

    return null;
}
