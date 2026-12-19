const std = @import("std");
const bytes_mod = @import("../bytes.zig");
const types = @import("types.zig");
const parser = @import("parser.zig");
const nfa = @import("nfa.zig");
const shift_mask = @import("shift_mask.zig");
const teddy = @import("teddy.zig");
const dfa = @import("dfa.zig");
const ANTI_REDOS_BUDGET: usize = 256;

pub const Regex = struct {
    allocator: std.mem.Allocator,
    kind: types.EngineKind,
    prefilter: teddy.Prefilter,
    exact_len: usize,
    fwd_nfa: ?*types.Nfa,
    rev_nfa: ?*types.Nfa,
    dfa_engine: ?dfa.DenseDfa,
    limex64: ?shift_mask.LimEx64,
    limex128: ?shift_mask.LimEx128,
    thompson: ?nfa.ThompsonVm,
    pub fn compile(
        allocator: std.mem.Allocator,
        pattern: []const u8,
        flags: types.Flags,
    ) types.Error!Regex {
        var ast = try parser.parse(allocator, pattern, flags);

        defer ast.deinit();

        var hint = try parser.extractHint(allocator, &ast);

        defer hint.deinit(allocator);

        var prefilter = try teddy.Prefilter.fromHint(allocator, &hint);

        errdefer prefilter.deinit();

        if (hint == .exact_literal and !ast.has_anchors) {
            return .{
                .allocator = allocator,
                .kind = .literal,
                .prefilter = prefilter,
                .exact_len = hint.exact_literal.bytes.len,
                .fwd_nfa = null,
                .rev_nfa = null,
                .dfa_engine = null,
                .limex64 = null,
                .limex128 = null,
                .thompson = null,
            };
        }

        var has_lazy = false;

        for (ast.nodes) |node| {
            if (node == .repeat and !node.repeat.greedy) {
                has_lazy = true;

                break;
            }
        }

        const fwd_ptr = try allocator.create(types.Nfa);

        errdefer allocator.destroy(fwd_ptr);

        fwd_ptr.* = try nfa.compileSingle(allocator, &ast, 0);

        errdefer fwd_ptr.deinit();

        if (!fwd_ptr.has_anchors and !has_lazy) {
            const rev_ptr = try allocator.create(types.Nfa);

            errdefer allocator.destroy(rev_ptr);

            rev_ptr.* = try nfa.compileReverse(allocator, &ast, 0);

            errdefer rev_ptr.deinit();

            if (try dfa.DenseDfa.compile(allocator, fwd_ptr, rev_ptr)) |compiled_dfa| {
                return .{
                    .allocator = allocator,
                    .kind = .dense_dfa,
                    .prefilter = prefilter,
                    .exact_len = 0,
                    .fwd_nfa = fwd_ptr,
                    .rev_nfa = rev_ptr,
                    .dfa_engine = compiled_dfa,
                    .limex64 = null,
                    .limex128 = null,
                    .thompson = null,
                };
            }

            if (try shift_mask.LimEx64.compile(allocator, fwd_ptr)) |l64| {
                errdefer @constCast(&l64).deinit();

                const vm = try nfa.ThompsonVm.init(allocator, fwd_ptr);

                return .{
                    .allocator = allocator,
                    .kind = .limex64,
                    .prefilter = prefilter,
                    .exact_len = 0,
                    .fwd_nfa = fwd_ptr,
                    .rev_nfa = rev_ptr,
                    .dfa_engine = null,
                    .limex64 = l64,
                    .limex128 = null,
                    .thompson = vm,
                };
            }

            if (try shift_mask.LimEx128.compile(allocator, fwd_ptr)) |l128| {
                errdefer @constCast(&l128).deinit();

                const vm = try nfa.ThompsonVm.init(allocator, fwd_ptr);

                return .{
                    .allocator = allocator,
                    .kind = .limex128,
                    .prefilter = prefilter,
                    .exact_len = 0,
                    .fwd_nfa = fwd_ptr,
                    .rev_nfa = rev_ptr,
                    .dfa_engine = null,
                    .limex64 = null,
                    .limex128 = l128,
                    .thompson = vm,
                };
            }

            const vm = try nfa.ThompsonVm.init(allocator, fwd_ptr);

            return .{
                .allocator = allocator,
                .kind = .thompson_nfa,
                .prefilter = prefilter,
                .exact_len = 0,
                .fwd_nfa = fwd_ptr,
                .rev_nfa = rev_ptr,
                .dfa_engine = null,
                .limex64 = null,
                .limex128 = null,
                .thompson = vm,
            };
        }

        const vm = try nfa.ThompsonVm.init(allocator, fwd_ptr);

        return .{
            .allocator = allocator,
            .kind = .thompson_nfa,
            .prefilter = prefilter,
            .exact_len = 0,
            .fwd_nfa = fwd_ptr,
            .rev_nfa = null,
            .dfa_engine = null,
            .limex64 = null,
            .limex128 = null,
            .thompson = vm,
        };
    }

    pub fn deinit(self: *Regex) void {
        self.prefilter.deinit();

        if (self.dfa_engine) |*d| d.deinit();
        if (self.limex64) |*l| l.deinit();
        if (self.limex128) |*l| l.deinit();
        if (self.thompson) |*vm| vm.deinit();

        if (self.rev_nfa) |rn| {
            rn.deinit();
            self.allocator.destroy(rn);
        }

        if (self.fwd_nfa) |fnfa| {
            fnfa.deinit();
            self.allocator.destroy(fnfa);
        }
    }

    pub fn engineKind(self: *const Regex) types.EngineKind {
        return self.kind;
    }

    pub fn isMatch(self: *const Regex, text: []const u8) bool {
        switch (self.kind) {
            .literal => return self.prefilter.findNext(text, 0) != null,
            .dense_dfa => return self.dfa_engine.?.isMatch(text, &self.prefilter),
            .limex64 => return self.isMatchLimEx(shift_mask.LimEx64, &self.limex64.?, text),
            .limex128 => return self.isMatchLimEx(shift_mask.LimEx128, &self.limex128.?, text),
            .thompson_nfa => return self.thompson.?.isMatch(text) catch false,
        }
    }

    pub fn find(self: *const Regex, text: []const u8) ?types.Match {
        return self.findAt(text, 0);
    }

    pub fn findAt(self: *const Regex, text: []const u8, start: usize) ?types.Match {
        if (start > text.len) return null;

        switch (self.kind) {
            .literal => {
                const pos = self.prefilter.findNext(text, start) orelse return null;

                return .{ .start = pos, .end = pos + self.exact_len };
            },
            .dense_dfa => return self.dfa_engine.?.findAt(text, start, &self.prefilter),
            .limex64 => return self.findAtLimEx(shift_mask.LimEx64, &self.limex64.?, text, start),
            .limex128 => return self.findAtLimEx(shift_mask.LimEx128, &self.limex128.?, text, start),
            .thompson_nfa => return self.thompson.?.findAt(text, start) catch null,
        }
    }

    pub fn findAll(self: *const Regex, text: []const u8, out: []types.Match) usize {
        if (out.len == 0) return 0;

        if (self.kind == .thompson_nfa) {
            return self.thompson.?.findAll(text, out) catch 0;
        }

        var count: usize = 0;
        var pos: usize = 0;

        while (pos <= text.len and count < out.len) {
            const m = self.findAt(text, pos) orelse break;
            out[count] = m;
            count += 1;
            pos = if (m.end > m.start) m.end else m.end + 1;
        }

        return count;
    }

    pub fn countMatches(self: *const Regex, text: []const u8) usize {
        if (self.kind == .literal and self.exact_len == 1 and self.prefilter == .single_byte) {
            return bytes_mod.Bytes(false).countScalar(text, self.prefilter.single_byte);
        }

        if (self.kind == .thompson_nfa) {
            return self.thompson.?.countMatches(text) catch 0;
        }

        var count: usize = 0;
        var pos: usize = 0;

        while (pos <= text.len) {
            const m = self.findAt(text, pos) orelse break;

            count += 1;
            pos = if (m.end > m.start) m.end else m.end + 1;
        }

        return count;
    }
    fn isMatchLimEx(
        self: *const Regex,
        comptime LimExType: type,
        l: *const LimExType,
        text: []const u8,
    ) bool {
        if ((l.init_mask & l.accept_mask) != 0) return true;
        if (self.prefilter == .none) return l.isMatch(text);

        if (self.prefilter.isStartOnly()) {
            var pos: usize = 0;
            var failed_bytes: usize = 0;

            while (pos < text.len) {
                const cand = self.prefilter.findNext(text, pos) orelse return false;
                var m = l.init_mask;
                var i = cand;

                while (i < text.len) : (i += 1) {
                    m = l.stepByte(m, text[i]);

                    if ((m & l.accept_mask) != 0) return true;
                    if (m == 0) break;
                }

                failed_bytes += (i - cand) + 1;

                if (failed_bytes > ANTI_REDOS_BUDGET) {
                    return l.isMatch(text[cand + 1 ..]);
                }

                pos = cand + 1;
            }

            return false;
        }

        switch (self.prefilter) {
            .inner_literal => |*il| {
                if (il.lit.findNext(text, il.min_prefix) == null) return false;

                if (il.max_prefix == types.UNBOUNDED) {
                    return l.isMatch(text);
                }

                var pos: usize = 0;
                var failed_bytes: usize = 0;

                while (pos < text.len) {
                    const lit_pos = il.lit.findNext(text, pos +| il.min_prefix) orelse return false;
                    const win_start = @max(pos, lit_pos -| il.max_prefix);
                    const max_cand = lit_pos -| il.min_prefix;
                    var c = win_start;

                    while (c <= max_cand and c < text.len) : (c += 1) {
                        var m = l.init_mask;
                        var i = c;

                        while (i < text.len) : (i += 1) {
                            m = l.stepByte(m, text[i]);

                            if ((m & l.accept_mask) != 0) return true;
                            if (m == 0) break;
                        }

                        failed_bytes += (i - c) + 1;

                        if (failed_bytes > ANTI_REDOS_BUDGET) {
                            return l.isMatch(text[c + 1 ..]);
                        }
                    }

                    pos = @max(c, lit_pos + 1);
                }

                return false;
            },
            else => return l.isMatch(text),
        }
    }
    fn limExAnchoredFindEnd(
        comptime LimExType: type,
        l: *const LimExType,
        text: []const u8,
        start: usize,
        steps_out: *usize,
    ) ?usize {
        var m = l.init_mask;
        var last_accept: ?usize = if ((m & l.accept_mask) != 0) start else null;
        var i = start;

        while (i < text.len) : (i += 1) {
            m = l.stepByte(m, text[i]);

            if ((m & l.accept_mask) != 0) {
                last_accept = i + 1;
            }

            if (m == 0) {
                steps_out.* = i - start + 1;

                return last_accept;
            }
        }

        steps_out.* = text.len - start;

        return last_accept;
    }
    fn findAtLimEx(
        self: *const Regex,
        comptime LimExType: type,
        l: *const LimExType,
        text: []const u8,
        start: usize,
    ) ?types.Match {
        if ((l.init_mask & l.accept_mask) != 0) {
            var steps: usize = 0;

            if (limExAnchoredFindEnd(LimExType, l, text, start, &steps)) |end| {
                return .{ .start = start, .end = end };
            }
        }

        if (self.prefilter.isStartOnly()) {
            var pos = start;
            var failed_bytes: usize = 0;

            while (pos < text.len) {
                const cand = self.prefilter.findNext(text, pos) orelse return null;
                var steps: usize = 0;

                if (limExAnchoredFindEnd(LimExType, l, text, cand, &steps)) |end| {
                    return .{ .start = cand, .end = end };
                }

                failed_bytes += steps;

                if (failed_bytes > ANTI_REDOS_BUDGET) {
                    if (!l.isMatch(text[cand + 1 ..])) return null;

                    return self.thompson.?.findAt(text, cand + 1) catch null;
                }

                pos = cand + 1;
            }

            return null;
        }

        switch (self.prefilter) {
            .inner_literal => |*il| {
                if (il.lit.findNext(text, start +| il.min_prefix) == null) return null;

                if (il.max_prefix == types.UNBOUNDED) {
                    if (!l.isMatch(text[start..])) return null;

                    return self.thompson.?.findAt(text, start) catch null;
                }

                var pos = start;
                var failed_bytes: usize = 0;

                while (pos < text.len) {
                    const lit_pos = il.lit.findNext(text, pos +| il.min_prefix) orelse return null;
                    const win_start = @max(pos, lit_pos -| il.max_prefix);
                    const max_cand = lit_pos -| il.min_prefix;
                    var c = win_start;

                    while (c <= max_cand and c < text.len) : (c += 1) {
                        var steps: usize = 0;

                        if (limExAnchoredFindEnd(LimExType, l, text, c, &steps)) |end| {
                            return .{ .start = c, .end = end };
                        }

                        failed_bytes += steps;

                        if (failed_bytes > ANTI_REDOS_BUDGET) {
                            if (!l.isMatch(text[c + 1 ..])) return null;

                            return self.thompson.?.findAt(text, c + 1) catch null;
                        }
                    }

                    pos = @max(c, lit_pos + 1);
                }

                return null;
            },
            else => {
                if (!l.isMatch(text[start..])) return null;

                return self.thompson.?.findAt(text, start) catch null;
            },
        }
    }
};

