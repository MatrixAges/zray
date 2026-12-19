const std = @import("std");
const bytes = @import("../bytes.zig");
const simd = @import("../simd_ops.zig");
pub const NO_STATE: u32 = std.math.maxInt(u32);
pub const UNBOUNDED: u32 = std.math.maxInt(u32);
pub const MAX_NFA_STATES: usize = 4096;
pub const MAX_DFA_STATES: usize = 2048;

pub const Error = error{
    SyntaxError,
    UnclosedGroup,
    UnclosedClass,
    InvalidQuantifier,
    InvalidEscape,
    PatternTooLarge,
    EmptyPatternSet,
    OutOfMemory,
};

pub const Flags = struct {
    case_insensitive: bool = false,
    multiline: bool = false,
    dot_all: bool = false,
};

pub const Match = struct {
    start: usize,
    end: usize,
};

pub const SetMatch = struct {
    pattern_id: u32,
    end: usize,
};

pub const AnchorKind = enum(u8) {
    start_text,
    end_text,
    start_line,
    end_line,
    word_boundary,
    not_word_boundary,
};

pub const CharClass = struct {
    words: [4]u64 = .{ 0, 0, 0, 0 },
    pub fn empty() CharClass {
        return .{};
    }

    pub fn full() CharClass {
        return .{ .words = .{
            std.math.maxInt(u64),
            std.math.maxInt(u64),
            std.math.maxInt(u64),
            std.math.maxInt(u64),
        } };
    }

    pub fn dot(dot_all: bool) CharClass {
        var c = CharClass.full();

        if (!dot_all) {
            c.clearByte('\n');
        }

        return c;
    }

    pub fn digit() CharClass {
        var c = CharClass.empty();

        c.setRange('0', '9');

        return c;
    }

    pub fn word() CharClass {
        var c = CharClass.empty();

        c.setRange('0', '9');
        c.setRange('A', 'Z');
        c.setRange('a', 'z');
        c.setByte('_');

        return c;
    }

    pub fn space() CharClass {
        var c = CharClass.empty();

        c.setByte(' ');
        c.setByte('\t');
        c.setByte('\n');
        c.setByte('\r');
        c.setByte('\x0b');
        c.setByte('\x0c');

        return c;
    }

    pub fn fromByte(b: u8, case_insensitive: bool) CharClass {
        var c = CharClass.empty();

        c.setByte(b);

        if (case_insensitive) {
            if (b >= 'a' and b <= 'z') c.setByte(b - 32);
            if (b >= 'A' and b <= 'Z') c.setByte(b + 32);
        }

        return c;
    }

    pub fn setByte(self: *CharClass, b: u8) void {
        self.words[b >> 6] |= @as(u64, 1) << @intCast(b & 63);
    }

    pub fn clearByte(self: *CharClass, b: u8) void {
        self.words[b >> 6] &= ~(@as(u64, 1) << @intCast(b & 63));
    }

    pub fn setRange(self: *CharClass, lo: u8, hi: u8) void {
        if (lo > hi) return;

        var b: u16 = lo;

        while (b <= hi) : (b += 1) {
            self.setByte(@intCast(b));
        }
    }
    pub fn setAsciiCaseFold(self: *CharClass) void {
        var b: u8 = 'a';

        while (b <= 'z') : (b += 1) {
            const upper = b - 32;

            if (self.contains(b) or self.contains(upper)) {
                self.setByte(b);
                self.setByte(upper);
            }
        }
    }

    pub fn invert(self: *CharClass) void {
        for (&self.words) |*w| {
            w.* = ~w.*;
        }
    }

    pub inline fn contains(self: *const CharClass, b: u8) bool {
        return (self.words[b >> 6] & (@as(u64, 1) << @intCast(b & 63))) != 0;
    }
    pub fn orWith(self: *CharClass, other: CharClass) void {
        for (&self.words, other.words) |*dst, src| {
            dst.* |= src;
        }
    }

    pub fn andWith(self: *CharClass, other: CharClass) void {
        for (&self.words, other.words) |*dst, src| {
            dst.* &= src;
        }
    }

    pub fn count(self: *const CharClass) u16 {
        var total: u16 = 0;

        for (self.words) |w| {
            total += @popCount(w);
        }

        return total;
    }

    pub fn firstByte(self: *const CharClass) ?u8 {
        for (self.words, 0..) |w, wi| {
            if (w != 0) {
                return @intCast(wi * 64 + @ctz(w));
            }
        }

        return null;
    }

    pub fn singleByte(self: *const CharClass) ?u8 {
        if (self.count() != 1) return null;

        return self.firstByte();
    }

    pub fn isEmpty(self: *const CharClass) bool {
        return (self.words[0] | self.words[1] | self.words[2] | self.words[3]) == 0;
    }

    pub fn isFull(self: *const CharClass) bool {
        return (~self.words[0] | ~self.words[1] | ~self.words[2] | ~self.words[3]) == 0;
    }
    pub fn eql(self: *const CharClass, other: CharClass) bool {
        return self.words[0] == other.words[0] and
            self.words[1] == other.words[1] and
            self.words[2] == other.words[2] and
            self.words[3] == other.words[3];
    }
    pub fn toByteSet(self: *const CharClass) bytes.ByteSet {
        var hi: [16]u8 = @splat(0);
        var lo: [16]u8 = @splat(0);

        for (0..256) |b| {
            const byte: u8 = @intCast(b);

            if (self.contains(byte)) {
                const row = b >> 3;
                const bit: u8 = @as(u8, 1) << @intCast(b & 7);

                if (row < 16) {
                    lo[row] |= bit;
                } else {
                    hi[row - 16] |= bit;
                }
            }
        }

        return .{
            .hi_lut = hi,
            .lo_lut = lo,
            .mask = self.words,
        };
    }
    pub fn singleCaseFoldPair(self: *const CharClass) ?u8 {
        if (self.count() != 2) return null;

        const first = self.firstByte() orelse return null;

        if (first >= 'A' and first <= 'Z' and self.contains(first + 32)) {
            return first + 32;
        }

        return null;
    }
};

