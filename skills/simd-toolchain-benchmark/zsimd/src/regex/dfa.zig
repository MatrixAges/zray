const std = @import("std");
const types = @import("types.zig");
const teddy = @import("teddy.zig");
pub const DEAD_STATE: u16 = std.math.maxInt(u16);
const ANTI_REDOS_BUDGET: usize = 256;

const DfaTable = struct {
    trans: []u16,
    accept: []bool,
    num_states: u16,
    allocator: std.mem.Allocator,
    fn deinit(self: *DfaTable) void {
        self.allocator.free(self.trans);
        self.allocator.free(self.accept);
    }
};

const StateSetCtx = struct {
    pub fn hash(_: StateSetCtx, key: []const u64) u64 {
        return std.hash.Wyhash.hash(0, std.mem.sliceAsBytes(key));
    }
    pub fn eql(_: StateSetCtx, a: []const u64, b: []const u64) bool {
        return std.mem.eql(u64, a, b);
    }
};

fn refineByByte(byte_class: *[256]u8, num_classes: *u16, target: u8) void {
    const c = byte_class[target];
    var has_other = false;

    for (0..256) |b| {
        if (b != target and byte_class[b] == c) {
            has_other = true;

            break;
        }
    }

    if (has_other and num_classes.* < 256) {
        byte_class[target] = @intCast(num_classes.*);
        num_classes.* += 1;
    }
}

fn refineByClass(byte_class: *[256]u8, num_classes: *u16, cc: types.CharClass) void {
    var has_in: [256]bool = @splat(false);
    var has_out: [256]bool = @splat(false);

    for (0..256) |b| {
        const c = byte_class[b];

        if (cc.contains(@intCast(b))) {
            has_in[c] = true;
        } else {
            has_out[c] = true;
        }
    }

    var new_id: [256]u8 = undefined;
    var cur = num_classes.*;

    for (0..cur) |c| {
        if (has_in[c] and has_out[c] and cur < 256) {
            new_id[c] = @intCast(cur);
            cur += 1;
        } else {
            new_id[c] = @intCast(c);
        }
    }

    for (0..256) |b| {
        if (cc.contains(@intCast(b))) {
            byte_class[b] = new_id[byte_class[b]];
        }
    }

    num_classes.* = cur;
}

fn computeByteClasses(
    fwd_nfa: *const types.Nfa,
    rev_nfa: ?*const types.Nfa,
    byte_class: *[256]u8,
    class_rep: *[256]u8,
) u16 {
    byte_class.* = @splat(0);

    var num_classes: u16 = 1;

    for (fwd_nfa.states) |st| {
        switch (st.op) {
            .byte => |b| refineByByte(byte_class, &num_classes, b),
            .class => |cc| refineByClass(byte_class, &num_classes, cc),
            .split, .anchor, .match_state => {},
        }
    }

    if (rev_nfa) |rn| {
        for (rn.states) |st| {
            switch (st.op) {
                .byte => |b| refineByByte(byte_class, &num_classes, b),
                .class => |cc| refineByClass(byte_class, &num_classes, cc),
                .split, .anchor, .match_state => {},
            }
        }
    }

    for (0..256) |b| {
        class_rep[byte_class[b]] = @intCast(b);
    }

    return num_classes;
}

inline fn setBit(bits: []u64, idx: u32) bool {
    const w = idx >> 6;
    const mask = @as(u64, 1) << @intCast(idx & 63);
    const already = (bits[w] & mask) != 0;
    bits[w] |= mask;

    return !already;
}

fn epsilonClosure(
    nfa: *const types.Nfa,
    bits: []u64,
    stack: *std.ArrayList(u32),
    arena_alloc: std.mem.Allocator,
) types.Error!bool {
    var is_accept = false;

    while (stack.items.len > 0) {
        const s = stack.pop().?;
        const st = nfa.states[s];

        switch (st.op) {
            .split => |sp| {
                if (sp.a != types.NO_STATE and setBit(bits, sp.a)) {
                    try stack.append(arena_alloc, sp.a);
                }

                if (sp.b != types.NO_STATE and setBit(bits, sp.b)) {
                    try stack.append(arena_alloc, sp.b);
                }
            },
            .match_state => {
                is_accept = true;
            },
            .byte, .class, .anchor => {},
        }
    }

    return is_accept;
}

fn isBitSetEmpty(bits: []const u64) bool {
    for (bits) |w| {
        if (w != 0) return false;
    }

    return true;
}

