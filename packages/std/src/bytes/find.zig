const std = @import("std");
const width = 32;
const Lanes = @Vector(width, u8);

pub fn find(haystack: []const u8, start: usize, needle: []const u8) ?usize {
    if (start > haystack.len) return null;
    if (needle.len < 2) return std.mem.indexOfPos(u8, haystack, start, needle);
    if (needle.len > haystack.len - start) return null;

    const first: Lanes = @splat(needle[0]);
    const last: Lanes = @splat(needle[needle.len - 1]);
    const limit = haystack.len - needle.len + 1;
    var index = start;

    while (limit - index >= width) : (index += width) {
        const heads: Lanes = haystack[index..][0..width].*;
        const tails: Lanes = haystack[index + needle.len - 1 ..][0..width].*;
        var candidates = @as(u32, @bitCast(heads == first)) & @as(u32, @bitCast(tails == last));

        while (candidates != 0) : (candidates &= candidates - 1) {
            const at = index + @ctz(candidates);

            if (std.mem.eql(u8, haystack[at..][0..needle.len], needle)) return at;
        }
    }

    return std.mem.indexOfPos(u8, haystack, index, needle);
}

pub fn findAny(haystack: []const u8, start: usize, needles: []const u8) ?usize {
    if (start >= haystack.len or needles.len == 0) return null;
    if (needles.len == 1) return std.mem.indexOfScalarPos(u8, haystack, start, needles[0]);
    if (needles.len > 4) return std.mem.indexOfAnyPos(u8, haystack, start, needles);

    var splats: [4]Lanes = undefined;

    for (needles, 0..) |b, i| splats[i] = @splat(b);

    var index = start;

    while (haystack.len - index >= width) : (index += width) {
        const chunk: Lanes = haystack[index..][0..width].*;
        var mask = chunk == splats[0];

        for (1..needles.len) |i| mask |= (chunk == splats[i]);

        const bits = @as(u32, @bitCast(mask));

        if (bits != 0) return index + @ctz(bits);
    }

    return std.mem.indexOfAnyPos(u8, haystack, index, needles);
}

pub fn spanAsciiWhitespace(haystack: []const u8, start: usize) usize {
    if (start >= haystack.len) return haystack.len;

    const space: Lanes = @splat(' ');
    const tab: Lanes = @splat('\t');
    const cr: Lanes = @splat('\r');
    var index = start;

    while (haystack.len - index >= width) : (index += width) {
        const chunk: Lanes = haystack[index..][0..width].*;
        const is_ws = (chunk == space) | ((chunk >= tab) & (chunk <= cr));
        const non_ws = ~@as(u32, @bitCast(is_ws));

        if (non_ws != 0) return index + @ctz(non_ws);
    }

    while (index < haystack.len) : (index += 1) {
        const b = haystack[index];

        if (b != ' ' and (b < '\t' or b > '\r')) break;
    }

    return index;
}
