const std = @import("std");
const types = @import("types.zig");
const MAX_REPETITION_BUDGET: u64 = 1000;

const AtomResult = union(enum) {
    node: u32,
    flag_directive,
};

const Parser = struct {
    allocator: std.mem.Allocator,
    pattern: []const u8,
    pos: usize,
    flags: types.Flags,
    has_anchors: bool,
    repetition_budget: u64,
    nodes: std.ArrayList(types.AstNode),
    children: std.ArrayList(u32),
    fn addNode(self: *Parser, node: types.AstNode) types.Error!u32 {
        const idx: u32 = @intCast(self.nodes.items.len);

        try self.nodes.append(self.allocator, node);

        return idx;
    }
    fn emitLiteralByte(self: *Parser, b: u8) types.Error!u32 {
        if (self.flags.case_insensitive and isAsciiAlpha(b)) {
            return self.addNode(.{ .class = types.CharClass.fromByte(b, true) });
        }

        return self.addNode(.{ .byte = b });
    }
    fn parseAlternation(self: *Parser) types.Error!u32 {
        var branches: std.ArrayList(u32) = .empty;

        defer branches.deinit(self.allocator);

        const first = try self.parseConcat();

        try branches.append(self.allocator, first);

        while (self.pos < self.pattern.len and self.pattern[self.pos] == '|') {
            self.pos += 1;
            const branch = try self.parseConcat();

            try branches.append(self.allocator, branch);
        }

        if (branches.items.len == 1) {
            return branches.items[0];
        }

        const start: u32 = @intCast(self.children.items.len);

        try self.children.appendSlice(self.allocator, branches.items);

        return self.addNode(.{ .alt = .{
            .start = start,
            .len = @intCast(branches.items.len),
        } });
    }
    fn parseConcat(self: *Parser) types.Error!u32 {
        var items: std.ArrayList(u32) = .empty;

        defer items.deinit(self.allocator);

        while (self.pos < self.pattern.len) {
            const c = self.pattern[self.pos];

            if (c == '|' or c == ')') break;

            // Handle \Q...\E literal quoting directly so quantifiers after \E attach to the last byte.
            if (c == '\\' and self.pos + 1 < self.pattern.len and self.pattern[self.pos + 1] == 'Q') {
                self.pos += 2;

                var last_node: ?u32 = null;

                while (self.pos < self.pattern.len) {
                    if (self.pattern[self.pos] == '\\' and self.pos + 1 < self.pattern.len and self.pattern[self.pos + 1] == 'E') {
                        self.pos += 2;

                        break;
                    }

                    const lit = try self.emitLiteralByte(self.pattern[self.pos]);

                    self.pos += 1;

                    if (last_node) |prev| {
                        try items.append(self.allocator, prev);
                    }

                    last_node = lit;
                }

                if (last_node) |ln| {
                    const quantified = try self.maybeParseQuantifier(ln);

                    try items.append(self.allocator, quantified);
                } else if (self.pos < self.pattern.len and isQuantifierStart(self.pattern[self.pos])) {
                    return error.InvalidQuantifier;
                }

                continue;
            }

            const atom = try self.parseAtom();

            switch (atom) {
                .flag_directive => {
                    if (self.pos < self.pattern.len and isQuantifierStart(self.pattern[self.pos])) {
                        return error.InvalidQuantifier;
                    }
                },
                .node => |node_id| {
                    const quantified = try self.maybeParseQuantifier(node_id);

                    try items.append(self.allocator, quantified);
                },
            }
        }

        if (items.items.len == 0) {
            return self.addNode(.empty);
        }

        if (items.items.len == 1) {
            return items.items[0];
        }

        const start: u32 = @intCast(self.children.items.len);

        try self.children.appendSlice(self.allocator, items.items);

        return self.addNode(.{ .concat = .{
            .start = start,
            .len = @intCast(items.items.len),
        } });
    }

    fn parseAtom(self: *Parser) types.Error!AtomResult {
        const c = self.pattern[self.pos];

        switch (c) {
            '*', '+', '?', '{' => return error.InvalidQuantifier,
            '.' => {
                self.pos += 1;

                return .{ .node = try self.addNode(.{ .class = types.CharClass.dot(self.flags.dot_all) }) };
            },
            '^' => {
                self.pos += 1;
                self.has_anchors = true;

                const kind: types.AnchorKind = if (self.flags.multiline) .start_line else .start_text;

                return .{ .node = try self.addNode(.{ .anchor = kind }) };
            },
            '$' => {
                self.pos += 1;
                self.has_anchors = true;

                const kind: types.AnchorKind = if (self.flags.multiline) .end_line else .end_text;

                return .{ .node = try self.addNode(.{ .anchor = kind }) };
            },
            '[' => return .{ .node = try self.parseCharClass() },
            '(' => return self.parseGroup(),
            '\\' => return .{ .node = try self.parseEscapeAtom() },
            else => {
                self.pos += 1;

                return .{ .node = try self.emitLiteralByte(c) };
            },
        }
    }

    fn parseGroup(self: *Parser) types.Error!AtomResult {
        self.pos += 1; // skip '('

        if (self.pos >= self.pattern.len) return error.UnclosedGroup;

        if (self.pattern[self.pos] == '?') {
            self.pos += 1;

            if (self.pos >= self.pattern.len) return error.UnclosedGroup;

            if (self.pattern[self.pos] == ':') {
                self.pos += 1;
                const saved = self.flags;
                defer self.flags = saved;

                const inner = try self.parseAlternation();

                if (self.pos >= self.pattern.len or self.pattern[self.pos] != ')') {
                    return error.UnclosedGroup;
                }

                self.pos += 1;

                return .{ .node = inner };
            }

            // Parse inline flags: (?ims-ims) or (?ims-ims:...)
            var next_flags = self.flags;
            var setting = true;
            var saw_flag = false;
            var saw_dash = false;

            while (self.pos < self.pattern.len) {
                const fc = self.pattern[self.pos];

                if (fc == ')' or fc == ':') break;

                switch (fc) {
                    'i' => {
                        next_flags.case_insensitive = setting;
                        saw_flag = true;
                    },
                    'm' => {
                        next_flags.multiline = setting;
                        saw_flag = true;
                    },
                    's' => {
                        next_flags.dot_all = setting;
                        saw_flag = true;
                    },
                    '-' => {
                        if (saw_dash) return error.SyntaxError;

                        saw_dash = true;
                        setting = false;
                    },
                    else => return error.SyntaxError,
                }

                self.pos += 1;
            }

            if (self.pos >= self.pattern.len) return error.UnclosedGroup;
            if (!saw_flag) return error.SyntaxError;

            if (self.pattern[self.pos] == ')') {
                self.pos += 1;
                self.flags = next_flags;

                return .flag_directive;
            }

            if (self.pattern[self.pos] == ':') {
                self.pos += 1;
                const saved = self.flags;
                self.flags = next_flags;
                defer self.flags = saved;

                const inner = try self.parseAlternation();

                if (self.pos >= self.pattern.len or self.pattern[self.pos] != ')') {
                    return error.UnclosedGroup;
                }

                self.pos += 1;

                return .{ .node = inner };
            }

            return error.SyntaxError;
        }

        const saved = self.flags;
        defer self.flags = saved;

        const inner = try self.parseAlternation();

        if (self.pos >= self.pattern.len or self.pattern[self.pos] != ')') {
            return error.UnclosedGroup;
        }

        self.pos += 1;

        return .{ .node = inner };
    }
    fn parseEscapeAtom(self: *Parser) types.Error!u32 {
        self.pos += 1; // skip '\'

        if (self.pos >= self.pattern.len) return error.InvalidEscape;

        const c = self.pattern[self.pos];

        self.pos += 1;

        switch (c) {
            'n' => return self.addNode(.{ .byte = '\n' }),
            'r' => return self.addNode(.{ .byte = '\r' }),
            't' => return self.addNode(.{ .byte = '\t' }),
            'f' => return self.addNode(.{ .byte = 0x0c }),
            'v' => return self.addNode(.{ .byte = 0x0b }),
            'a' => return self.addNode(.{ .byte = 0x07 }),
            'e' => return self.addNode(.{ .byte = 0x1b }),
            '0' => return self.addNode(.{ .byte = 0 }),
            'd' => return self.addNode(.{ .class = types.CharClass.digit() }),
            'D' => {
                var cls = types.CharClass.digit();

                cls.invert();

                return self.addNode(.{ .class = cls });
            },
            'w' => return self.addNode(.{ .class = types.CharClass.word() }),
            'W' => {
                var cls = types.CharClass.word();

                cls.invert();

                return self.addNode(.{ .class = cls });
            },
            's' => return self.addNode(.{ .class = types.CharClass.space() }),
            'S' => {
                var cls = types.CharClass.space();

                cls.invert();

                return self.addNode(.{ .class = cls });
            },
            'x' => {
                const b = try self.parseHexByte();

                return self.emitLiteralByte(b);
            },
            'A' => {
                self.has_anchors = true;

                return self.addNode(.{ .anchor = .start_text });
            },
            'z' => {
                self.has_anchors = true;

                return self.addNode(.{ .anchor = .end_text });
            },
            'b' => {
                self.has_anchors = true;

                return self.addNode(.{ .anchor = .word_boundary });
            },
            'B' => {
                self.has_anchors = true;

                return self.addNode(.{ .anchor = .not_word_boundary });
            },
            else => {
                if (isAsciiAlnum(c)) return error.InvalidEscape;

                return self.emitLiteralByte(c);
            },
        }
    }
    fn parseHexByte(self: *Parser) types.Error!u8 {
        if (self.pos + 2 > self.pattern.len) return error.InvalidEscape;

        const hi = hexVal(self.pattern[self.pos]) orelse return error.InvalidEscape;
        const lo = hexVal(self.pattern[self.pos + 1]) orelse return error.InvalidEscape;

        self.pos += 2;

        return (hi << 4) | lo;
    }

    const ClassItem = union(enum) {
        byte: u8,
        class: types.CharClass,
    };
    fn parseClassItem(self: *Parser) types.Error!ClassItem {
        const c = self.pattern[self.pos];

        if (c != '\\') {
            self.pos += 1;

            return .{ .byte = c };
        }

        self.pos += 1;

        if (self.pos >= self.pattern.len) return error.InvalidEscape;

        const esc = self.pattern[self.pos];

        self.pos += 1;

        switch (esc) {
            'n' => return .{ .byte = '\n' },
            'r' => return .{ .byte = '\r' },
            't' => return .{ .byte = '\t' },
            'f' => return .{ .byte = 0x0c },
            'v' => return .{ .byte = 0x0b },
            'a' => return .{ .byte = 0x07 },
            'e' => return .{ .byte = 0x1b },
            '0' => return .{ .byte = 0 },
            'b' => return .{ .byte = 0x08 },
            'x' => return .{ .byte = try self.parseHexByte() },
            'd' => return .{ .class = types.CharClass.digit() },
            'D' => {
                var cls = types.CharClass.digit();

                cls.invert();

                return .{ .class = cls };
            },
            'w' => return .{ .class = types.CharClass.word() },
            'W' => {
                var cls = types.CharClass.word();

                cls.invert();

                return .{ .class = cls };
            },
            's' => return .{ .class = types.CharClass.space() },
            'S' => {
                var cls = types.CharClass.space();

                cls.invert();

                return .{ .class = cls };
            },
            else => {
                if (isAsciiAlnum(esc)) return error.InvalidEscape;

                return .{ .byte = esc };
            },
        }
    }
    fn parseCharClass(self: *Parser) types.Error!u32 {
        self.pos += 1; // skip '['

        if (self.pos >= self.pattern.len) return error.UnclosedClass;

        var negated = false;

        if (self.pattern[self.pos] == '^') {
            negated = true;
            self.pos += 1;
        }

        var cls = types.CharClass.empty();
        var first = true;
        var closed = false;

        while (self.pos < self.pattern.len) {
            if (!first and self.pattern[self.pos] == ']') {
                self.pos += 1;
                closed = true;

                break;
            }

            first = false;

            const item = try self.parseClassItem();

            switch (item) {
                .class => |sub| cls.orWith(sub),
                .byte => |start_b| {
                    if (self.pos + 1 < self.pattern.len and
                        self.pattern[self.pos] == '-' and
                        self.pattern[self.pos + 1] != ']')
                    {
                        self.pos += 1; // consume '-'
                        const end_item = try self.parseClassItem();

                        switch (end_item) {
                            .class => return error.SyntaxError,
                            .byte => |end_b| {
                                if (start_b > end_b) return error.SyntaxError;

                                cls.setRange(start_b, end_b);
                            },
                        }
                    } else {
                        cls.setByte(start_b);
                    }
                },
            }
        }

        if (!closed) return error.UnclosedClass;

        if (self.flags.case_insensitive) {
            cls.setAsciiCaseFold();
        }

        if (negated) {
            cls.invert();
        }

        return self.addNode(.{ .class = cls });
    }
    fn maybeParseQuantifier(self: *Parser, child: u32) types.Error!u32 {
        if (self.pos >= self.pattern.len) return child;

        const c = self.pattern[self.pos];

        if (!isQuantifierStart(c)) return child;

        if (self.nodes.items[child] == .anchor) {
            return error.InvalidQuantifier;
        }

        var min: u32 = 0;
        var max: u32 = types.UNBOUNDED;

        switch (c) {
            '*' => {
                self.pos += 1;
                min = 0;
                max = types.UNBOUNDED;
            },
            '+' => {
                self.pos += 1;
                min = 1;
                max = types.UNBOUNDED;
            },
            '?' => {
                self.pos += 1;
                min = 0;
                max = 1;
            },
            '{' => {
                self.pos += 1;
                min = try self.parseRepeatNumber();

                if (self.pos >= self.pattern.len) return error.InvalidQuantifier;

                if (self.pattern[self.pos] == '}') {
                    self.pos += 1;
                    max = min;
                } else if (self.pattern[self.pos] == ',') {
                    self.pos += 1;

                    if (self.pos >= self.pattern.len) return error.InvalidQuantifier;

                    if (self.pattern[self.pos] == '}') {
                        self.pos += 1;
                        max = types.UNBOUNDED;
                    } else {
                        max = try self.parseRepeatNumber();

                        if (self.pos >= self.pattern.len or self.pattern[self.pos] != '}') {
                            return error.InvalidQuantifier;
                        }

                        self.pos += 1;

                        if (max < min) return error.InvalidQuantifier;
                    }
                } else {
                    return error.InvalidQuantifier;
                }
            },
            else => unreachable,
        }

        const cost: u64 = if (max == types.UNBOUNDED) min else max;

        self.repetition_budget += cost;

        if (self.repetition_budget > MAX_REPETITION_BUDGET) {
            return error.PatternTooLarge;
        }

        var greedy = true;

        if (self.pos < self.pattern.len and self.pattern[self.pos] == '?') {
            greedy = false;
            self.pos += 1;
        }

        if (self.pos < self.pattern.len and isQuantifierStart(self.pattern[self.pos])) {
            return error.InvalidQuantifier;
        }

        return self.addNode(.{ .repeat = .{
            .child = child,
            .min = min,
            .max = max,
            .greedy = greedy,
        } });
    }

    fn parseRepeatNumber(self: *Parser) types.Error!u32 {
        if (self.pos >= self.pattern.len or !isAsciiDigit(self.pattern[self.pos])) {
            return error.InvalidQuantifier;
        }

        var val: u64 = 0;

        while (self.pos < self.pattern.len and isAsciiDigit(self.pattern[self.pos])) {
            val = val * 10 + (self.pattern[self.pos] - '0');

            if (val > MAX_REPETITION_BUDGET) return error.PatternTooLarge;

            self.pos += 1;
        }

        return @intCast(val);
    }
};

