const std = @import("std");
const builtin = @import("builtin");
const simd_ops = @import("simd_ops.zig");
pub const Error = std.mem.Allocator.Error || error{ UnclosedQuote, InvalidQuote, InputTooLarge };
pub const ROW_END_FLAG: u32 = 0x8000_0000;
pub const OFFSET_MASK: u32 = 0x7FFF_FFFF;
pub const UNESCAPED_FLAG: u32 = 0x8000_0000;
pub const LEN_MASK: u32 = 0x7FFF_FFFF;

pub const Options = struct {
    delimiter: u8 = ',',
    quote: u8 = '"',
    strict_quotes: bool = false,
};

pub const IndexSummary = struct {
    count: usize,
    row_count: usize,
    has_quotes: bool,
};

pub const FieldRef = struct {
    start: u32,
    len_and_flag: u32,
    pub inline fn len(self: FieldRef) usize {
        return @intCast(self.len_and_flag & LEN_MASK);
    }

    pub inline fn isUnescaped(self: FieldRef) bool {
        return (self.len_and_flag & UNESCAPED_FLAG) != 0;
    }
};

pub const CsvDocument = struct {
    fields: std.ArrayList(FieldRef) = .empty,
    row_starts: std.ArrayList(u32) = .empty,
    unescape_buf: std.ArrayList(u8) = .empty,
    pub fn deinit(self: *CsvDocument, allocator: std.mem.Allocator) void {
        self.fields.deinit(allocator);
        self.row_starts.deinit(allocator);
        self.unescape_buf.deinit(allocator);
    }

    pub fn clearRetainingCapacity(self: *CsvDocument) void {
        self.fields.clearRetainingCapacity();
        self.row_starts.clearRetainingCapacity();
        self.unescape_buf.clearRetainingCapacity();
    }

    pub inline fn rowCount(self: *const CsvDocument) usize {
        return if (self.row_starts.items.len <= 1) 0 else self.row_starts.items.len - 1;
    }

    pub inline fn rowFields(self: *const CsvDocument, row_idx: usize) []const FieldRef {
        return self.fields.items[self.row_starts.items[row_idx]..self.row_starts.items[row_idx + 1]];
    }

    pub inline fn fieldBytes(self: *const CsvDocument, src: []const u8, ref: FieldRef) []const u8 {
        if (ref.isUnescaped()) {
            return self.unescape_buf.items[ref.start .. ref.start + ref.len()];
        }

        return src[ref.start .. ref.start + ref.len()];
    }
};

