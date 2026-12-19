const std = @import("std");
const types = @import("types.zig");

const NfaBuilder = struct {
    allocator: std.mem.Allocator,
    states: std.ArrayList(types.NfaState),
    reverse: bool,
    fn addState(self: *NfaBuilder, op: types.NfaOp, next: u32) types.Error!u32 {
        if (self.states.items.len >= types.MAX_NFA_STATES) {
            return error.PatternTooLarge;
        }

        const idx: u32 = @intCast(self.states.items.len);

        try self.states.append(self.allocator, .{
            .op = op,
            .next = next,
        });

        return idx;
    }
    fn compileNode(self: *NfaBuilder, ast: *const types.ParsedAst, node_id: u32, next_id: u32) types.Error!u32 {
        const node = ast.nodes[node_id];

        switch (node) {
            .empty => return next_id,
            .byte => |b| return self.addState(.{ .byte = b }, next_id),
            .class => |c| return self.addState(.{ .class = c }, next_id),
            .anchor => |kind| {
                const eff: types.AnchorKind = if (self.reverse) switch (kind) {
                    .start_text => .end_text,
                    .end_text => .start_text,
                    .start_line => .end_line,
                    .end_line => .start_line,
                    .word_boundary => .word_boundary,
                    .not_word_boundary => .not_word_boundary,
                } else kind;

                return self.addState(.{ .anchor = eff }, next_id);
            },
            .concat => |cat| {
                const kids = ast.children[cat.start .. cat.start + cat.len];
                var cur = next_id;

                if (self.reverse) {
                    for (kids) |cid| {
                        cur = try self.compileNode(ast, cid, cur);
                    }
                } else {
                    var i = kids.len;

                    while (i > 0) {
                        i -= 1;
                        cur = try self.compileNode(ast, kids[i], cur);
                    }
                }

                return cur;
            },
            .alt => |alt| {
                const kids = ast.children[alt.start .. alt.start + alt.len];

                if (kids.len == 0) return next_id;

                var entries: std.ArrayList(u32) = .empty;

                defer entries.deinit(self.allocator);

                for (kids) |cid| {
                    try entries.append(self.allocator, try self.compileNode(ast, cid, next_id));
                }

                var i = entries.items.len - 1;
                var cur = entries.items[i];

                while (i > 0) {
                    i -= 1;

                    cur = try self.addState(.{ .split = .{
                        .a = entries.items[i],
                        .b = cur,
                    } }, types.NO_STATE);
                }

                return cur;
            },
            .repeat => |rep| {
                if (rep.max == 0) return next_id;

                if (rep.max == types.UNBOUNDED) {
                    const loop_split = try self.addState(.{ .split = .{
                        .a = types.NO_STATE,
                        .b = types.NO_STATE,
                    } }, types.NO_STATE);

                    const body_entry = try self.compileNode(ast, rep.child, loop_split);

                    if (body_entry == loop_split) {
                        // Nullable-empty body repeated unboundedly reduces to next_id.
                        self.states.items[loop_split].op = .{ .split = .{ .a = next_id, .b = next_id } };

                        return next_id;
                    }

                    self.states.items[loop_split].op = .{ .split = if (rep.greedy) .{
                        .a = body_entry,
                        .b = next_id,
                    } else .{
                        .a = next_id,
                        .b = body_entry,
                    } };

                    if (rep.min == 0) return loop_split;

                    var cur = body_entry;
                    var k: u32 = 1;

                    while (k < rep.min) : (k += 1) {
                        cur = try self.compileNode(ast, rep.child, cur);
                    }

                    return cur;
                }

                var cur = next_id;
                const opt_count = rep.max - rep.min;
                var k: u32 = 0;

                while (k < opt_count) : (k += 1) {
                    const opt_entry = try self.compileNode(ast, rep.child, cur);

                    if (opt_entry != cur) {
                        cur = try self.addState(.{ .split = if (rep.greedy) .{
                            .a = opt_entry,
                            .b = cur,
                        } else .{
                            .a = cur,
                            .b = opt_entry,
                        } }, types.NO_STATE);
                    }
                }

                var m: u32 = 0;

                while (m < rep.min) : (m += 1) {
                    cur = try self.compileNode(ast, rep.child, cur);
                }

                return cur;
            },
        }
    }
};

