const std = @import("std");
pub const compiler = @import("compiler");
const source = @import("record_fixture");
pub const Bundle = compiler.zig.ModuleBundle;

const main =
    \\import helper from "./helper"
    \\import { Mode } from "./shared"
    \\import unused from "./unused"
    \\
    \\export type Input = u64
    \\export type Output = u64
    \\
    \\export default function (in: Input): Output {
    \\    return in + helper()
    \\}
;

// Void input keeps this helper out of the inline plan.
const helper =
    \\import type {{ Count }} from "./shared"
    \\
    \\export type Input = void
    \\export type Output = Count
    \\
    \\export default function (in: Input): Output {{
    \\    return {d}
    \\}}
;

const helper_signature_changed =
    \\import type { Count } from "./shared"
    \\
    \\export type Input = void
    \\export type Output = u32
    \\
    \\export default function (in: Input): Output {
    \\    const marker: Count = 1
    \\
    \\    return marker == 1 ? 1 : 2
    \\}
;

pub fn analyze(allocator: std.mem.Allocator, changed: bool) !compiler.AnalysisResult {
    var sources = source.sources;
    sources[0].source = main;
    sources[3].source = if (changed) std.fmt.comptimePrint(helper, .{2}) else std.fmt.comptimePrint(helper, .{1});
    var result = try compiler.project.analyze(allocator, &sources, .{ .entry = "main.zx", .root_dir = "/project" });

    errdefer result.deinit();

    try source.check(result);

    return result;
}

pub fn analyzeSignatureEdit(allocator: std.mem.Allocator) !compiler.AnalysisResult {
    var sources = source.sources;
    sources[0].source = main;
    sources[3].source = helper_signature_changed;

    var result = try compiler.project.analyze(allocator, &sources, .{ .entry = "main.zx", .root_dir = "/project" });

    errdefer result.deinit();

    try source.check(result);

    return result;
}

pub fn helperFunctionId(analysis: compiler.AnalysisResult) !compiler.ir.FunctionId {
    for (analysis.value.ir.functions.files, 0..) |file_name, index| {
        if (std.mem.endsWith(u8, file_name, "helper.zx")) return @enumFromInt(@as(u32, @intCast(index)));
    }

    return error.MissingHelperFunction;
}

pub fn same(left: Bundle, right: Bundle) !void {
    try std.testing.expectEqualStrings(left.types, right.types);
    try sameFile(left.entry, right.entry);
    try std.testing.expectEqual(left.modules.len, right.modules.len);
    for (left.modules, right.modules) |a, b| try sameFile(a, b);
}

pub fn sameFile(left: compiler.zig.ModuleFile, right: compiler.zig.ModuleFile) !void {
    try std.testing.expectEqualStrings(left.name, right.name);
    try std.testing.expectEqualStrings(left.source, right.source);
    try std.testing.expectEqual(left.imports.len, right.imports.len);
    for (left.imports, right.imports) |a, b| try std.testing.expectEqualStrings(a, b);
}