fn buildDfaTable(
    allocator: std.mem.Allocator,
    nfa: *const types.Nfa,
    num_classes: u16,
    class_rep: *const [256]u8,
    unanchored: bool,
) types.Error!?DfaTable {
    if (nfa.states.len == 0 or nfa.states.len > types.MAX_NFA_STATES) return null;
    if (nfa.has_anchors) return null;

    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const aa = arena.allocator();
    const num_words = (nfa.states.len + 63) / 64;
    const stride: usize = num_classes;
    var state_sets: std.ArrayList([]const u64) = .empty;
    var accept_list: std.ArrayList(bool) = .empty;
    var trans_list: std.ArrayList(u16) = .empty;
    var map: std.HashMapUnmanaged([]const u64, u16, StateSetCtx, 80) = .empty;
    var stack: std.ArrayList(u32) = .empty;
    const work_bits = try aa.alloc(u64, num_words);

    @memset(work_bits, 0);

    if (nfa.start != types.NO_STATE) {
        if (setBit(work_bits, nfa.start)) {
            try stack.append(aa, nfa.start);
        }
    }

    const init_accept = try epsilonClosure(nfa, work_bits, &stack, aa);
    const init_key = try aa.dupe(u64, work_bits);

    try state_sets.append(aa, init_key);
    try accept_list.append(aa, init_accept);
    try map.put(aa, init_key, 0);

    var q: usize = 0;

    while (q < state_sets.items.len) : (q += 1) {
        const row_start = trans_list.items.len;

        try trans_list.resize(aa, row_start + stride);

        const row = trans_list.items[row_start..][0..stride];
        const cur_bits = state_sets.items[q];

        for (0..stride) |cls| {
            const rep_b = class_rep[cls];

            @memset(work_bits, 0);
            stack.clearRetainingCapacity();

            for (cur_bits, 0..) |word_val, wi| {
                var w = word_val;

                while (w != 0) : (w &= w - 1) {
                    const st_idx: usize = wi * 64 + @ctz(w);
                    const st = nfa.states[st_idx];

                    const matched = switch (st.op) {
                        .byte => |b| b == rep_b,
                        .class => |cc| cc.contains(rep_b),
                        else => false,
                    };

                    if (matched and st.next != types.NO_STATE) {
                        if (setBit(work_bits, st.next)) {
                            try stack.append(aa, st.next);
                        }
                    }
                }
            }

            if (unanchored and nfa.start != types.NO_STATE) {
                if (setBit(work_bits, nfa.start)) {
                    try stack.append(aa, nfa.start);
                }
            }

            if (!unanchored and isBitSetEmpty(work_bits)) {
                row[cls] = DEAD_STATE;

                continue;
            }

            const next_accept = try epsilonClosure(nfa, work_bits, &stack, aa);

            if (!unanchored and isBitSetEmpty(work_bits)) {
                row[cls] = DEAD_STATE;

                continue;
            }

            if (map.get(work_bits)) |existing_id| {
                row[cls] = existing_id;
            } else {
                if (state_sets.items.len >= types.MAX_DFA_STATES) {
                    return null;
                }

                const new_id: u16 = @intCast(state_sets.items.len);
                const new_key = try aa.dupe(u64, work_bits);

                try state_sets.append(aa, new_key);
                try accept_list.append(aa, next_accept);
                try map.put(aa, new_key, new_id);

                row[cls] = new_id;
            }
        }
    }

    const final_trans = try allocator.dupe(u16, trans_list.items);

    errdefer allocator.free(final_trans);

    const final_accept = try allocator.dupe(bool, accept_list.items);

    return .{
        .trans = final_trans,
        .accept = final_accept,
        .num_states = @intCast(state_sets.items.len),
        .allocator = allocator,
    };
}

