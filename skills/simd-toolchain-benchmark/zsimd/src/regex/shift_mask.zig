const std = @import("std");
const types = @import("types.zig");

fn LimEx(comptime MaskT: type, comptime ExtraEdgeT: type, comptime max_pos: usize) type {
    const BitIdx = std.math.Log2Int(MaskT);

    return struct {
        const Self = @This();
        reach: [256]MaskT,
        init_mask: MaskT,
        shift_mask: MaskT,
        self_loop_mask: MaskT,
        accept_mask: MaskT,
        extra_src_mask: MaskT,
        extra_edges: []ExtraEdgeT,
        accept_patterns: [max_pos]u32,
        init_accept_patterns: []u32,
        num_positions: u8,
        nullable: bool,
        is_pure_shift: bool,
        allocator: std.mem.Allocator,
        pub fn compile(allocator: std.mem.Allocator, nfa: *const types.Nfa) types.Error!?Self {
            if (nfa.has_anchors or nfa.states.len == 0) return null;

            const n = nfa.states.len;
            const nfa_to_pos = try allocator.alloc(u32, n);

            defer allocator.free(nfa_to_pos);
            @memset(nfa_to_pos, types.NO_STATE);

            var pos_to_nfa: [max_pos]u32 = undefined;
            var num_pos: usize = 0;

            for (nfa.states, 0..) |st, idx| {
                switch (st.op) {
                    .byte, .class => {
                        if (num_pos >= max_pos) return null;

                        pos_to_nfa[num_pos] = @intCast(idx);
                        nfa_to_pos[idx] = @intCast(num_pos);
                        num_pos += 1;
                    },
                    .anchor => return null,
                    .split, .match_state => {},
                }
            }

            const visited = try allocator.alloc(u32, n);

            defer allocator.free(visited);
            @memset(visited, 0);

            var dfs: std.ArrayList(u32) = .empty;

            defer dfs.deinit(allocator);

            var init_pats: std.ArrayList(u32) = .empty;

            errdefer init_pats.deinit(allocator);

            var extra_edges: std.ArrayList(ExtraEdgeT) = .empty;

            errdefer extra_edges.deinit(allocator);

            var gen: u32 = 1;
            // Compute epsilon-closure from nfa.start -> init_mask + nullable + init_accept_patterns.
            var init_mask: MaskT = 0;
            var nullable = false;

            try computeEpsClosure(
                allocator,
                nfa,
                nfa_to_pos,
                visited,
                &gen,
                &dfs,
                nfa.start,
                &init_mask,
                &nullable,
                &init_pats,
            );

            var shift_mask: MaskT = 0;
            var self_loop_mask: MaskT = 0;
            var accept_mask: MaskT = 0;
            var extra_src_mask: MaskT = 0;
            var accept_patterns: [max_pos]u32 = @splat(0);
            var pat_scratch: std.ArrayList(u32) = .empty;

            defer pat_scratch.deinit(allocator);

            for (0..num_pos) |p| {
                const nfa_idx = pos_to_nfa[p];
                const next_id = nfa.states[nfa_idx].next;
                const p_bit: MaskT = @as(MaskT, 1) << @as(BitIdx, @intCast(p));
                var reach_mask: MaskT = 0;
                var reaches_match = false;

                pat_scratch.clearRetainingCapacity();

                try computeEpsClosure(
                    allocator,
                    nfa,
                    nfa_to_pos,
                    visited,
                    &gen,
                    &dfs,
                    next_id,
                    &reach_mask,
                    &reaches_match,
                    &pat_scratch,
                );

                if (reaches_match and pat_scratch.items.len > 0) {
                    accept_mask |= p_bit;
                    accept_patterns[p] = pat_scratch.items[0];
                }

                if ((reach_mask & p_bit) != 0) {
                    self_loop_mask |= p_bit;
                    reach_mask &= ~p_bit;
                }

                if (p + 1 < num_pos) {
                    const shift_bit: MaskT = @as(MaskT, 1) << @as(BitIdx, @intCast(p + 1));

                    if ((reach_mask & shift_bit) != 0) {
                        shift_mask |= p_bit;
                        reach_mask &= ~shift_bit;
                    }
                }

                if (reach_mask != 0) {
                    extra_src_mask |= p_bit;

                    try extra_edges.append(allocator, .{
                        .src_bit = @intCast(p),
                        .dst_mask = reach_mask,
                    });
                }
            }

            var reach: [256]MaskT = @splat(0);

            for (0..num_pos) |p| {
                const p_bit: MaskT = @as(MaskT, 1) << @as(BitIdx, @intCast(p));
                const st = nfa.states[pos_to_nfa[p]];

                switch (st.op) {
                    .byte => |b| reach[b] |= p_bit,
                    .class => |cls| {
                        for (0..256) |b| {
                            if (cls.contains(@intCast(b))) {
                                reach[b] |= p_bit;
                            }
                        }
                    },
                    else => {},
                }
            }

            const owned_edges = try extra_edges.toOwnedSlice(allocator);

            errdefer allocator.free(owned_edges);

            const owned_init_pats = try init_pats.toOwnedSlice(allocator);

            return .{
                .reach = reach,
                .init_mask = init_mask,
                .shift_mask = shift_mask,
                .self_loop_mask = self_loop_mask,
                .accept_mask = accept_mask,
                .extra_src_mask = extra_src_mask,
                .extra_edges = owned_edges,
                .accept_patterns = accept_patterns,
                .init_accept_patterns = owned_init_pats,
                .num_positions = @intCast(num_pos),
                .nullable = nullable,
                .is_pure_shift = (owned_edges.len == 0),
                .allocator = allocator,
            };
        }
        fn computeEpsClosure(
            allocator: std.mem.Allocator,
            nfa: *const types.Nfa,
            nfa_to_pos: []const u32,
            visited: []u32,
            gen_ptr: *u32,
            dfs: *std.ArrayList(u32),
            start_id: u32,
            out_mask: *MaskT,
            out_match: *bool,
            out_pats: *std.ArrayList(u32),
        ) types.Error!void {
            if (start_id == types.NO_STATE or start_id >= nfa.states.len) return;

            gen_ptr.* +%= 1;

            if (gen_ptr.* == 0) {
                @memset(visited, 0);

                gen_ptr.* = 1;
            }

            const gen = gen_ptr.*;

            dfs.clearRetainingCapacity();

            try dfs.append(allocator, start_id);

            while (dfs.items.len > 0) {
                const s = dfs.pop().?;

                if (s == types.NO_STATE or s >= nfa.states.len) continue;
                if (visited[s] == gen) continue;

                visited[s] = gen;

                const st = nfa.states[s];

                switch (st.op) {
                    .byte, .class => {
                        const p = nfa_to_pos[s];

                        if (p != types.NO_STATE) {
                            out_mask.* |= (@as(MaskT, 1) << @as(BitIdx, @intCast(p)));
                        }
                    },
                    .split => |sp| {
                        try dfs.append(allocator, sp.b);
                        try dfs.append(allocator, sp.a);
                    },
                    .match_state => |pat_id| {
                        out_match.* = true;

                        var seen = false;

                        for (out_pats.items) |existing| {
                            if (existing == pat_id) {
                                seen = true;

                                break;
                            }
                        }

                        if (!seen) {
                            try out_pats.append(allocator, pat_id);
                        }
                    },
                    .anchor => {},
                }
            }
        }
        pub fn deinit(self: *Self) void {
            self.allocator.free(self.extra_edges);
            self.allocator.free(self.init_accept_patterns);
        }
        pub inline fn stepByte(self: *const Self, state: MaskT, b: u8) MaskT {
            var succ = ((state & self.shift_mask) << 1) |
                (state & self.self_loop_mask) |
                self.init_mask;

            if (!self.is_pure_shift and (state & self.extra_src_mask) != 0) {
                for (self.extra_edges) |edge| {
                    if ((state & (@as(MaskT, 1) << edge.src_bit)) != 0) {
                        succ |= edge.dst_mask;
                    }
                }
            }

            return succ & self.reach[b];
        }

        pub fn isMatch(self: *const Self, text: []const u8) bool {
            if (self.nullable) return true;

            var state: MaskT = 0;

            for (text) |b| {
                state = self.stepByte(state, b);

                if ((state & self.accept_mask) != 0) return true;
            }

            return false;
        }
        pub fn scanBlock(self: *const Self, text: []const u8, out: []types.SetMatch) usize {
            var st: types.StreamState = .{};

            return self.scanStream(&st, text, out);
        }
        pub fn scanStream(
            self: *const Self,
            state: *types.StreamState,
            chunk: []const u8,
            out: []types.SetMatch,
        ) usize {
            var count: usize = 0;

            if (!state.started) {
                state.started = true;

                for (self.init_accept_patterns) |pat_id| {
                    if (count < out.len) {
                        out[count] = .{ .pattern_id = pat_id, .end = 0 };
                        count += 1;
                    }
                }
            }

            const mask_ptr = if (MaskT == u64) &state.mask64 else &state.mask128;
            var mask = mask_ptr.*;
            const base_offset = state.offset;

            for (chunk, 0..) |b, i| {
                mask = self.stepByte(mask, b);
                var hits = mask & self.accept_mask;

                while (hits != 0) {
                    const bit: usize = @intCast(@ctz(hits));

                    if (count < out.len) {
                        out[count] = .{
                            .pattern_id = self.accept_patterns[bit],
                            .end = base_offset + i + 1,
                        };

                        count += 1;
                    }

                    hits &= hits - 1;
                }
            }

            mask_ptr.* = mask;
            state.offset += chunk.len;

            return count;
        }
    };
}

pub const LimEx64 = LimEx(u64, types.ExtraEdge64, 64);
pub const LimEx128 = LimEx(u128, types.ExtraEdge128, 128);