pub const RegexSet = struct {
    allocator: std.mem.Allocator,
    kind: types.EngineKind,
    teddy_exact: ?teddy.Teddy8,
    multi_nfa: ?*types.Nfa,
    limex64: ?shift_mask.LimEx64,
    limex128: ?shift_mask.LimEx128,
    thompson: ?nfa.ThompsonVm,
    pub fn compile(
        allocator: std.mem.Allocator,
        patterns: []const []const u8,
        flags: types.Flags,
    ) types.Error!RegexSet {
        if (patterns.len == 0) return types.Error.EmptyPatternSet;

        const asts = try allocator.alloc(types.ParsedAst, patterns.len);
        var parsed_count: usize = 0;

        errdefer {
            for (asts[0..parsed_count]) |*a| a.deinit();

            allocator.free(asts);
        }

        const hints = try allocator.alloc(types.PrefilterHint, patterns.len);
        var hint_count: usize = 0;

        errdefer {
            for (hints[0..hint_count]) |*h| h.deinit(allocator);

            allocator.free(hints);
        }

        var all_exact = patterns.len <= 64;
        var max_exact_len: usize = 0;

        for (patterns, 0..) |pat, idx| {
            asts[idx] = try parser.parse(allocator, pat, flags);
            parsed_count += 1;
            hints[idx] = try parser.extractHint(allocator, &asts[idx]);
            hint_count += 1;

            if (asts[idx].has_anchors or hints[idx] != .exact_literal) {
                all_exact = false;
            } else {
                const len = hints[idx].exact_literal.bytes.len;

                if (len == 0 or len > 64) {
                    all_exact = false;
                } else if (len > max_exact_len) {
                    max_exact_len = len;
                }
            }
        }

        defer {
            for (hints[0..hint_count]) |*h| h.deinit(allocator);

            allocator.free(hints);
            for (asts[0..parsed_count]) |*a| a.deinit();

            allocator.free(asts);
        }

        if (all_exact) {
            const pieces = try allocator.alloc(types.LiteralPiece, patterns.len);

            defer allocator.free(pieces);

            for (hints, 0..) |h, idx| {
                pieces[idx] = h.exact_literal;
            }

            if (try teddy.Teddy8.compile(allocator, pieces)) |td| {
                return .{
                    .allocator = allocator,
                    .kind = .literal,
                    .teddy_exact = td,
                    .multi_nfa = null,
                    .limex64 = null,
                    .limex128 = null,
                    .thompson = null,
                };
            }
        }

        const nfa_ptr = try allocator.create(types.Nfa);

        errdefer allocator.destroy(nfa_ptr);

        nfa_ptr.* = try nfa.compileMulti(allocator, asts);

        errdefer nfa_ptr.deinit();

        if (!nfa_ptr.has_anchors) {
            if (try shift_mask.LimEx64.compile(allocator, nfa_ptr)) |l64| {
                return .{
                    .allocator = allocator,
                    .kind = .limex64,
                    .teddy_exact = null,
                    .multi_nfa = nfa_ptr,
                    .limex64 = l64,
                    .limex128 = null,
                    .thompson = null,
                };
            }

            if (try shift_mask.LimEx128.compile(allocator, nfa_ptr)) |l128| {
                return .{
                    .allocator = allocator,
                    .kind = .limex128,
                    .teddy_exact = null,
                    .multi_nfa = nfa_ptr,
                    .limex64 = null,
                    .limex128 = l128,
                    .thompson = null,
                };
            }
        }

        const vm = try nfa.ThompsonVm.init(allocator, nfa_ptr);

        return .{
            .allocator = allocator,
            .kind = .thompson_nfa,
            .teddy_exact = null,
            .multi_nfa = nfa_ptr,
            .limex64 = null,
            .limex128 = null,
            .thompson = vm,
        };
    }

    pub fn deinit(self: *RegexSet) void {
        if (self.teddy_exact) |*td| td.deinit();
        if (self.limex64) |*l| l.deinit();
        if (self.limex128) |*l| l.deinit();
        if (self.thompson) |*vm| vm.deinit();

        if (self.multi_nfa) |mn| {
            mn.deinit();
            self.allocator.destroy(mn);
        }
    }

    pub fn isMatchAny(self: *const RegexSet, text: []const u8) bool {
        switch (self.kind) {
            .literal => return self.teddy_exact.?.isMatchExact(text),
            .limex64 => return self.limex64.?.isMatch(text),
            .limex128 => return self.limex128.?.isMatch(text),
            .thompson_nfa => return self.thompson.?.isMatch(text) catch false,
            .dense_dfa => unreachable,
        }
    }

    pub fn scanBlock(self: *const RegexSet, text: []const u8, out: []types.SetMatch) usize {
        if (out.len == 0) return 0;

        switch (self.kind) {
            .literal => return self.teddy_exact.?.scanExactBlock(text, out),
            .limex64 => return self.limex64.?.scanBlock(text, out),
            .limex128 => return self.limex128.?.scanBlock(text, out),
            .thompson_nfa => return self.thompson.?.scanSetBlock(text, out) catch 0,
            .dense_dfa => unreachable,
        }
    }

    pub fn initStream(self: *const RegexSet) types.StreamState {
        switch (self.kind) {
            .limex64 => return .{
                .mask64 = self.limex64.?.init_mask,
                .started = true,
            },
            .limex128 => return .{
                .mask128 = self.limex128.?.init_mask,
                .started = true,
            },
            .literal, .thompson_nfa, .dense_dfa => return .{},
        }
    }
    pub fn scanStream(
        self: *const RegexSet,
        state: *types.StreamState,
        chunk: []const u8,
        out: []types.SetMatch,
    ) usize {
        switch (self.kind) {
            .literal => return scanTeddyStream(&self.teddy_exact.?, state, chunk, out),
            .limex64 => return self.limex64.?.scanStream(state, chunk, out),
            .limex128 => return self.limex128.?.scanStream(state, chunk, out),
            .thompson_nfa => return self.thompson.?.scanSetStream(state, chunk, out, false) catch 0,
            .dense_dfa => unreachable,
        }
    }
    pub fn finishStream(
        self: *const RegexSet,
        state: *types.StreamState,
        out: []types.SetMatch,
    ) usize {
        if (self.kind != .thompson_nfa or out.len == 0) return 0;

        const mn = self.multi_nfa orelse return 0;

        if (!mn.has_anchors) return 0;

        var visited: [types.MAX_NFA_STATES / 64]u64 = @splat(0);
        var stack: [types.MAX_NFA_STATES]u32 = undefined;
        var sp: usize = 0;

        if (!state.started and state.offset == 0) {
            if (mn.start != types.NO_STATE and mn.start < mn.states.len) {
                stack[sp] = mn.start;
                sp += 1;
                visited[mn.start >> 6] |= @as(u64, 1) << @intCast(mn.start & 63);
            }
        } else {
            for (state.curr_states[0..state.curr_len]) |s| {
                if (s < mn.states.len) {
                    const w = s >> 6;
                    const bit = @as(u64, 1) << @intCast(s & 63);

                    if ((visited[w] & bit) == 0) {
                        visited[w] |= bit;
                        stack[sp] = s;
                        sp += 1;
                    }
                }
            }
        }

        const at_start = state.offset == 0;
        const prev_b = state.prev_byte;
        var emitted_mask: u64 = 0;
        var written: usize = 0;

        while (sp > 0) {
            sp -= 1;
            const s = stack[sp];
            const st = mn.states[s];

            switch (st.op) {
                .split => |spl| {
                    inline for (.{ spl.a, spl.b }) |nxt| {
                        if (nxt != types.NO_STATE and nxt < mn.states.len) {
                            const w = nxt >> 6;
                            const bit = @as(u64, 1) << @intCast(nxt & 63);

                            if ((visited[w] & bit) == 0 and sp < stack.len) {
                                visited[w] |= bit;
                                stack[sp] = nxt;
                                sp += 1;
                            }
                        }
                    }
                },
                .anchor => |ak| {
                    const ok = switch (ak) {
                        .start_text => at_start,
                        .end_text => true,
                        .start_line => at_start or (prev_b != null and prev_b.? == '\n'),
                        .end_line => true,
                        .word_boundary => (prev_b != null and types.isWordByte(prev_b.?)),
                        .not_word_boundary => (prev_b == null or !types.isWordByte(prev_b.?)),
                    };

                    if (ok and st.next != types.NO_STATE and st.next < mn.states.len) {
                        const nxt = st.next;
                        const w = nxt >> 6;
                        const bit = @as(u64, 1) << @intCast(nxt & 63);

                        if ((visited[w] & bit) == 0 and sp < stack.len) {
                            visited[w] |= bit;
                            stack[sp] = nxt;
                            sp += 1;
                        }
                    }
                },
                .match_state => |pat_id| {
                    if (pat_id < 64) {
                        const pbit = @as(u64, 1) << @intCast(pat_id);

                        if ((emitted_mask & pbit) == 0 and written < out.len) {
                            emitted_mask |= pbit;
                            out[written] = .{ .pattern_id = pat_id, .end = state.offset };
                            written += 1;
                        }
                    } else if (written < out.len) {
                        out[written] = .{ .pattern_id = pat_id, .end = state.offset };
                        written += 1;
                    }
                },
                .byte, .class => {},
            }
        }

        return written;
    }
};

