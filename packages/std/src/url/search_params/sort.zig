const std = @import("std");
const fast = @import("bytes_backend");
const abi = @import("zxc_abi").native.@"std:url/search_params";

pub fn sort(allocator: std.mem.Allocator, input: []const abi.Entry) ![]const abi.Entry {
    for (input) |entry| {
        if (!fast.isValidUtf8(entry.key)) return error.InvalidUtf8;
    }

    const output = try allocator.dupe(abi.Entry, input);

    std.mem.sort(abi.Entry, output, {}, lessThan);

    return output;
}

pub fn lessThanUtf16CodeUnits(left: []const u8, right: []const u8) bool {
    var i: usize = 0;
    var j: usize = 0;

    while (i < left.len and j < right.len) {
        const lb = left[i];
        const rb = right[j];

        if (lb < 0x80 and rb < 0x80) {
            if (lb != rb) return lb < rb;

            i += 1;
            j += 1;

            continue;
        }

        const l_len = std.unicode.utf8ByteSequenceLength(lb) catch 1;
        const r_len = std.unicode.utf8ByteSequenceLength(rb) catch 1;
        const l_cp: u21 = if (i + l_len <= left.len) std.unicode.utf8Decode(left[i..][0..l_len]) catch lb else lb;
        const r_cp: u21 = if (j + r_len <= right.len) std.unicode.utf8Decode(right[j..][0..r_len]) catch rb else rb;

        if (l_cp != r_cp) return utf16SortKey(l_cp) < utf16SortKey(r_cp);

        i += if (i + l_len <= left.len) l_len else 1;
        j += if (j + r_len <= right.len) r_len else 1;
    }

    return i == left.len and j < right.len;
}

inline fn utf16SortKey(cp: u21) u21 {
    return if (cp >= 0xE000 and cp <= 0xFFFF) cp + 0x110000 else cp;
}

fn lessThan(_: void, left: abi.Entry, right: abi.Entry) bool {
    return lessThanUtf16CodeUnits(left.key, right.key);
}
