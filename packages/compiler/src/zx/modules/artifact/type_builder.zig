const std = @import("std");
const Analysis = @import("../../analysis/analyze.zig");
const Record = @import("../module_record.zig");
const State = @import("type_builder/state.zig");
const Collect = @import("type_builder/collect.zig");
const Emit = @import("type_builder/emit.zig");
const Remap = @import("type_builder/remap.zig");
pub const Isolated = State.Isolated;

pub const Builder = struct {
    scratch: std.heap.ArenaAllocator,
    types: State.EpochMap,
    funcs: State.EpochMap,
    natives: State.EpochMap,
    origin_head: []u32,
    origin_next: []u32,
    stamp: u32 = 0,
    ext_types: std.ArrayList(u32) = .empty,
    fns: std.ArrayList(u32) = .empty,
    nat_list: std.ArrayList(u32) = .empty,
    stack: std.ArrayList(u32) = .empty,
    pub fn init(backing: std.mem.Allocator, analysis: *const Analysis.Result) std.mem.Allocator.Error!Builder {
        var scratch = std.heap.ArenaAllocator.init(backing);

        errdefer scratch.deinit();

        const alloc, const prog = .{ scratch.allocator(), &analysis.value.ir };
        const head = try alloc.alloc(u32, prog.types.count());

        @memset(head, std.math.maxInt(u32));

        const next = try alloc.alloc(u32, analysis.nominal_types.ids.len);

        for (analysis.nominal_types.ids, 0..) |id, idx| if (id < head.len) { next[idx] = head[id]; head[id] = @intCast(idx); };

        const types = try State.EpochMap.init(alloc, prog.types.count());
        const funcs = try State.EpochMap.init(alloc, prog.functions.count());
        const natives = try State.EpochMap.init(alloc, prog.native_modules.count());

        return .{ .scratch = scratch, .types = types, .funcs = funcs, .natives = natives, .origin_head = head, .origin_next = next };
    }

    pub fn deinit(self: *Builder) void { self.scratch.deinit(); }

    pub fn isolate(self: *Builder, allocator: std.mem.Allocator, analysis: *const Analysis.Result, record: Record) std.mem.Allocator.Error!?Isolated {
        if (!State.validBounds(analysis, record)) return null;

        self.stamp +%= 1;

        if (self.stamp == 0 or !try Collect.run(self, analysis, record)) return null;

        return try Remap.run(self, allocator, analysis, record, try Emit.run(self, allocator, analysis, record));
    }
};