fn scanTeddyStream(
    td: *const teddy.Teddy8,
    state: *types.StreamState,
    chunk: []const u8,
    out: []types.SetMatch,
) usize {
    if (chunk.len == 0) return 0;

    const tail_buf = std.mem.asBytes(&state.bank_masks);
    const tail_len = @min(state.curr_len, 63);
    var written: usize = 0;

    if (tail_len > 0) {
        var t: usize = 0;

        while (t < tail_len) : (t += 1) {
            const rem_tail = tail_len - t;

            for (td.pieces, 0..) |piece, pat_id| {
                const plen = piece.bytes.len;

                if (plen > rem_tail and plen <= rem_tail + chunk.len) {
                    const tail_part = tail_buf[t..tail_len];
                    const chunk_need = plen - rem_tail;
                    const chunk_part = chunk[0..chunk_need];

                    const ok = if (!piece.case_insensitive)
                        bytes_mod.Bytes(false).eql(tail_part, piece.bytes[0..rem_tail]) and
                            bytes_mod.Bytes(false).eql(chunk_part, piece.bytes[rem_tail..plen])

                    else
                        teddy.eqlIgnoreAsciiCase(tail_part, piece.bytes[0..rem_tail]) and
                            teddy.eqlIgnoreAsciiCase(chunk_part, piece.bytes[rem_tail..plen]);

                    if (ok and written < out.len) {
                        out[written] = .{
                            .pattern_id = @intCast(pat_id),
                            .end = state.offset + chunk_need,
                        };

                        written += 1;
                    }
                }
            }
        }
    }

    if (written < out.len) {
        const chunk_hits = td.scanExactBlock(chunk, out[written..]);

        for (out[written .. written + chunk_hits]) |*m| {
            m.end += state.offset;
        }

        written += chunk_hits;
    }

    const keep_cap = if (td.max_piece_len > 1) @min(td.max_piece_len - 1, 63) else 0;
    const total_avail = tail_len + chunk.len;
    const keep = @min(keep_cap, total_avail);

    if (keep > 0) {
        if (chunk.len >= keep) {
            @memcpy(tail_buf[0..keep], chunk[chunk.len - keep .. chunk.len]);
        } else {
            const from_tail = keep - chunk.len;

            std.mem.copyForwards(u8, tail_buf[0..from_tail], tail_buf[tail_len - from_tail .. tail_len]);
            @memcpy(tail_buf[from_tail..keep], chunk);
        }
    }

    state.curr_len = keep;
    state.offset += chunk.len;
    state.started = true;

    return written;
}