/// Stage 1 SIMD Structural Indexer: scans 64-byte blocks to emit unquoted
/// delimiter and row-end offsets (with `ROW_END_FLAG` on row terminators).
pub fn indexCsvInto(
    allocator: std.mem.Allocator,
    src: []const u8,
    opts: Options,
    out: *std.ArrayList(u32),
) Error!IndexSummary {
    out.clearRetainingCapacity();

    if (src.len >= 0x8000_0000) return error.InputTooLarge;
    if (src.len == 0) return .{ .count = 0, .row_count = 0, .has_quotes = false };

    const min_cap = src.len / 6 + 64;

    if (out.capacity < min_cap) try out.ensureTotalCapacity(allocator, min_cap);

    // On ARM64, GPR 6-step XOR avoids GP<->NEON cross-domain latency; x86_64 uses pclmulqdq.
    const use_hw_clmul = comptime (builtin.cpu.arch == .x86_64);
    var block_base: usize = 0;
    var out_len: usize = 0;
    var row_count: usize = 0;
    var prev_inside_quote: u64 = 0;
    var pending_cr: u64 = 0;
    var has_quotes: bool = false;

    while (block_base + 64 <= src.len) : (block_base += 64) {
        out.items.len = out_len;

        try out.ensureUnusedCapacity(allocator, 65);

        const dst = out.items.ptr;
        const blk = simd_ops.Block64.load(src.ptr + block_base);
        const quote_mask = simd_ops.eqMask64(blk, opts.quote, false);
        const delim_mask = simd_ops.eqMask64(blk, opts.delimiter, false);
        const lf_mask = simd_ops.eqMask64(blk, '\n', false);
        const cr_mask = simd_ops.eqMask64(blk, '\r', false);

        const quote_bits: u64 = if ((quote_mask | prev_inside_quote) == 0) 0 else blk_q: {
            has_quotes = true;

            const raw = simd_ops.prefixXor64(quote_mask, use_hw_clmul, false);

            break :blk_q raw ^ prev_inside_quote;
        };

        prev_inside_quote = @bitCast(@as(i64, @bitCast(quote_bits)) >> 63);

        const unquoted = ~quote_bits;
        const valid_delim = delim_mask & unquoted;
        const valid_lf = lf_mask & unquoted;
        const valid_cr = cr_mask & unquoted;

        if (pending_cr != 0) {
            if ((valid_lf & 1) == 0) {
                dst[out_len] = @as(u32, @intCast(block_base - 1)) | ROW_END_FLAG;
                out_len += 1;
                row_count += 1;
            }
        }

        const standalone_cr = (valid_cr & 0x7FFF_FFFF_FFFF_FFFF) & ~(valid_lf >> 1);
        pending_cr = valid_cr >> 63;
        const valid_row_end = valid_lf | standalone_cr;
        const struct_mask = valid_delim | valid_row_end;
        row_count += @popCount(valid_row_end);
        const base32: u32 = @intCast(block_base);
        var m = struct_mask;

        while (m != 0) {
            const bit: u6 = @intCast(@ctz(m));
            const flag: u32 = @as(u32, @intCast((valid_row_end >> bit) & 1)) << 31;
            dst[out_len] = (base32 + bit) | flag;
            out_len += 1;
            m &= m - 1;
        }
    }

    out.items.len = out_len;

    try out.ensureUnusedCapacity(allocator, src.len - block_base + 1);

    const dst = out.items.ptr;
    var i: usize = block_base;

    while (i < src.len) : (i += 1) {
        const b = src[i];

        if (pending_cr != 0) {
            if (b != '\n') {
                dst[out_len] = @as(u32, @intCast(i - 1)) | ROW_END_FLAG;
                out_len += 1;
                row_count += 1;
            }

            pending_cr = 0;
        }

        if (b == opts.quote) {
            has_quotes = true;
            prev_inside_quote = ~prev_inside_quote;
        } else if (prev_inside_quote == 0) {
            if (b == opts.delimiter) {
                dst[out_len] = @intCast(i);
                out_len += 1;
            } else if (b == '\n') {
                dst[out_len] = @as(u32, @intCast(i)) | ROW_END_FLAG;
                out_len += 1;
                row_count += 1;
            } else if (b == '\r') {
                pending_cr = 1;
            }
        }
    }

    if (pending_cr != 0) {
        dst[out_len] = @as(u32, @intCast(src.len - 1)) | ROW_END_FLAG;
        out_len += 1;
        row_count += 1;
    }

    out.items.len = out_len;

    if (prev_inside_quote != 0) return error.UnclosedQuote;

    const ended_with_row_end = out_len > 0 and
        (out.items[out_len - 1] & ROW_END_FLAG) != 0 and
        ((out.items[out_len - 1] & OFFSET_MASK) + 1 == src.len);

    if (!ended_with_row_end) {
        row_count += 1;
    }

    return .{
        .count = out_len,
        .row_count = row_count,
        .has_quotes = has_quotes,
    };
}

fn emitField(
    allocator: std.mem.Allocator,
    src: []const u8,
    f_start: u32,
    f_end: u32,
    opts: Options,
    doc: *CsvDocument,
) Error!void {
    if (f_start < f_end and src[f_start] == opts.quote) {
        if (f_end < f_start + 2 or src[f_end - 1] != opts.quote) {
            if (opts.strict_quotes) return error.InvalidQuote;

            doc.fields.appendAssumeCapacity(.{
                .start = f_start,
                .len_and_flag = f_end - f_start,
            });

            return;
        }

        const in_start = f_start + 1;
        const in_end = f_end - 1;

        const first_q = std.mem.findScalarPos(u8, src[0..in_end], in_start, opts.quote) orelse {
            doc.fields.appendAssumeCapacity(.{
                .start = in_start,
                .len_and_flag = in_end - in_start,
            });

            return;
        };

        const u_start: u32 = @intCast(doc.unescape_buf.items.len);

        try doc.unescape_buf.appendSlice(allocator, src[in_start..first_q]);

        var p: usize = first_q;

        while (p < in_end) {
            if (src[p] == opts.quote) {
                if (p + 1 < in_end and src[p + 1] == opts.quote) {
                    try doc.unescape_buf.append(allocator, opts.quote);

                    p += 2;
                } else {
                    if (opts.strict_quotes) return error.InvalidQuote;
                    try doc.unescape_buf.append(allocator, opts.quote);

                    p += 1;
                }
            }

            const nxt = std.mem.findScalarPos(u8, src[0..in_end], p, opts.quote) orelse in_end;

            try doc.unescape_buf.appendSlice(allocator, src[p..nxt]);

            p = nxt;
        }

        const u_len: u32 = @intCast(doc.unescape_buf.items.len - u_start);

        doc.fields.appendAssumeCapacity(.{
            .start = u_start,
            .len_and_flag = u_len | UNESCAPED_FLAG,
        });
    } else {
        if (opts.strict_quotes and std.mem.findScalar(u8, src[f_start..f_end], opts.quote) != null) {
            return error.InvalidQuote;
        }

        doc.fields.appendAssumeCapacity(.{
            .start = f_start,
            .len_and_flag = f_end - f_start,
        });
    }
}