pub fn parse(allocator: std.mem.Allocator, pattern: []const u8, flags: types.Flags) types.Error!types.ParsedAst {
    var parser = Parser{
        .allocator = allocator,
        .pattern = pattern,
        .pos = 0,
        .flags = flags,
        .has_anchors = false,
        .repetition_budget = 0,
        .nodes = .empty,
        .children = .empty,
    };

    errdefer {
        parser.nodes.deinit(allocator);
        parser.children.deinit(allocator);
    }

    const root = try parser.parseAlternation();

    if (parser.pos != pattern.len) {
        return error.SyntaxError;
    }

    return .{
        .nodes = try parser.nodes.toOwnedSlice(allocator),
        .children = try parser.children.toOwnedSlice(allocator),
        .root = root,
        .flags = flags,
        .has_anchors = parser.has_anchors,
        .allocator = allocator,
    };
}

const AtomChar = struct {
    byte: u8,
    is_alpha: bool,
    is_ci_pair: bool,
};

fn nodeAsAtomChar(node: types.AstNode) ?AtomChar {
    switch (node) {
        .byte => |b| return .{
            .byte = b,
            .is_alpha = isAsciiAlpha(b),
            .is_ci_pair = false,
        },
        .class => |cls| {
            if (cls.singleByte()) |b| {
                return .{
                    .byte = b,
                    .is_alpha = isAsciiAlpha(b),
                    .is_ci_pair = false,
                };
            }

            if (cls.singleCaseFoldPair()) |lower_b| {
                return .{
                    .byte = lower_b,
                    .is_alpha = true,
                    .is_ci_pair = true,
                };
            }

            return null;
        },
        else => return null,
    }
}