pub fn compileSingle(allocator: std.mem.Allocator, ast: *const types.ParsedAst, pattern_id: u32) types.Error!types.Nfa {
    var builder = NfaBuilder{
        .allocator = allocator,
        .states = .empty,
        .reverse = false,
    };

    errdefer builder.states.deinit(allocator);

    const match_id = try builder.addState(.{ .match_state = pattern_id }, types.NO_STATE);
    const start = try builder.compileNode(ast, ast.root, match_id);

    return .{
        .states = try builder.states.toOwnedSlice(allocator),
        .start = start,
        .has_anchors = ast.has_anchors,
        .pattern_count = 1,
        .allocator = allocator,
    };
}

pub fn compileMulti(allocator: std.mem.Allocator, asts: []const types.ParsedAst) types.Error!types.Nfa {
    if (asts.len == 0) return error.EmptyPatternSet;

    var builder = NfaBuilder{
        .allocator = allocator,
        .states = .empty,
        .reverse = false,
    };

    errdefer builder.states.deinit(allocator);

    var entries: std.ArrayList(u32) = .empty;

    defer entries.deinit(allocator);

    var has_anchors = false;

    for (asts, 0..) |*ast, idx| {
        if (ast.has_anchors) has_anchors = true;

        const match_id = try builder.addState(.{ .match_state = @intCast(idx) }, types.NO_STATE);
        const entry = try builder.compileNode(ast, ast.root, match_id);

        try entries.append(allocator, entry);
    }

    var i = entries.items.len - 1;
    var start = entries.items[i];

    while (i > 0) {
        i -= 1;

        start = try builder.addState(.{ .split = .{
            .a = entries.items[i],
            .b = start,
        } }, types.NO_STATE);
    }

    return .{
        .states = try builder.states.toOwnedSlice(allocator),
        .start = start,
        .has_anchors = has_anchors,
        .pattern_count = @intCast(asts.len),
        .allocator = allocator,
    };
}

pub fn compileReverse(allocator: std.mem.Allocator, ast: *const types.ParsedAst, pattern_id: u32) types.Error!types.Nfa {
    var builder = NfaBuilder{
        .allocator = allocator,
        .states = .empty,
        .reverse = true,
    };

    errdefer builder.states.deinit(allocator);

    const match_id = try builder.addState(.{ .match_state = pattern_id }, types.NO_STATE);
    const start = try builder.compileNode(ast, ast.root, match_id);

    return .{
        .states = try builder.states.toOwnedSlice(allocator),
        .start = start,
        .has_anchors = ast.has_anchors,
        .pattern_count = 1,
        .allocator = allocator,
    };
}

const Thread = struct {
    state: u32,
    start: usize,
};

inline fn evalAnchor(kind: types.AnchorKind, text: []const u8, pos: usize) bool {
    return switch (kind) {
        .start_text => pos == 0,
        .end_text => pos == text.len,
        .start_line => pos == 0 or text[pos - 1] == '\n',
        .end_line => pos == text.len or text[pos] == '\n',
        .word_boundary => {
            const prev_w = pos > 0 and types.isWordByte(text[pos - 1]);
            const next_w = pos < text.len and types.isWordByte(text[pos]);

            return prev_w != next_w;
        },
        .not_word_boundary => {
            const prev_w = pos > 0 and types.isWordByte(text[pos - 1]);
            const next_w = pos < text.len and types.isWordByte(text[pos]);

            return prev_w == next_w;
        },
    };
}

