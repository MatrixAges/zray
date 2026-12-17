const std = @import("std");
const simd = @import("simd.zig");
const Vec16 = simd.Vec16;
const Block64 = simd.Block64;

pub const Utf8Checker = struct {
    err: Vec16 = @splat(0),
    prev_input_block: Vec16 = @splat(0),
    prev_incomplete: Vec16 = @splat(0),
    const TOO_SHORT: u8 = 1 << 0;
    const TOO_LONG: u8 = 1 << 1;
    const OVERLONG_3: u8 = 1 << 2;
    const TOO_LARGE: u8 = 1 << 3;
    const SURROGATE: u8 = 1 << 4;
    const OVERLONG_2: u8 = 1 << 5;
    const TOO_LARGE_1000: u8 = 1 << 6;
    const OVERLONG_4: u8 = 1 << 6;
    const TWO_CONTS: u8 = 1 << 7;
    const CARRY: u8 = TOO_SHORT | TOO_LONG | TWO_CONTS;

    const tbl_byte_1_high: Vec16 = .{
        TOO_LONG, TOO_LONG, TOO_LONG, TOO_LONG,
        TOO_LONG, TOO_LONG, TOO_LONG, TOO_LONG,
        TWO_CONTS, TWO_CONTS, TWO_CONTS, TWO_CONTS,
        TOO_SHORT | OVERLONG_2,
        TOO_SHORT,
        TOO_SHORT | OVERLONG_3 | SURROGATE,
        TOO_SHORT | TOO_LARGE | TOO_LARGE_1000 | OVERLONG_4,
    };
    const tbl_byte_1_low: Vec16 = .{
        CARRY | OVERLONG_3 | OVERLONG_2 | OVERLONG_4,
        CARRY | OVERLONG_2,
        CARRY,
        CARRY,
        CARRY | TOO_LARGE,
        CARRY | TOO_LARGE | TOO_LARGE_1000,
        CARRY | TOO_LARGE | TOO_LARGE_1000,
        CARRY | TOO_LARGE | TOO_LARGE_1000,
        CARRY | TOO_LARGE | TOO_LARGE_1000,
        CARRY | TOO_LARGE | TOO_LARGE_1000,
        CARRY | TOO_LARGE | TOO_LARGE_1000,
        CARRY | TOO_LARGE | TOO_LARGE_1000,
        CARRY | TOO_LARGE | TOO_LARGE_1000,
        CARRY | TOO_LARGE | TOO_LARGE_1000 | SURROGATE,
        CARRY | TOO_LARGE | TOO_LARGE_1000,
        CARRY | TOO_LARGE | TOO_LARGE_1000,
    };
    const tbl_byte_2_high: Vec16 = .{
        TOO_SHORT, TOO_SHORT, TOO_SHORT, TOO_SHORT,
        TOO_SHORT, TOO_SHORT, TOO_SHORT, TOO_SHORT,
        TOO_LONG | OVERLONG_2 | TWO_CONTS | OVERLONG_3 | TOO_LARGE_1000 | OVERLONG_4,
        TOO_LONG | OVERLONG_2 | TWO_CONTS | OVERLONG_3 | TOO_LARGE,
        TOO_LONG | OVERLONG_2 | TWO_CONTS | SURROGATE | TOO_LARGE,
        TOO_LONG | OVERLONG_2 | TWO_CONTS | SURROGATE | TOO_LARGE,
        TOO_SHORT, TOO_SHORT, TOO_SHORT, TOO_SHORT,
    };
    const max_incomplete: Vec16 = .{
        255, 255, 255, 255, 255, 255, 255, 255,
        255, 255, 255, 255, 255, 0xf0 - 1, 0xe0 - 1, 0xc0 - 1,
    };
    inline fn checkSpecialCases(input: Vec16, prev1: Vec16) Vec16 {
        const shift4: Vec16 = @splat(4);
        const mask0f: Vec16 = @splat(0x0f);
        const b1h = simd.tbl16(tbl_byte_1_high, prev1 >> shift4);
        const b1l = simd.tbl16(tbl_byte_1_low, prev1 & mask0f);
        const b2h = simd.tbl16(tbl_byte_2_high, input >> shift4);

        return b1h & b1l & b2h;
    }
    inline fn mustBe23Continuation(prev2: Vec16, prev3: Vec16) Vec16 {
        const is_third = prev2 -| @as(Vec16, @splat(0xe0 - 0x80));
        const is_fourth = prev3 -| @as(Vec16, @splat(0xf0 - 0x80));

        return is_third | is_fourth;
    }
    inline fn checkUtf8Bytes(self: *Utf8Checker, input: Vec16, prev_input: Vec16) void {
        const prev1 = simd.prevBytes16(1, input, prev_input);
        const sc = checkSpecialCases(input, prev1);
        const prev2 = simd.prevBytes16(2, input, prev_input);
        const prev3 = simd.prevBytes16(3, input, prev_input);
        const must23_80 = mustBe23Continuation(prev2, prev3) & @as(Vec16, @splat(0x80));
        self.err |= (must23_80 ^ sc);
    }
    inline fn isIncomplete(input: Vec16) Vec16 {
        return @select(u8, input > max_incomplete, @as(Vec16, @splat(0xff)), @as(Vec16, @splat(0)));
    }

    pub inline fn checkNextBlock(self: *Utf8Checker, block: Block64) void {
        if (block.isAscii()) {
            self.err |= self.prev_incomplete;
        } else {
            @branchHint(.unlikely);
            self.checkUtf8Bytes(block.c0, self.prev_input_block);
            self.checkUtf8Bytes(block.c1, block.c0);
            self.checkUtf8Bytes(block.c2, block.c1);
            self.checkUtf8Bytes(block.c3, block.c2);

            self.prev_incomplete = isIncomplete(block.c3);
            self.prev_input_block = block.c3;
        }
    }

    pub inline fn checkEof(self: *Utf8Checker) void {
        self.err |= self.prev_incomplete;
    }

    pub inline fn hasErrors(self: *const Utf8Checker) bool {
        return @reduce(.Or, self.err) != 0;
    }
};

/// Validates UTF-8 over an arbitrary slice using 64-byte SIMD blocks + tail.
pub fn validateUtf8(input: []const u8) bool {
    var checker: Utf8Checker = .{};
    var pos: usize = 0;

    while (pos + 64 <= input.len) : (pos += 64) {
        checker.checkNextBlock(Block64.load(input.ptr + pos));
    }

    if (pos < input.len) {
        var tail: [64]u8 = @splat(0);
        const rem = input.len - pos;

        @memcpy(tail[0..rem], input[pos..]);
        checker.checkNextBlock(Block64.load(&tail));
    }

    checker.checkEof();

    return !checker.hasErrors();
}