fn buildLiteralPiece(allocator: std.mem.Allocator, atoms: []const AtomChar) types.Error!?types.LiteralPiece {
    if (atoms.len == 0) return null;

    var has_ci_pair = false;
    var has_cs_alpha = false;

    for (atoms) |a| {
        if (a.is_ci_pair) has_ci_pair = true;
        if (a.is_alpha and !a.is_ci_pair) has_cs_alpha = true;
    }

    // Cannot combine case-sensitive ASCII letters and case-insensitive pairs in one LiteralPiece.
    if (has_ci_pair and has_cs_alpha) return null;

    const buf = try allocator.alloc(u8, atoms.len);

    for (atoms, 0..) |a, i| {
        buf[i] = a.byte;
    }

    return .{
        .bytes = buf,
        .case_insensitive = has_ci_pair,
    };
}

fn collectExactAtoms(
    allocator: std.mem.Allocator,
    ast: *const types.ParsedAst,
    node_id: u32,
    out: *std.ArrayList(AtomChar),
) types.Error!bool {
    const node = ast.nodes[node_id];

    switch (node) {
        .empty => return true,
        .byte, .class => {
            const ac = nodeAsAtomChar(node) orelse return false;

            try out.append(allocator, ac);

            return true;
        },
        .concat => |cat| {
            const slice = ast.children[cat.start .. cat.start + cat.len];

            for (slice) |cid| {
                if (!try collectExactAtoms(allocator, ast, cid, out)) return false;
            }

            return true;
        },
        .repeat => |rep| {
            if (rep.min != rep.max or rep.min > 64) return false;
            if (rep.min == 0) return true;

            var sub: std.ArrayList(AtomChar) = .empty;

            defer sub.deinit(allocator);

            if (!try collectExactAtoms(allocator, ast, rep.child, &sub)) return false;
            if (sub.items.len * rep.min > 256) return false;

            for (0..rep.min) |_| {
                try out.appendSlice(allocator, sub.items);
            }

            return true;
        },
        .anchor, .alt => return false,
    }
}