pub const ThompsonVm = struct {
    nfa: *const types.Nfa,
    allocator: std.mem.Allocator,
    pub fn init(allocator: std.mem.Allocator, nfa: *const types.Nfa) types.Error!ThompsonVm {
        return .{
            .nfa = nfa,
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *ThompsonVm) void {
        _ = self;
    }
    pub fn isMatch(self: *const ThompsonVm, text: []const u8) types.Error!bool {
        const n = self.nfa.states.len;

        if (n == 0) return false;

        var curr: std.ArrayList(u32) = .empty;

        defer curr.deinit(self.allocator);

        var next: std.ArrayList(u32) = .empty;

        defer next.deinit(self.allocator);

        var dfs: std.ArrayList(u32) = .empty;

        defer dfs.deinit(self.allocator);

        const visited = try self.allocator.alloc(u32, n);

        defer self.allocator.free(visited);
        @memset(visited, 0);

        var gen: u32 = 1;
        var pos: usize = 0;

        while (pos <= text.len) : (pos += 1) {
            gen +%= 1;

            if (gen == 0) {
                @memset(visited, 0);

                gen = 1;
            }

            // Expand existing states + new unanchored start at pos.
            dfs.clearRetainingCapacity();

            // Push start after existing so existing stay active, order doesn't matter for bool isMatch.
            try dfs.append(self.allocator, self.nfa.start);

            for (curr.items) |s| {
                try dfs.append(self.allocator, s);
            }

            next.clearRetainingCapacity();

            while (dfs.items.len > 0) {
                const s = dfs.pop().?;

                if (s == types.NO_STATE or s >= n) continue;
                if (visited[s] == gen) continue;

                visited[s] = gen;

                const st = self.nfa.states[s];

                switch (st.op) {
                    .match_state => return true,
                    .split => |sp| {
                        try dfs.append(self.allocator, sp.b);
                        try dfs.append(self.allocator, sp.a);
                    },
                    .anchor => |kind| {
                        if (evalAnchor(kind, text, pos)) {
                            try dfs.append(self.allocator, st.next);
                        }
                    },
                    .byte => |b| {
                        if (pos < text.len and text[pos] == b and st.next != types.NO_STATE) {
                            try next.append(self.allocator, st.next);
                        }
                    },
                    .class => |cls| {
                        if (pos < text.len and cls.contains(text[pos]) and st.next != types.NO_STATE) {
                            try next.append(self.allocator, st.next);
                        }
                    },
                }
            }

            if (pos == text.len) break;

            std.mem.swap(std.ArrayList(u32), &curr, &next);
        }

        return false;
    }
    pub fn findAt(self: *const ThompsonVm, text: []const u8, start_pos: usize) types.Error!?types.Match {
        if (start_pos > text.len) return null;

        const n = self.nfa.states.len;

        if (n == 0) return null;

        var curr: std.ArrayList(Thread) = .empty;

        defer curr.deinit(self.allocator);

        var next: std.ArrayList(Thread) = .empty;

        defer next.deinit(self.allocator);

        var expanded: std.ArrayList(Thread) = .empty;

        defer expanded.deinit(self.allocator);

        var dfs: std.ArrayList(u32) = .empty;

        defer dfs.deinit(self.allocator);

        const visited = try self.allocator.alloc(u32, n);

        defer self.allocator.free(visited);
        @memset(visited, 0);

        var gen: u32 = 1;
        var best_match: ?types.Match = null;
        var pos: usize = start_pos;

        while (pos <= text.len) : (pos += 1) {
            if (best_match != null and curr.items.len == 0) break;

            gen +%= 1;

            if (gen == 0) {
                @memset(visited, 0);

                gen = 1;
            }

            expanded.clearRetainingCapacity();

            // Expand existing threads first (strictly earlier start and/or higher priority).
            for (curr.items) |t| {
                if (best_match) |bm| {
                    if (t.start > bm.start) break;
                }

                try self.expandPriorityThread(&dfs, &expanded, visited, gen, t.state, t.start, text, pos);
            }

            // Start a new attempt at `pos` only if no match has been found yet.
            if (best_match == null) {
                try self.expandPriorityThread(&dfs, &expanded, visited, gen, self.nfa.start, pos, text, pos);
            }

            next.clearRetainingCapacity();

            for (expanded.items) |t| {
                if (best_match) |bm| {
                    if (t.start > bm.start) break;
                }

                const st = self.nfa.states[t.state];

                switch (st.op) {
                    .match_state => {
                        best_match = .{ .start = t.start, .end = pos };

                        // Lower-priority threads at this start or later starts cannot beat this match.
                        break;
                    },
                    .byte => |b| {
                        if (pos < text.len and text[pos] == b and st.next != types.NO_STATE) {
                            try next.append(self.allocator, .{ .state = st.next, .start = t.start });
                        }
                    },
                    .class => |cls| {
                        if (pos < text.len and cls.contains(text[pos]) and st.next != types.NO_STATE) {
                            try next.append(self.allocator, .{ .state = st.next, .start = t.start });
                        }
                    },
                    .split, .anchor => {},
                }
            }

            if (pos == text.len) break;

            std.mem.swap(std.ArrayList(Thread), &curr, &next);
        }

        return best_match;
    }
    fn expandPriorityThread(
        self: *const ThompsonVm,
        dfs: *std.ArrayList(u32),
        expanded: *std.ArrayList(Thread),
        visited: []u32,
        gen: u32,
        init_state: u32,
        start: usize,
        text: []const u8,
        pos: usize,
    ) types.Error!void {
        dfs.clearRetainingCapacity();

        try dfs.append(self.allocator, init_state);

        while (dfs.items.len > 0) {
            const s = dfs.pop().?;

            if (s == types.NO_STATE or s >= self.nfa.states.len) continue;
            if (visited[s] == gen) continue;

            visited[s] = gen;

            const st = self.nfa.states[s];

            switch (st.op) {
                .split => |sp| {
                    // Push b first so a is popped first (leftmost-first priority).
                    try dfs.append(self.allocator, sp.b);
                    try dfs.append(self.allocator, sp.a);
                },
                .anchor => |kind| {
                    if (evalAnchor(kind, text, pos)) {
                        try dfs.append(self.allocator, st.next);
                    }
                },
                .byte, .class, .match_state => {
                    try expanded.append(self.allocator, .{ .state = s, .start = start });
                },
            }
        }
    }

    pub fn findAll(self: *const ThompsonVm, text: []const u8, out: []types.Match) types.Error!usize {
        if (out.len == 0) return 0;

        var count: usize = 0;
        var pos: usize = 0;

        while (pos <= text.len and count < out.len) {
            const m = (try self.findAt(text, pos)) orelse break;
            out[count] = m;
            count += 1;

            if (m.end > pos) {
                pos = m.end;
            } else {
                pos += 1;
            }
        }

        return count;
    }
    pub fn countMatches(self: *const ThompsonVm, text: []const u8) types.Error!usize {
        var count: usize = 0;
        var pos: usize = 0;

        while (pos <= text.len) {
            const m = (try self.findAt(text, pos)) orelse break;

            count += 1;

            if (m.end > pos) {
                pos = m.end;
            } else {
                pos += 1;
            }
        }

        return count;
    }

    pub fn scanSetBlock(self: *const ThompsonVm, text: []const u8, out: []types.SetMatch) types.Error!usize {
        var st: types.StreamState = .{};

        return self.scanSetStream(&st, text, out, true);
    }
    pub fn scanSetStream(
        self: *const ThompsonVm,
        state: *types.StreamState,
        chunk: []const u8,
        out: []types.SetMatch,
        is_final: bool,
    ) types.Error!usize {
        const n = self.nfa.states.len;

        if (n == 0) return 0;

        var curr: std.ArrayList(u32) = .empty;

        defer curr.deinit(self.allocator);

        var next: std.ArrayList(u32) = .empty;

        defer next.deinit(self.allocator);

        var dfs: std.ArrayList(u32) = .empty;

        defer dfs.deinit(self.allocator);

        var deferred: std.ArrayList(u32) = .empty;

        defer deferred.deinit(self.allocator);

        try curr.appendSlice(self.allocator, state.curr_states[0..state.curr_len]);

        const visited = try self.allocator.alloc(u32, n);

        defer self.allocator.free(visited);
        @memset(visited, 0);

        const pat_count = @max(@as(usize, 1), self.nfa.pattern_count);
        const emitted_pat = try self.allocator.alloc(u32, pat_count);

        defer self.allocator.free(emitted_pat);
        @memset(emitted_pat, 0);

        var gen: u32 = 1;
        var out_count: usize = 0;
        var pos: usize = 0;

        while (pos <= chunk.len) : (pos += 1) {
            const global_pos = state.offset + pos;
            const prev_b: ?u8 = if (pos > 0) chunk[pos - 1] else state.prev_byte;
            const next_b: ?u8 = if (pos < chunk.len) chunk[pos] else null;
            const at_eof = (pos == chunk.len) and is_final;
            const can_eval_lookahead = (next_b != null) or at_eof;

            gen +%= 1;

            if (gen == 0) {
                @memset(visited, 0);
                @memset(emitted_pat, 0);

                gen = 1;
            }

            dfs.clearRetainingCapacity();

            for (curr.items) |s| {
                try dfs.append(self.allocator, s);
            }

            if (pos < chunk.len or at_eof) {
                try dfs.append(self.allocator, self.nfa.start);
            }

            next.clearRetainingCapacity();
            deferred.clearRetainingCapacity();

            while (dfs.items.len > 0) {
                const s = dfs.pop().?;

                if (s == types.NO_STATE or s >= n) continue;
                if (visited[s] == gen) continue;

                visited[s] = gen;

                const st = self.nfa.states[s];

                switch (st.op) {
                    .split => |sp| {
                        try dfs.append(self.allocator, sp.b);
                        try dfs.append(self.allocator, sp.a);
                    },
                    .anchor => |kind| {
                        switch (kind) {
                            .start_text => {
                                if (global_pos == 0) try dfs.append(self.allocator, st.next);
                            },
                            .start_line => {
                                if (global_pos == 0 or (prev_b != null and prev_b.? == '\n')) {
                                    try dfs.append(self.allocator, st.next);
                                }
                            },
                            .end_text => {
                                if (!can_eval_lookahead) {
                                    try deferred.append(self.allocator, s);
                                } else if (at_eof) {
                                    try dfs.append(self.allocator, st.next);
                                }
                            },
                            .end_line => {
                                if (!can_eval_lookahead) {
                                    try deferred.append(self.allocator, s);
                                } else if (at_eof or (next_b != null and next_b.? == '\n')) {
                                    try dfs.append(self.allocator, st.next);
                                }
                            },
                            .word_boundary, .not_word_boundary => {
                                if (!can_eval_lookahead) {
                                    try deferred.append(self.allocator, s);
                                } else {
                                    const prev_w = if (prev_b) |pb| types.isWordByte(pb) else false;
                                    const next_w = if (next_b) |nb| types.isWordByte(nb) else false;
                                    const is_wb = prev_w != next_w;

                                    if ((kind == .word_boundary) == is_wb) {
                                        try dfs.append(self.allocator, st.next);
                                    }
                                }
                            },
                        }
                    },
                    .match_state => |pat_id| {
                        const pidx: usize = @min(@as(usize, pat_id), pat_count - 1);

                        if (pat_id < pat_count) {
                            if (emitted_pat[pidx] != gen) {
                                emitted_pat[pidx] = gen;

                                if (out_count < out.len) {
                                    out[out_count] = .{ .pattern_id = pat_id, .end = global_pos };
                                    out_count += 1;
                                }
                            }
                        } else if (out_count < out.len) {
                            out[out_count] = .{ .pattern_id = pat_id, .end = global_pos };
                            out_count += 1;
                        }
                    },
                    .byte => |b| {
                        if (pos < chunk.len) {
                            if (chunk[pos] == b and st.next != types.NO_STATE) {
                                try next.append(self.allocator, st.next);
                            }
                        } else if (!is_final) {
                            try deferred.append(self.allocator, s);
                        }
                    },
                    .class => |cls| {
                        if (pos < chunk.len) {
                            if (cls.contains(chunk[pos]) and st.next != types.NO_STATE) {
                                try next.append(self.allocator, st.next);
                            }
                        } else if (!is_final) {
                            try deferred.append(self.allocator, s);
                        }
                    },
                }
            }

            if (pos < chunk.len) {
                std.mem.swap(std.ArrayList(u32), &curr, &next);
            }
        }

        if (!is_final) {
            const keep = @min(deferred.items.len, state.curr_states.len);

            @memcpy(state.curr_states[0..keep], deferred.items[0..keep]);

            state.curr_len = keep;
        } else {
            state.curr_len = 0;
        }

        if (chunk.len > 0) {
            state.prev_byte = chunk[chunk.len - 1];
        }

        state.offset += chunk.len;
        state.started = true;

        return out_count;
    }
};
