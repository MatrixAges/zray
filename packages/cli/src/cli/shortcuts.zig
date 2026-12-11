const std = @import("std");
const lint = @import("lint");
const rx = @import("rx");
const rx_analysis = @import("rx_analysis");
const zx = @import("zx");
const sources = @import("sources.zig");

fn write(stderr: *std.Io.Writer, path: []const u8, line: usize, col: usize, msg: []const u8) !void {
    try stderr.print("warning[shortcut]: {s}:{d}:{d}: {s}\n", .{ path, line, col, msg });
}

pub fn reportFile(allocator: std.mem.Allocator, path: []const u8, text: []const u8, stderr: *std.Io.Writer) ![]zx.Span {
    var spans: std.ArrayList(zx.Span) = .empty;

    if (std.mem.endsWith(u8, path, ".zx") and !std.mem.endsWith(u8, path, ".d.zx")) {
        for (try lint.source.collectSourceShortcuts(allocator, text)) |w| {
            const loc = zx.source.locate(text, w.span.start);

            try write(stderr, path, loc.line, loc.column, w.message);
            try spans.append(allocator, w.span);
        }
    } else if (std.mem.endsWith(u8, path, ".rx")) {
        var parsed = try rx.document.parse(allocator, text, true);

        defer parsed.deinit();

        if (parsed.value == .document) for (try rx_analysis.expression.collectShortcuts(allocator, rx.document.schemaRoot(&parsed), path)) |d| {
            try write(stderr, path, d.location.line, d.location.column, d.issue.message);
            try spans.append(allocator, d.issue.span);
        };
    }

    return spans.toOwnedSlice(allocator);
}

pub fn reportSemanticTable(allocator: std.mem.Allocator, path: []const u8, source: []const u8, exprs: zx.ir.ExpressionTable, types: zx.ir.TypeTable, seen_spans: []const zx.Span, stderr: *std.Io.Writer) !void {
    outer: for (try lint.source.collectSemanticShortcuts(allocator, source, exprs, types)) |w| {
        for (seen_spans) |s| if (s.start == w.span.start and s.end == w.span.end) continue :outer;

        const pos = zx.source.locate(source, w.span.start);

        try write(stderr, path, pos.line, pos.column, w.message);
    }
}

pub fn reportRedundantWiden(allocator: std.mem.Allocator, path: []const u8, source: []const u8, exprs: zx.ir.ExpressionTable, control: zx.ir.ControlTable, symbols: zx.ir.SymbolTable, functions: zx.ir.FunctionTable, native_modules: zx.ir.NativeModuleTable, fail_on_findings: bool, stderr: *std.Io.Writer) !usize {
    var count: usize = 0;
    const severity = if (fail_on_findings) "error" else "warning";

    for (try lint.source.collectRedundantWidens(allocator, source, exprs, control, symbols, functions, native_modules)) |w| {
        const pos = zx.source.locate(source, w.span.start);

        try stderr.print("{s}[redundant-widen]: {s}:{d}:{d}: {s}\n", .{ severity, path, pos.line, pos.column, w.message });

        count += 1;
    }

    return count;
}

pub fn reportForInputs(io: std.Io, backing: std.mem.Allocator, options: anytype, stderr: *std.Io.Writer) !void {
    var arena = std.heap.ArenaAllocator.init(backing);

    defer arena.deinit();

    const allocator = arena.allocator();
    const raw: []const []const u8 = if (options.inputs.len != 0) options.inputs else &.{options.input};
    const collected = try @import("cli_source").loop_copy_collect.executeIn(allocator, .{ .inputs = raw, .strict = false }, io);

    for (collected.files) |path| {
        const read = sources.readText(io, allocator, path, null) catch continue;

        _ = try reportFile(allocator, path, read.source, stderr);
    }

    try stderr.flush();
}