fn extractExactLiteral(allocator: std.mem.Allocator, ast: *const types.ParsedAst, node_id: u32) types.Error!?types.LiteralPiece {
    var atoms: std.ArrayList(AtomChar) = .empty;

    defer atoms.deinit(allocator);

    if (!try collectExactAtoms(allocator, ast, node_id, &atoms)) return null;

    return buildLiteralPiece(allocator, atoms.items);
}

fn collectPrefixAtoms(
    allocator: std.mem.Allocator,
    ast: *const types.ParsedAst,
    node_id: u32,
    out: *std.ArrayList(AtomChar),
) types.Error!bool {
    const node = ast.nodes[node_id];

    switch (node) {
        .empty => return true,
        .byte, .class => {
            const ac = nodeAsAtomChar(node) orelse return false;

            try out.append(allocator, ac);

            return true;
        },
        .concat => |cat| {
            const slice = ast.children[cat.start .. cat.start + cat.len];

            for (slice) |cid| {
                if (!try collectPrefixAtoms(allocator, ast, cid, out)) return false;
            }

            return true;
        },
        .repeat => |rep| {
            if (rep.min == 0) return false;

            if (rep.min == rep.max and rep.min <= 64) {
                var sub: std.ArrayList(AtomChar) = .empty;

                defer sub.deinit(allocator);

                if (try collectExactAtoms(allocator, ast, rep.child, &sub)) {
                    if (sub.items.len * rep.min <= 256) {
                        for (0..rep.min) |_| {
                            try out.appendSlice(allocator, sub.items);
                        }

                        return true;
                    }
                }
            }

            // Required prefix from bounded/unbounded min repetitions (e.g. a+ -> "a").
            var sub: std.ArrayList(AtomChar) = .empty;

            defer sub.deinit(allocator);

            if (try collectExactAtoms(allocator, ast, rep.child, &sub)) {
                if (sub.items.len > 0 and sub.items.len * @min(rep.min, 64) <= 256) {
                    for (0..@min(rep.min, 64)) |_| {
                        try out.appendSlice(allocator, sub.items);
                    }
                }
            }

            return false;
        },
        .anchor, .alt => return false,
    }
}