/// Stage 2 CSV Parser: consumes Stage 1 structural indices to populate `doc`
/// with zero-copy source slices and on-demand unescaped fields.
pub fn parseCsvInto(
    allocator: std.mem.Allocator,
    src: []const u8,
    opts: Options,
    index_scratch: *std.ArrayList(u32),
    doc: *CsvDocument,
) Error!void {
    index_scratch.clearRetainingCapacity();
    doc.clearRetainingCapacity();

    if (src.len >= 0x8000_0000) return error.InputTooLarge;
    if (src.len == 0) return;

    const summary = try indexCsvInto(allocator, src, opts, index_scratch);

    try doc.fields.ensureTotalCapacity(allocator, summary.count + 1);
    try doc.row_starts.ensureTotalCapacity(allocator, summary.row_count + 2);

    doc.row_starts.appendAssumeCapacity(0);

    const indices = index_scratch.items;

    const ended_with_row_end = indices.len > 0 and
        (indices[indices.len - 1] & ROW_END_FLAG) != 0 and
        ((indices[indices.len - 1] & OFFSET_MASK) + 1 == src.len);

    if (!summary.has_quotes) {
        var field_start: u32 = 0;

        for (indices) |entry| {
            const is_row_end = (entry & ROW_END_FLAG) != 0;
            const pos = entry & OFFSET_MASK;

            const f_end: u32 = if (is_row_end and pos > field_start and src[pos] == '\n' and src[pos - 1] == '\r')
                pos - 1
            else
                pos;

            doc.fields.appendAssumeCapacity(.{
                .start = field_start,
                .len_and_flag = f_end - field_start,
            });

            if (is_row_end) {
                doc.row_starts.appendAssumeCapacity(@intCast(doc.fields.items.len));
            }

            field_start = pos + 1;
        }

        if (!ended_with_row_end) {
            doc.fields.appendAssumeCapacity(.{
                .start = field_start,
                .len_and_flag = @as(u32, @intCast(src.len)) - field_start,
            });

            doc.row_starts.appendAssumeCapacity(@intCast(doc.fields.items.len));
        }
    } else {
        var field_start: u32 = 0;

        for (indices) |entry| {
            const is_row_end = (entry & ROW_END_FLAG) != 0;
            const pos = entry & OFFSET_MASK;

            const f_end: u32 = if (is_row_end and pos > field_start and src[pos] == '\n' and src[pos - 1] == '\r')
                pos - 1
            else
                pos;

            try emitField(allocator, src, field_start, f_end, opts, doc);

            if (is_row_end) {
                doc.row_starts.appendAssumeCapacity(@intCast(doc.fields.items.len));
            }

            field_start = pos + 1;
        }

        if (!ended_with_row_end) {
            try emitField(allocator, src, field_start, @intCast(src.len), opts, doc);

            doc.row_starts.appendAssumeCapacity(@intCast(doc.fields.items.len));
        }
    }
}

