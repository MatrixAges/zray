const std = @import("std");
const lint = @import("lint");
const rx = @import("rx");
const rx_analysis = @import("rx_analysis");
const zx = @import("zx");
const format = @import("cli_source").cli_exports.format_shortcut_findings;
const Input = std.meta.Child(@typeInfo(@TypeOf(format)).@"fn".param_types[1].?);

fn report(allocator: std.mem.Allocator, stderr: *std.Io.Writer, path: []const u8, source: []const u8, tag: []const u8, fail: bool, warnings: anytype, seen: []const zx.Span, comptime collect: bool) !if (collect) []zx.Span else usize {
    if (warnings.len == 0) return if (collect) &.{} else 0;

    const items = try allocator.alloc(std.meta.Child(@FieldType(Input, "items")), warnings.len);
    const prior = try allocator.alloc(std.meta.Child(@FieldType(Input, "seen")), seen.len);

    for (items, warnings) |*item, warning| {
        const issue = if (@hasField(@TypeOf(warning), "issue")) warning.issue else warning;

        item.* = .{ .start = issue.span.start, .end = issue.span.end, .message = issue.message };
    }

    for (prior, seen) |*row, span| row.* = .{ .start = span.start, .end = span.end };

    const result = try format(allocator, &.{
        .path = path,
        .source = source,
        .tag = tag,
        .severity = if (fail) "error" else "warning",
        .items = items,
        .seen = prior,
        .collect_spans = collect,
    });

    try stderr.writeAll(result.text);
    if (!collect) return @intCast(result.count);

    const spans = try allocator.alloc(zx.Span, result.spans.len);

    for (spans, result.spans) |*span, row| span.* = .{ .start = @intCast(row.start), .end = @intCast(row.end) };

    return spans;
}

pub fn reportFile(allocator: std.mem.Allocator, path: []const u8, text: []const u8, fail_on_findings: bool, stderr: *std.Io.Writer) ![]zx.Span {
    if (std.mem.endsWith(u8, path, ".zx") and !std.mem.endsWith(u8, path, ".d.zx")) {
        const warnings = try lint.source.collectSourceShortcuts(allocator, text);

        return report(allocator, stderr, path, text, "shortcut", fail_on_findings, warnings, &.{}, true);
    }

    if (!std.mem.endsWith(u8, path, ".rx")) return &.{};

    var parsed = try rx.document.parse(allocator, text, true);

    defer parsed.deinit();

    if (parsed.value != .document) return &.{};

    const warnings = try rx_analysis.expression.collectShortcuts(allocator, rx.document.schemaRoot(&parsed), path);

    return report(allocator, stderr, path, text, "shortcut", fail_on_findings, warnings, &.{}, true);
}

pub fn reportSemanticTable(allocator: std.mem.Allocator, path: []const u8, source: []const u8, exprs: zx.ir.ExpressionTable, control: zx.ir.ControlTable, functions: zx.ir.FunctionTable, native_modules: zx.ir.NativeModuleTable, types: zx.ir.TypeTable, seen_spans: []const zx.Span, fail_on_findings: bool, stderr: *std.Io.Writer) !usize {
    const warnings = try lint.source.collectSemanticShortcuts(allocator, source, exprs, control, functions, native_modules, types);

    return report(allocator, stderr, path, source, "shortcut", fail_on_findings, warnings, seen_spans, false);
}

pub fn reportGeneratorFile(allocator: std.mem.Allocator, path: []const u8, text: []const u8, stderr: *std.Io.Writer) ![]zx.Span {
    if (!std.mem.endsWith(u8, path, ".zx") or std.mem.endsWith(u8, path, ".d.zx")) return &.{};

    const warnings = try lint.source.collectGeneratorSourceHints(allocator, text);

    return report(allocator, stderr, path, text, "generator", false, warnings, &.{}, true);
}

pub fn reportGeneratorTable(allocator: std.mem.Allocator, path: []const u8, source: []const u8, exprs: zx.ir.ExpressionTable, control: zx.ir.ControlTable, symbols: zx.ir.SymbolTable, types: zx.ir.TypeTable, input_type: u32, output_type: u32, seen_spans: []const zx.Span, stderr: *std.Io.Writer) !usize {
    const warnings = try lint.source.collectG1GeneratorCandidates(allocator, source, exprs, control, symbols, types, input_type, output_type);

    return report(allocator, stderr, path, source, "generator", false, warnings, seen_spans, false);
}

pub fn reportPitfallFile(allocator: std.mem.Allocator, path: []const u8, text: []const u8, stderr: *std.Io.Writer) ![]zx.Span {
    if (!std.mem.endsWith(u8, path, ".zx") or std.mem.endsWith(u8, path, ".d.zx")) return &.{};

    const warnings = try lint.source.collectPitfallSourceHints(allocator, path, text);

    return report(allocator, stderr, path, text, "pitfall", false, warnings, &.{}, true);
}

pub fn reportPitfallTable(allocator: std.mem.Allocator, path: []const u8, source: []const u8, exprs: zx.ir.ExpressionTable, control: zx.ir.ControlTable, functions: zx.ir.FunctionTable, native_modules: zx.ir.NativeModuleTable, types: zx.ir.TypeTable, seen_spans: []const zx.Span, stderr: *std.Io.Writer) !usize {
    const warnings = try lint.source.collectPitfallSemanticHints(allocator, source, exprs, control, functions, native_modules, types);

    return report(allocator, stderr, path, source, "pitfall", false, warnings, seen_spans, false);
}

pub fn reportRedundantWiden(allocator: std.mem.Allocator, path: []const u8, source: []const u8, exprs: zx.ir.ExpressionTable, control: zx.ir.ControlTable, symbols: zx.ir.SymbolTable, functions: zx.ir.FunctionTable, native_modules: zx.ir.NativeModuleTable, fail_on_findings: bool, stderr: *std.Io.Writer) !usize {
    const warnings = try lint.source.collectRedundantWidens(allocator, source, exprs, control, symbols, functions, native_modules);

    return report(allocator, stderr, path, source, "redundant-widen", fail_on_findings, warnings, &.{}, false);
}