fn longestUniformPrefix(atoms: []const AtomChar) []const AtomChar {
    if (atoms.len == 0) return atoms;

    var seen_ci = false;
    var seen_cs_alpha = false;
    var end: usize = 0;

    while (end < atoms.len) : (end += 1) {
        const a = atoms[end];

        if (a.is_ci_pair) {
            if (seen_cs_alpha) break;

            seen_ci = true;
        } else if (a.is_alpha) {
            if (seen_ci) break;

            seen_cs_alpha = true;
        }
    }

    return atoms[0..end];
}

fn extractLiteralPrefix(allocator: std.mem.Allocator, ast: *const types.ParsedAst, node_id: u32) types.Error!?types.LiteralPiece {
    var atoms: std.ArrayList(AtomChar) = .empty;

    defer atoms.deinit(allocator);

    _ = try collectPrefixAtoms(allocator, ast, node_id, &atoms);

    const uniform = longestUniformPrefix(atoms.items);

    return buildLiteralPiece(allocator, uniform);
}

fn tryExtractMultiPrefix(
    allocator: std.mem.Allocator,
    ast: *const types.ParsedAst,
    alt_node_id: u32,
    allow_all_exact: bool,
) types.Error!?types.PrefilterHint {
    const node = ast.nodes[alt_node_id];

    const alt = switch (node) {
        .alt => |a| a,
        else => return null,
    };

    const branch_ids = ast.children[alt.start .. alt.start + alt.len];

    if (branch_ids.len == 0) return null;

    var items: std.ArrayList(types.LiteralPiece) = .empty;

    errdefer {
        for (items.items) |it| allocator.free(it.bytes);

        items.deinit(allocator);
    }

    var all_exact = allow_all_exact;

    for (branch_ids) |bid| {
        if (all_exact) {
            if (try extractExactLiteral(allocator, ast, bid)) |exact_piece| {
                try items.append(allocator, exact_piece);

                continue;
            }

            all_exact = false;
        }

        const prefix_piece = (try extractLiteralPrefix(allocator, ast, bid)) orelse {
            for (items.items) |it| allocator.free(it.bytes);

            items.deinit(allocator);

            return null;
        };

        try items.append(allocator, prefix_piece);
    }

    return .{ .multi_prefix = .{
        .items = try items.toOwnedSlice(allocator),
        .all_exact = all_exact,
    } };
}

