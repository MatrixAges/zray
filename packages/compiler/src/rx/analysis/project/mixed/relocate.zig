const std = @import("std");
const ir = @import("zx").ir;
const State = @import("state.zig");
const history = @import("../history.zig");
const Guard = @import("relocate_guard.zig");
const Apply = @import("relocate_apply.zig");
pub const no_map = @import("relocate_check.zig").no_map;

pub fn run(r: anytype, state: *State, first: usize, limit: usize) std.mem.Allocator.Error!usize {
    var pos = first;

    while (pos < limit) : (pos += 1) {
        if (!Guard.canReuseGreen(r, state, pos)) break;
        try Apply.applyModule(r, state, pos);

        publishCheckpoint(state, &r.boundaries[pos + 1]);
    }

    return pos;
}

fn publishCheckpoint(state: *const State, target: *history.Checkpoint) void {
    inline for (@typeInfo(ir.TypeStorage).@"struct".field_names, 0..) |name, i| target.words[i] = @field(state.types.items, name).items.len;
    inline for (@typeInfo(history.OriginStorage).@"struct".field_names, 0..) |name, i| target.words[history.Checkpoint.type_count + i] = @field(state.types.origins.items, name).items.len;

    const ext = history.Checkpoint.extent(struct { functions: usize, native_modules: usize, initializers: usize, libraries: usize }, state);
    target.words[history.Checkpoint.function_slot] = ext.functions;
    target.words[history.Checkpoint.function_slot + 1] = ext.native_modules;
    target.words[history.Checkpoint.function_slot + 2] = ext.initializers;
    target.words[history.Checkpoint.function_slot + 3] = ext.libraries;
}
