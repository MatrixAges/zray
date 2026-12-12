const std = @import("std");
const lint = @import("lint");
const rx = @import("rx");
const rx_analysis = @import("rx_analysis");
const zx = @import("zx");

fn write(stderr: *std.Io.Writer, path: []const u8, line: usize, col: usize, msg: []const u8, fail_on_findings: bool) !void {
    const severity = if (fail_on_findings) "error" else "warning";

    try stderr.print("{s}[shortcut]: {s}:{d}:{d}: {s}\n", .{ severity, path, line, col, msg });
}

pub fn reportFile(allocator: std.mem.Allocator, path: []const u8, text: []const u8, fail_on_findings: bool, stderr: *std.Io.Writer) ![]zx.Span {
    var spans: std.ArrayList(zx.Span) = .empty;

    if (std.mem.endsWith(u8, path, ".zx") and !std.mem.endsWith(u8, path, ".d.zx")) {
        for (try lint.source.collectSourceShortcuts(allocator, text)) |w| {
            const loc = zx.source.locate(text, w.span.start);

            try write(stderr, path, loc.line, loc.column, w.message, fail_on_findings);
            try spans.append(allocator, w.span);
        }
    } else if (std.mem.endsWith(u8, path, ".rx")) {
        var parsed = try rx.document.parse(allocator, text, true);

        defer parsed.deinit();

        if (parsed.value == .document) for (try rx_analysis.expression.collectShortcuts(allocator, rx.document.schemaRoot(&parsed), path)) |d| {
            try write(stderr, path, d.location.line, d.location.column, d.issue.message, fail_on_findings);
            try spans.append(allocator, d.issue.span);
        };
    }

    return spans.toOwnedSlice(allocator);
}

pub fn reportSemanticTable(allocator: std.mem.Allocator, path: []const u8, source: []const u8, exprs: zx.ir.ExpressionTable, control: zx.ir.ControlTable, functions: zx.ir.FunctionTable, native_modules: zx.ir.NativeModuleTable, types: zx.ir.TypeTable, seen_spans: []const zx.Span, fail_on_findings: bool, stderr: *std.Io.Writer) !usize {
    var count: usize = 0;

    outer: for (try lint.source.collectSemanticShortcuts(allocator, source, exprs, control, functions, native_modules, types)) |w| {
        for (seen_spans) |s| if (s.start == w.span.start and s.end == w.span.end) continue :outer;

        const pos = zx.source.locate(source, w.span.start);

        try write(stderr, path, pos.line, pos.column, w.message, fail_on_findings);

        count += 1;
    }

    return count;
}

pub fn reportGeneratorFile(allocator: std.mem.Allocator, path: []const u8, text: []const u8, stderr: *std.Io.Writer) ![]zx.Span {
    var spans: std.ArrayList(zx.Span) = .empty;

    if (std.mem.endsWith(u8, path, ".zx") and !std.mem.endsWith(u8, path, ".d.zx")) {
        for (try lint.source.collectGeneratorSourceHints(allocator, text)) |w| {
            const loc = zx.source.locate(text, w.span.start);

            try stderr.print("warning[generator]: {s}:{d}:{d}: {s}\n", .{ path, loc.line, loc.column, w.message });
            try spans.append(allocator, w.span);
        }
    }

    return spans.toOwnedSlice(allocator);
}

pub fn reportGeneratorTable(allocator: std.mem.Allocator, path: []const u8, source: []const u8, exprs: zx.ir.ExpressionTable, control: zx.ir.ControlTable, symbols: zx.ir.SymbolTable, types: zx.ir.TypeTable, input_type: u32, output_type: u32, seen_spans: []const zx.Span, stderr: *std.Io.Writer) !usize {
    var count: usize = 0;

    outer: for (try lint.source.collectG1GeneratorCandidates(allocator, source, exprs, control, symbols, types, input_type, output_type)) |w| {
        for (seen_spans) |s| if (s.start == w.span.start and s.end == w.span.end) continue :outer;

        const pos = zx.source.locate(source, w.span.start);

        try stderr.print("warning[generator]: {s}:{d}:{d}: {s}\n", .{ path, pos.line, pos.column, w.message });

        count += 1;
    }

    return count;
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