fn firstNonEmptyChild(ast: *const types.ParsedAst, cat_node_id: u32) ?struct { node_id: u32, has_trailing: bool } {
    const cat = switch (ast.nodes[cat_node_id]) {
        .concat => |c| c,
        else => return null,
    };

    const kids = ast.children[cat.start .. cat.start + cat.len];
    var idx: usize = 0;

    while (idx < kids.len) : (idx += 1) {
        if (ast.nodes[kids[idx]] != .empty) break;
    }

    if (idx >= kids.len) return null;

    var has_trailing = false;
    var j = idx + 1;

    while (j < kids.len) : (j += 1) {
        if (ast.nodes[kids[j]] != .empty) {
            has_trailing = true;

            break;
        }
    }

    return .{ .node_id = kids[idx], .has_trailing = has_trailing };
}

const LenBounds = struct {
    min: usize,
    max: usize, // types.UNBOUNDED means unbounded
};

fn addBounds(a: usize, b: usize) usize {
    if (a >= types.UNBOUNDED or b >= types.UNBOUNDED) return types.UNBOUNDED;

    const sum = a +| b;

    return if (sum >= types.UNBOUNDED) types.UNBOUNDED else sum;
}

fn mulBounds(len: usize, mult: u32) usize {
    if (mult == 0 or len == 0) return 0;
    if (mult == types.UNBOUNDED or len >= types.UNBOUNDED) return types.UNBOUNDED;

    const prod = @as(u64, len) * @as(u64, mult);

    return if (prod >= types.UNBOUNDED) types.UNBOUNDED else @intCast(prod);
}

fn nodeLenBounds(ast: *const types.ParsedAst, node_id: u32) LenBounds {
    switch (ast.nodes[node_id]) {
        .empty, .anchor => return .{ .min = 0, .max = 0 },
        .byte, .class => return .{ .min = 1, .max = 1 },
        .concat => |cat| {
            var min_sum: usize = 0;
            var max_sum: usize = 0;

            for (ast.children[cat.start .. cat.start + cat.len]) |cid| {
                const b = nodeLenBounds(ast, cid);

                min_sum = addBounds(min_sum, b.min);
                max_sum = addBounds(max_sum, b.max);
            }

            return .{ .min = min_sum, .max = max_sum };
        },
        .alt => |alt| {
            const kids = ast.children[alt.start .. alt.start + alt.len];

            if (kids.len == 0) return .{ .min = 0, .max = 0 };

            var min_v: usize = std.math.maxInt(usize);
            var max_v: usize = 0;

            for (kids) |cid| {
                const b = nodeLenBounds(ast, cid);
                min_v = @min(min_v, b.min);
                max_v = @max(max_v, b.max);
            }

            return .{ .min = min_v, .max = max_v };
        },
        .repeat => |rep| {
            const b = nodeLenBounds(ast, rep.child);

            return .{
                .min = mulBounds(b.min, rep.min),
                .max = mulBounds(b.max, rep.max),
            };
        },
    }
}