pub const AstNode = union(enum) {
    empty,
    byte: u8,
    class: CharClass,
    anchor: AnchorKind,
    concat: struct { start: u32, len: u32 },
    alt: struct { start: u32, len: u32 },
    repeat: struct { child: u32, min: u32, max: u32, greedy: bool },
};

pub const ParsedAst = struct {
    nodes: []AstNode,
    children: []u32,
    root: u32,
    flags: Flags,
    has_anchors: bool,
    allocator: std.mem.Allocator,
    pub fn deinit(self: *ParsedAst) void {
        self.allocator.free(self.nodes);
        self.allocator.free(self.children);
    }
};

pub const NfaOp = union(enum) {
    byte: u8,
    class: CharClass,
    split: struct { a: u32, b: u32 },
    anchor: AnchorKind,
    match_state: u32,
};

pub const NfaState = struct {
    op: NfaOp,
    next: u32 = NO_STATE,
};

pub const Nfa = struct {
    states: []NfaState,
    start: u32,
    has_anchors: bool,
    pattern_count: u32,
    allocator: std.mem.Allocator,
    pub fn deinit(self: *Nfa) void {
        self.allocator.free(self.states);
    }
};

pub const LiteralPiece = struct {
    bytes: []u8,
    case_insensitive: bool = false,
};

pub const PrefilterHint = union(enum) {
    none,
    exact_literal: LiteralPiece,
    prefix_literal: LiteralPiece,
    inner_literal: struct {
        bytes: []u8,
        case_insensitive: bool,
        min_prefix: usize,
        max_prefix: usize,
    },
    start_class: CharClass,
    multi_prefix: struct {
        items: []LiteralPiece,
        all_exact: bool,
    },
    pub fn deinit(self: *PrefilterHint, allocator: std.mem.Allocator) void {
        switch (self.*) {
            .exact_literal => |p| allocator.free(p.bytes),
            .prefix_literal => |p| allocator.free(p.bytes),
            .inner_literal => |p| allocator.free(p.bytes),
            .multi_prefix => |mp| {
                for (mp.items) |it| allocator.free(it.bytes);

                allocator.free(mp.items);
            },
            .none, .start_class => {},
        }
    }
};

pub const ExtraEdge64 = struct {
    src_bit: u6,
    dst_mask: u64,
};

pub const ExtraEdge128 = struct {
    src_bit: u7,
    dst_mask: u128,
};

pub const EngineKind = enum {
    literal,
    dense_dfa,
    limex64,
    limex128,
    thompson_nfa,
};

pub const StreamState = struct {
    mask64: u64 = 0,
    mask128: u128 = 0,
    dfa_state: u32 = 0,
    offset: usize = 0,
    prev_byte: ?u8 = null,
    started: bool = false,
    curr_states: [512]u32 = undefined,
    curr_len: usize = 0,
    bank_masks: [8]u64 = .{ 0, 0, 0, 0, 0, 0, 0, 0 },
};

pub inline fn isWordByte(b: u8) bool {
    return (b >= 'a' and b <= 'z') or
        (b >= 'A' and b <= 'Z') or
        (b >= '0' and b <= '9') or
        b == '_';
}

pub inline fn asciiLower(b: u8) u8 {
    return if (b >= 'A' and b <= 'Z') b | 0x20 else b;
}

comptime {
    _ = simd.Vec16;
}
