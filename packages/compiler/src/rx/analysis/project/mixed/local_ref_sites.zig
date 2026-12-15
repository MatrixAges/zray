const std = @import("std");
const State = @import("state.zig");
const hooks_prefix = "$store.$hooks/";

pub fn specializeOne(state: *State, alloc: std.mem.Allocator, owner: []const u8, row: usize, fn_id: u32) State.Error!?u32 {
    if (fn_id >= state.functions.stores.items.len) return null;

    const orig = state.functions.at(fn_id);

    if (orig.external != null) return null;

    const has_local = for (orig.stores.paths) |p| {
        if (isLocalPath(p)) break true;
    } else false;

    if (!has_local) return null;

    var old_f, var new_f, var old_s, var new_s = .{ std.ArrayList(u32).empty, std.ArrayList(u32).empty, std.ArrayList([]const u8).empty, std.ArrayList([]const u8).empty };

    defer {
        old_f.deinit(alloc);
        new_f.deinit(alloc);
        old_s.deinit(alloc);
        new_s.deinit(alloc);
    }

    for (orig.expressions.kinds, orig.expressions.lhs, orig.expressions.rhs) |k, l, r| {
        const len: usize = switch (k) {
            .Call => 1,
            .Parallel => r,
            else => 0,
        };

        for (0..len) |j| {
            const cid = orig.expressions.extra[l + j];

            if (alreadyMapped(old_f.items, cid)) continue;

            if (try specializeOne(state, alloc, owner, row, cid)) |nid| {
                try old_f.append(alloc, cid);
                try new_f.append(alloc, nid);
            }
        }
    }

    for (orig.stores.paths) |p| if (isLocalPath(p)) {
        const scoped = if (std.mem.startsWith(u8, p, "$lref."))
            try std.fmt.allocPrint(state.allocator, "$lref.{s}@{d}/{s}", .{ owner, row, p[6..] })
        else
            try std.fmt.allocPrint(state.allocator, "{s}{s}@{d}/{s}", .{ hooks_prefix, owner, row, p[hooks_prefix.len..] });
        try old_s.append(alloc, p);
        try new_s.append(alloc, scoped);
        try ensureScoped(state, p, scoped);
    };

    const new_id: u32 = @intCast(state.functions.count());

    try state.cloneFunctionWithRemap(fn_id, new_id, old_f.items, new_f.items, old_s.items, new_s.items);

    return new_id;
}

fn isLocalPath(p: []const u8) bool {
    return std.mem.startsWith(u8, p, "$lref.") or std.mem.startsWith(u8, p, hooks_prefix);
}

fn alreadyMapped(items: []const u32, target: u32) bool {
    for (items) |it| if (it == target) return true;

    return false;
}

fn ensureScoped(state: *State, orig: []const u8, scoped: []const u8) std.mem.Allocator.Error!void {
    if (std.mem.startsWith(u8, orig, hooks_prefix)) {
        for (state.local_states.items) |it| if (std.mem.eql(u8, it.identity, scoped)) return;

        for (state.local_states.items) |it| if (std.mem.eql(u8, it.identity, orig)) {
            var cp = it;
            cp.identity = scoped;

            return state.local_states.append(state.allocator, cp);
        };

        return;
    }

    for (state.local_refs.items) |it| if (std.mem.eql(u8, it.identity, scoped)) return;

    for (state.local_refs.items) |it| if (std.mem.eql(u8, it.identity, orig)) {
        var cp = it;
        cp.identity = scoped;

        return state.local_refs.append(state.allocator, cp);
    };
}
