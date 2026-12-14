const std = @import("std");
const State = @import("state.zig");

pub fn specializeOne(state: *State, alloc: std.mem.Allocator, owner: []const u8, row: usize, fn_id: u32) State.Error!?u32 {
    if (fn_id >= state.functions.stores.items.len) return null;

    const orig = state.functions.at(fn_id);

    const has_local = for (orig.stores.paths) |p| {
        if (std.mem.startsWith(u8, p, "$lref.")) break true;
    } else false;

    if (!has_local) return null;

    var old_f, var new_f, var old_s, var new_s = .{ std.ArrayList(u32).empty, std.ArrayList(u32).empty, std.ArrayList([]const u8).empty, std.ArrayList([]const u8).empty };

    for (orig.expressions.kinds, orig.expressions.lhs) |k, l| if (k == .Call) {
        const cid = orig.expressions.extra[l];

        if (try specializeOne(state, alloc, owner, row, cid)) |nid| {
            try old_f.append(alloc, cid);
            try new_f.append(alloc, nid);
        }
    };

    for (orig.stores.paths) |p| if (std.mem.startsWith(u8, p, "$lref.")) {
        const scoped = try std.fmt.allocPrint(state.allocator, "$lref.{s}@{d}/{s}", .{ owner, row, p[6..] });

        try old_s.append(alloc, p);
        try new_s.append(alloc, scoped);
        try ensureScoped(state, p, scoped);
    };

    const new_id: u32 = @intCast(state.functions.count());

    try state.cloneFunctionWithRemap(fn_id, new_id, old_f.items, new_f.items, old_s.items, new_s.items);

    return new_id;
}

fn ensureScoped(state: *State, orig: []const u8, scoped: []const u8) std.mem.Allocator.Error!void {
    for (state.local_refs.items) |it| if (std.mem.eql(u8, it.identity, scoped)) return;

    for (state.local_refs.items) |it| if (std.mem.eql(u8, it.identity, orig)) {
        var cp = it;
        cp.identity = scoped;

        return state.local_refs.append(state.allocator, cp);
    };
}