fn flattenConcat(
    allocator: std.mem.Allocator,
    ast: *const types.ParsedAst,
    node_id: u32,
    out: *std.ArrayList(u32),
) types.Error!void {
    switch (ast.nodes[node_id]) {
        .empty => {},
        .concat => |cat| {
            for (ast.children[cat.start .. cat.start + cat.len]) |cid| {
                try flattenConcat(allocator, ast, cid, out);
            }
        },
        else => try out.append(allocator, node_id),
    }
}

fn byteRarityScore(b: u8) u32 {
    if (b >= 'a' and b <= 'z') return 1;
    if (b >= 'A' and b <= 'Z') return 2;
    if (b >= '0' and b <= '9') return 3;

    return switch (b) {
        '@', '$', '#', '%', '&', '*', '!', '?', '=', '+', '~', '^', '\\', '|', '<', '>' => 10,
        ' ', '\t', '\n', '\r' => 2,
        else => 6,
    };
}

fn runRarityScore(atoms: []const AtomChar, case_insensitive: bool) u32 {
    var score: u32 = 0;

    for (atoms) |a| {
        if (case_insensitive and a.is_alpha) {
            score += 1;
        } else {
            score += byteRarityScore(a.byte);
        }
    }

    return score;
}

fn tryExtractInnerLiteral(allocator: std.mem.Allocator, ast: *const types.ParsedAst) types.Error!?types.PrefilterHint {
    if (ast.nodes[ast.root] != .concat) return null;

    var flat: std.ArrayList(u32) = .empty;

    defer flat.deinit(allocator);

    try flattenConcat(allocator, ast, ast.root, &flat);

    const BestCandidate = struct {
        len: usize,
        rarity: u32,
        min_prefix: usize,
        max_prefix: usize,
        case_insensitive: bool,
        atoms_start: usize,
        atoms_len: usize,
    };

    var all_atoms: std.ArrayList(AtomChar) = .empty;

    defer all_atoms.deinit(allocator);

    var best: ?BestCandidate = null;
    var prefix_min: usize = 0;
    var prefix_max: usize = 0;
    var i: usize = 0;

    while (i < flat.items.len) {
        const nid = flat.items[i];

        if (nodeAsAtomChar(ast.nodes[nid])) |_| {
            const run_min = prefix_min;
            const run_max = prefix_max;
            const run_atoms_start = all_atoms.items.len;
            var seen_ci = false;
            var seen_cs_alpha = false;

            while (i < flat.items.len) {
                const ac = nodeAsAtomChar(ast.nodes[flat.items[i]]) orelse break;

                if (ac.is_ci_pair and seen_cs_alpha) break;
                if (ac.is_alpha and !ac.is_ci_pair and seen_ci) break;
                if (ac.is_ci_pair) seen_ci = true;
                if (ac.is_alpha and !ac.is_ci_pair) seen_cs_alpha = true;
                try all_atoms.append(allocator, ac);

                prefix_min = addBounds(prefix_min, 1);
                prefix_max = addBounds(prefix_max, 1);
                i += 1;
            }

            const run_atoms = all_atoms.items[run_atoms_start..];
            const ci = seen_ci and !seen_cs_alpha;
            const rarity = runRarityScore(run_atoms, ci);

            const is_better = if (best) |b| blk: {
                if (run_atoms.len != b.len) break :blk run_atoms.len > b.len;
                if (rarity != b.rarity) break :blk rarity > b.rarity;

                break :blk ci == false and b.case_insensitive == true;
            } else true;

            if (is_better and run_atoms.len > 0) {
                best = .{
                    .len = run_atoms.len,
                    .rarity = rarity,
                    .min_prefix = run_min,
                    .max_prefix = run_max,
                    .case_insensitive = ci,
                    .atoms_start = run_atoms_start,
                    .atoms_len = run_atoms.len,
                };
            }
        } else {
            const b = nodeLenBounds(ast, nid);
            prefix_min = addBounds(prefix_min, b.min);
            prefix_max = addBounds(prefix_max, b.max);
            i += 1;
        }
    }

    const winner = best orelse return null;
    const slice = all_atoms.items[winner.atoms_start .. winner.atoms_start + winner.atoms_len];
    const buf = try allocator.alloc(u8, slice.len);

    for (slice, 0..) |a, idx| {
        buf[idx] = a.byte;
    }

    return .{ .inner_literal = .{
        .bytes = buf,
        .case_insensitive = winner.case_insensitive,
        .min_prefix = winner.min_prefix,
        .max_prefix = winner.max_prefix,
    } };
}