/// Independent scalar byte-by-byte structural indexer baseline.
pub fn indexCsvScalarInto(
    allocator: std.mem.Allocator,
    src: []const u8,
    opts: Options,
    out: *std.ArrayList(u32),
) Error!IndexSummary {
    out.clearRetainingCapacity();

    if (src.len >= 0x8000_0000) return error.InputTooLarge;
    if (src.len == 0) return .{ .count = 0, .row_count = 0, .has_quotes = false };

    var inside_quote = false;
    var pending_cr = false;
    var has_quotes = false;
    var row_count: usize = 0;

    for (src, 0..) |b, i| {
        if (pending_cr) {
            if (b != '\n') {
                try out.append(allocator, @as(u32, @intCast(i - 1)) | ROW_END_FLAG);

                row_count += 1;
            }

            pending_cr = false;
        }

        if (b == opts.quote) {
            has_quotes = true;
            inside_quote = !inside_quote;
        } else if (!inside_quote) {
            if (b == opts.delimiter) {
                try out.append(allocator, @intCast(i));
            } else if (b == '\n') {
                try out.append(allocator, @as(u32, @intCast(i)) | ROW_END_FLAG);

                row_count += 1;
            } else if (b == '\r') {
                pending_cr = true;
            }
        }
    }

    if (pending_cr) {
        try out.append(allocator, @as(u32, @intCast(src.len - 1)) | ROW_END_FLAG);

        row_count += 1;
    }

    if (inside_quote) return error.UnclosedQuote;

    const ended_with_row_end = out.items.len > 0 and
        (out.items[out.items.len - 1] & ROW_END_FLAG) != 0 and
        ((out.items[out.items.len - 1] & OFFSET_MASK) + 1 == src.len);

    if (!ended_with_row_end) {
        row_count += 1;
    }

    return .{
        .count = out.items.len,
        .row_count = row_count,
        .has_quotes = has_quotes,
    };
}

fn emitScalarFieldChecked(
    allocator: std.mem.Allocator,
    src: []const u8,
    f_start: u32,
    f_end: u32,
    opts: Options,
    doc: *CsvDocument,
    saw_invalid_quote: *bool,
) Error!void {
    try doc.fields.ensureUnusedCapacity(allocator, 1);

    emitField(allocator, src, f_start, f_end, opts, doc) catch |err| switch (err) {
        error.InvalidQuote => {
            saw_invalid_quote.* = true;

            doc.fields.appendAssumeCapacity(.{ .start = f_start, .len_and_flag = 0 });
        },
        else => return err,
    };
}

/// Independent scalar byte-by-byte CSV parser baseline (no SIMD or Stage 1 index).
pub fn parseCsvScalarInto(
    allocator: std.mem.Allocator,
    src: []const u8,
    opts: Options,
    doc: *CsvDocument,
) Error!void {
    doc.clearRetainingCapacity();

    if (src.len >= 0x8000_0000) return error.InputTooLarge;
    if (src.len == 0) return;
    try doc.row_starts.append(allocator, 0);

    var in_quote = false;
    var pending_cr = false;
    var ended_with_row_end = false;
    var saw_invalid_quote = false;
    var field_start: u32 = 0;

    for (src, 0..) |b, i| {
        if (pending_cr) {
            pending_cr = false;

            try emitScalarFieldChecked(allocator, src, field_start, @intCast(i - 1), opts, doc, &saw_invalid_quote);
            try doc.row_starts.append(allocator, @intCast(doc.fields.items.len));

            ended_with_row_end = true;

            if (b == '\n') {
                field_start = @intCast(i + 1);

                continue;
            }

            field_start = @intCast(i);
        }

        if (b == opts.quote) {
            ended_with_row_end = false;
            in_quote = !in_quote;
        } else if (in_quote) {
            ended_with_row_end = false;
        } else {
            if (b == opts.delimiter) {
                try emitScalarFieldChecked(allocator, src, field_start, @intCast(i), opts, doc, &saw_invalid_quote);

                field_start = @intCast(i + 1);
                ended_with_row_end = false;
            } else if (b == '\n') {
                try emitScalarFieldChecked(allocator, src, field_start, @intCast(i), opts, doc, &saw_invalid_quote);
                try doc.row_starts.append(allocator, @intCast(doc.fields.items.len));

                field_start = @intCast(i + 1);
                ended_with_row_end = true;
            } else if (b == '\r') {
                pending_cr = true;
            } else {
                ended_with_row_end = false;
            }
        }
    }

    if (pending_cr) {
        try emitScalarFieldChecked(allocator, src, field_start, @intCast(src.len - 1), opts, doc, &saw_invalid_quote);
        try doc.row_starts.append(allocator, @intCast(doc.fields.items.len));

        ended_with_row_end = true;
    }

    if (in_quote) return error.UnclosedQuote;

    if (!ended_with_row_end) {
        try emitScalarFieldChecked(allocator, src, field_start, @intCast(src.len), opts, doc, &saw_invalid_quote);
        try doc.row_starts.append(allocator, @intCast(doc.fields.items.len));
    }

    if (saw_invalid_quote) return error.InvalidQuote;
}