pub const DenseDfa = struct {
    byte_class: [256]u8,
    num_classes: u16,
    unanchored_trans: []u16,
    unanchored_accept: []bool,
    unanchored_states: u16,
    anchored_trans: []u16,
    anchored_accept: []bool,
    anchored_states: u16,
    rev_trans: []u16,
    rev_accept: []bool,
    rev_states: u16,
    has_rev: bool,
    reset_classes: [256]bool,
    has_reset_bytes: bool,
    allocator: std.mem.Allocator,
    pub fn compile(
        allocator: std.mem.Allocator,
        fwd_nfa: *const types.Nfa,
        rev_nfa: ?*const types.Nfa,
    ) types.Error!?DenseDfa {
        if (fwd_nfa.has_anchors or fwd_nfa.states.len > types.MAX_NFA_STATES) return null;

        if (rev_nfa) |rn| {
            if (rn.has_anchors or rn.states.len > types.MAX_NFA_STATES) return null;
        }

        var byte_class: [256]u8 = undefined;
        var class_rep: [256]u8 = undefined;
        const num_classes = computeByteClasses(fwd_nfa, rev_nfa, &byte_class, &class_rep);
        var unanchored_tbl = (try buildDfaTable(allocator, fwd_nfa, num_classes, &class_rep, true)) orelse return null;

        errdefer unanchored_tbl.deinit();

        var anchored_tbl = (try buildDfaTable(allocator, fwd_nfa, num_classes, &class_rep, false)) orelse return null;

        errdefer anchored_tbl.deinit();

        var rev_trans: []u16 = &.{};
        var rev_accept: []bool = &.{};
        var rev_states: u16 = 0;
        var has_rev = false;

        if (rev_nfa) |rn| {
            if (try buildDfaTable(allocator, rn, num_classes, &class_rep, false)) |rt| {
                rev_trans = rt.trans;
                rev_accept = rt.accept;
                rev_states = rt.num_states;
                has_rev = true;
            } else {
                return null;
            }
        }

        var reset_classes: [256]bool = @splat(false);
        var has_reset_bytes = false;

        if (!unanchored_tbl.accept[0]) {
            const stride: usize = num_classes;

            for (0..stride) |c| {
                var all_zero = true;

                for (0..unanchored_tbl.num_states) |s| {
                    if (unanchored_tbl.trans[s * stride + c] != 0) {
                        all_zero = false;

                        break;
                    }
                }

                if (all_zero) {
                    reset_classes[c] = true;
                    has_reset_bytes = true;
                }
            }
        }

        return .{
            .byte_class = byte_class,
            .num_classes = num_classes,
            .unanchored_trans = unanchored_tbl.trans,
            .unanchored_accept = unanchored_tbl.accept,
            .unanchored_states = unanchored_tbl.num_states,
            .anchored_trans = anchored_tbl.trans,
            .anchored_accept = anchored_tbl.accept,
            .anchored_states = anchored_tbl.num_states,
            .rev_trans = rev_trans,
            .rev_accept = rev_accept,
            .rev_states = rev_states,
            .has_rev = has_rev,
            .reset_classes = reset_classes,
            .has_reset_bytes = has_reset_bytes,
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *DenseDfa) void {
        self.allocator.free(self.unanchored_trans);
        self.allocator.free(self.unanchored_accept);
        self.allocator.free(self.anchored_trans);
        self.allocator.free(self.anchored_accept);

        if (self.has_rev) {
            self.allocator.free(self.rev_trans);
            self.allocator.free(self.rev_accept);
        }
    }

    pub inline fn isResetByte(self: *const DenseDfa, b: u8) bool {
        return self.reset_classes[self.byte_class[b]];
    }

    pub inline fn stepUnanchored(self: *const DenseDfa, state: u32, b: u8) u32 {
        const stride: usize = self.num_classes;

        return self.unanchored_trans[@as(usize, state) * stride + self.byte_class[b]];
    }

    pub inline fn isUnanchoredAccept(self: *const DenseDfa, state: u32) bool {
        return self.unanchored_accept[state];
    }
    pub fn anchoredFindEnd(self: *const DenseDfa, text: []const u8, start: usize) ?usize {
        var steps: usize = 0;

        return self.anchoredFindEndWithSteps(text, start, &steps);
    }
    fn anchoredFindEndWithSteps(
        self: *const DenseDfa,
        text: []const u8,
        start: usize,
        steps_out: *usize,
    ) ?usize {
        const stride: usize = self.num_classes;
        const trans = self.anchored_trans;
        const acc = self.anchored_accept;
        const bc = &self.byte_class;
        var s: u16 = 0;
        var last_accept: ?usize = if (acc[0]) start else null;
        var i = start;

        while (i < text.len) : (i += 1) {
            s = trans[@as(usize, s) * stride + bc[text[i]]];

            if (s == DEAD_STATE) {
                steps_out.* = i - start + 1;

                return last_accept;
            }

            if (acc[s]) {
                last_accept = i + 1;
            }
        }

        steps_out.* = text.len - start;

        return last_accept;
    }
    pub fn revFindStart(self: *const DenseDfa, text: []const u8, min_bound: usize, end: usize) ?usize {
        if (!self.has_rev) return null;

        const stride: usize = self.num_classes;
        const trans = self.rev_trans;
        const acc = self.rev_accept;
        const bc = &self.byte_class;
        var s: u16 = 0;
        var best_start: ?usize = if (acc[0]) end else null;
        var i = end;

        while (i > min_bound) {
            i -= 1;
            s = trans[@as(usize, s) * stride + bc[text[i]]];

            if (s == DEAD_STATE) break;

            if (acc[s]) {
                best_start = i;
            }
        }

        return best_start;
    }
    fn unanchoredFindFirstEnd(self: *const DenseDfa, text: []const u8, start: usize) ?usize {
        const stride: usize = self.num_classes;
        const trans = self.unanchored_trans;
        const acc = self.unanchored_accept;
        const bc = &self.byte_class;

        if (acc[0]) return start;

        var s: u16 = 0;
        var i = start;

        while (i + 4 <= text.len) {
            const s1 = trans[@as(usize, s) * stride + bc[text[i]]];

            if (acc[s1]) return i + 1;

            const s2 = trans[@as(usize, s1) * stride + bc[text[i + 1]]];

            if (acc[s2]) return i + 2;

            const s3 = trans[@as(usize, s2) * stride + bc[text[i + 2]]];

            if (acc[s3]) return i + 3;

            const s4 = trans[@as(usize, s3) * stride + bc[text[i + 3]]];

            if (acc[s4]) return i + 4;

            s = s4;
            i += 4;
        }

        while (i < text.len) : (i += 1) {
            s = trans[@as(usize, s) * stride + bc[text[i]]];

            if (acc[s]) return i + 1;
        }

        return null;
    }
    fn unanchoredFallbackFind(self: *const DenseDfa, text: []const u8, start: usize) ?types.Match {
        const first_end = self.unanchoredFindFirstEnd(text, start) orelse return null;

        if (self.has_rev) {
            if (self.revFindStart(text, start, first_end)) |s_rev| {
                const real_end = self.anchoredFindEnd(text, s_rev) orelse first_end;

                return .{ .start = s_rev, .end = real_end };
            }
        }

        return .{ .start = start, .end = first_end };
    }
    pub fn isMatch(self: *const DenseDfa, text: []const u8, prefilter: *const teddy.Prefilter) bool {
        const stride: usize = self.num_classes;
        const trans = self.unanchored_trans;
        const acc = self.unanchored_accept;
        const bc = &self.byte_class;

        if (acc[0]) return true;

        var s: u16 = 0;
        var i: usize = 0;

        switch (prefilter.*) {
            .none => {},
            .single_byte, .single_literal, .truffle, .teddy => {
                while (i < text.len) {
                    if (s == 0) {
                        i = prefilter.findNext(text, i) orelse return false;
                    }

                    while (i + 4 <= text.len) {
                        const s1 = trans[@as(usize, s) * stride + bc[text[i]]];
                        const s2 = trans[@as(usize, s1) * stride + bc[text[i + 1]]];
                        const s3 = trans[@as(usize, s2) * stride + bc[text[i + 2]]];
                        const s4 = trans[@as(usize, s3) * stride + bc[text[i + 3]]];

                        if (acc[s1] or acc[s2] or acc[s3] or acc[s4]) return true;

                        s = s4;
                        i += 4;

                        if (s == 0) break;
                    }

                    while (i < text.len and s != 0) : (i += 1) {
                        s = trans[@as(usize, s) * stride + bc[text[i]]];

                        if (acc[s]) return true;
                    }

                    if (i < text.len and s == 0) {
                        s = trans[bc[text[i]]];

                        if (acc[s]) return true;

                        i += 1;
                    }
                }

                return false;
            },
            .inner_literal => |*il| {
                while (i <= text.len) {
                    const lit_pos = il.lit.findNext(text, i +| il.min_prefix) orelse return false;

                    var w = if (il.max_prefix == types.UNBOUNDED) blk: {
                        if (self.has_reset_bytes) {
                            var scan = lit_pos;

                            while (scan > i and !self.isResetByte(text[scan - 1])) : (scan -= 1) {}

                            break :blk scan;
                        }

                        break :blk i;
                    } else @max(i, lit_pos -| il.max_prefix);

                    s = 0;

                    while (w + 4 <= text.len) {
                        const s1 = trans[@as(usize, s) * stride + bc[text[w]]];
                        const s2 = trans[@as(usize, s1) * stride + bc[text[w + 1]]];
                        const s3 = trans[@as(usize, s2) * stride + bc[text[w + 2]]];
                        const s4 = trans[@as(usize, s3) * stride + bc[text[w + 3]]];

                        if (acc[s1] or acc[s2] or acc[s3] or acc[s4]) return true;

                        s = s4;
                        w += 4;

                        if (s == 0 and w > lit_pos) break;
                    }

                    while (w < text.len) : (w += 1) {
                        if (s == 0 and w > lit_pos) break;

                        s = trans[@as(usize, s) * stride + bc[text[w]]];

                        if (acc[s]) return true;
                    }

                    i = @max(w, lit_pos + 1);
                }

                return false;
            },
        }

        while (i + 4 <= text.len) {
            const s1 = trans[@as(usize, s) * stride + bc[text[i]]];
            const s2 = trans[@as(usize, s1) * stride + bc[text[i + 1]]];
            const s3 = trans[@as(usize, s2) * stride + bc[text[i + 2]]];
            const s4 = trans[@as(usize, s3) * stride + bc[text[i + 3]]];

            if (acc[s1] or acc[s2] or acc[s3] or acc[s4]) return true;

            s = s4;
            i += 4;
        }

        while (i < text.len) : (i += 1) {
            s = trans[@as(usize, s) * stride + bc[text[i]]];

            if (acc[s]) return true;
        }

        return false;
    }
    pub fn findAt(
        self: *const DenseDfa,
        text: []const u8,
        start_pos: usize,
        prefilter: *const teddy.Prefilter,
    ) ?types.Match {
        if (start_pos > text.len) return null;

        if (self.anchored_accept[0]) {
            var steps: usize = 0;

            if (self.anchoredFindEndWithSteps(text, start_pos, &steps)) |end| {
                return .{ .start = start_pos, .end = end };
            }
        }

        const bc = &self.byte_class;
        const start_row = self.unanchored_trans[0..self.num_classes];

        switch (prefilter.*) {
            .single_byte, .single_literal, .truffle, .teddy => {
                var pos = start_pos;
                var failed_bytes: usize = 0;

                while (pos < text.len) {
                    const cand = prefilter.findNext(text, pos) orelse return null;
                    var steps: usize = 0;

                    if (self.anchoredFindEndWithSteps(text, cand, &steps)) |end| {
                        return .{ .start = cand, .end = end };
                    }

                    failed_bytes += steps;

                    if (failed_bytes > ANTI_REDOS_BUDGET) {
                        return self.unanchoredFallbackFind(text, cand + 1);
                    }

                    pos = cand + 1;
                }

                return null;
            },
            .inner_literal => |*il| {
                var pos = start_pos;
                var failed_bytes: usize = 0;

                while (pos < text.len) {
                    const lit_pos = il.lit.findNext(text, pos +| il.min_prefix) orelse return null;

                    const window_start = if (il.max_prefix == types.UNBOUNDED) blk: {
                        if (self.has_reset_bytes) {
                            var scan = lit_pos;

                            while (scan > pos and !self.isResetByte(text[scan - 1])) : (scan -= 1) {}

                            break :blk scan;
                        }

                        break :blk pos;
                    } else @max(pos, lit_pos -| il.max_prefix);

                    const max_cand = lit_pos -| il.min_prefix;
                    var c = window_start;

                    while (c <= max_cand and c < text.len) {
                        while (c <= max_cand and c < text.len and start_row[bc[text[c]]] == 0) : (c += 1) {}
                        if (c > max_cand or c >= text.len) break;

                        var steps: usize = 0;

                        if (self.anchoredFindEndWithSteps(text, c, &steps)) |end| {
                            return .{ .start = c, .end = end };
                        }

                        failed_bytes += steps;

                        if (failed_bytes > ANTI_REDOS_BUDGET) {
                            return self.unanchoredFallbackFind(text, c + 1);
                        }

                        c += 1;
                    }

                    pos = @max(c, lit_pos + 1);
                }

                return null;
            },
            .none => {
                var c = start_pos;
                var failed_bytes: usize = 0;

                while (c < text.len) {
                    while (c < text.len and start_row[bc[text[c]]] == 0) : (c += 1) {}
                    if (c >= text.len) return null;

                    var steps: usize = 0;

                    if (self.anchoredFindEndWithSteps(text, c, &steps)) |end| {
                        return .{ .start = c, .end = end };
                    }

                    failed_bytes += steps;

                    if (failed_bytes > ANTI_REDOS_BUDGET) {
                        return self.unanchoredFallbackFind(text, c + 1);
                    }

                    c += 1;
                }

                return null;
            },
        }
    }
};