const LeadingClassResult = struct {
    class: types.CharClass,
    nullable: bool,
};

fn computeLeadingClass(ast: *const types.ParsedAst, node_id: u32) LeadingClassResult {
    switch (ast.nodes[node_id]) {
        .empty, .anchor => return .{ .class = types.CharClass.empty(), .nullable = true },
        .byte => |b| return .{ .class = types.CharClass.fromByte(b, false), .nullable = false },
        .class => |c| return .{ .class = c, .nullable = false },
        .concat => |cat| {
            var acc = types.CharClass.empty();

            for (ast.children[cat.start .. cat.start + cat.len]) |cid| {
                const sub = computeLeadingClass(ast, cid);

                acc.orWith(sub.class);

                if (!sub.nullable) {
                    return .{ .class = acc, .nullable = false };
                }
            }

            return .{ .class = acc, .nullable = true };
        },
        .alt => |alt| {
            var acc = types.CharClass.empty();
            var any_nullable = false;

            for (ast.children[alt.start .. alt.start + alt.len]) |cid| {
                const sub = computeLeadingClass(ast, cid);

                acc.orWith(sub.class);

                if (sub.nullable) any_nullable = true;
            }

            return .{ .class = acc, .nullable = any_nullable };
        },
        .repeat => |rep| {
            if (rep.max == 0) return .{ .class = types.CharClass.empty(), .nullable = true };

            const sub = computeLeadingClass(ast, rep.child);

            return .{
                .class = sub.class,
                .nullable = (rep.min == 0) or sub.nullable,
            };
        },
    }
}

pub fn extractHint(allocator: std.mem.Allocator, ast: *const types.ParsedAst) types.Error!types.PrefilterHint {
    // 1. Pure literal concatenation.
    if (try extractExactLiteral(allocator, ast, ast.root)) |exact| {
        return .{ .exact_literal = exact };
    }

    // 2. Top-level alternation (or leading alternation in top-level concat) with all non-empty literal prefixes.
    if (ast.nodes[ast.root] == .alt) {
        if (try tryExtractMultiPrefix(allocator, ast, ast.root, true)) |mp| {
            return mp;
        }
    } else if (ast.nodes[ast.root] == .concat) {
        if (firstNonEmptyChild(ast, ast.root)) |first| {
            if (ast.nodes[first.node_id] == .alt) {
                if (try tryExtractMultiPrefix(allocator, ast, first.node_id, !first.has_trailing)) |mp| {
                    return mp;
                }
            }
        }
    }

    // 3. Leading literal prefix.
    if (try extractLiteralPrefix(allocator, ast, ast.root)) |prefix| {
        return .{ .prefix_literal = prefix };
    }

    // 4. Inner required literal in top-level concat.
    if (try tryExtractInnerLiteral(allocator, ast)) |inner| {
        return inner;
    }

    // 5. Nullable-free leading CharClass with count < 128.
    const lead = computeLeadingClass(ast, ast.root);

    if (!lead.nullable and !lead.class.isEmpty() and lead.class.count() < 128) {
        return .{ .start_class = lead.class };
    }

    // 6. Fallback.
    return .none;
}

inline fn isAsciiAlpha(b: u8) bool {
    return (b >= 'a' and b <= 'z') or (b >= 'A' and b <= 'Z');
}

inline fn isAsciiDigit(b: u8) bool {
    return b >= '0' and b <= '9';
}

inline fn isAsciiAlnum(b: u8) bool {
    return isAsciiAlpha(b) or isAsciiDigit(b);
}

inline fn isQuantifierStart(c: u8) bool {
    return c == '*' or c == '+' or c == '?' or c == '{';
}

inline fn hexVal(c: u8) ?u8 {
    if (c >= '0' and c <= '9') return c - '0';
    if (c >= 'a' and c <= 'f') return c - 'a' + 10;
    if (c >= 'A' and c <= 'F') return c - 'A' + 10;

    return null;
}
