const std = @import("std");
const allocation_testing = @import("allocation_testing");
const compiler = @import("compiler");
const Code = @FieldType(compiler.Diagnostic, "code");

const sample_main =
    \\import sample from "zig:sample"
    \\
    \\export type Input = u64
    \\
    \\export type Output = u64
    \\
    \\export default function (in: Input): Output {
    \\    return sample.apply(in)
    \\}
    \\
;

const mixed_decl =
    \\export type Value = u64
    \\
    \\export declare intrinsic createState
    \\export declare intrinsic useState
    \\export declare function apply(input: Value): Value
    \\
;

const only_intrinsic_decl =
    \\export declare intrinsic createState
    \\export declare intrinsic useState
    \\
;

const only_intrinsic_main =
    \\import s from "zig:stateonly"
    \\
    \\export type Input = u64
    \\
    \\export type Output = u64
    \\
    \\export default function (in: Input): Output {
    \\    return in
    \\}
    \\
;

fn analyzeSample(allocator: std.mem.Allocator, declaration: []const u8, expected: ?Code) !void {
    var result = try compiler.project.analyze(allocator, &.{.{ .path = "main.zx", .source = sample_main }}, .{
        .entry = "main.zx",
        .root_dir = "/project",
        .native_interfaces = &.{.{ .specifier = "zig:sample", .path = "sample.d.zx", .source = declaration, .module = "sample" }},
    });

    defer result.deinit();

    if (expected) |code| {
        if (result.value != .diagnostic) {
            std.debug.print("expected diagnostic ({s}), but succeeded\n", .{@tagName(code)});

            return error.TestExpectedDiagnostic;
        }

        try std.testing.expectEqual(code, result.value.diagnostic.code);
        try std.testing.expect(std.mem.startsWith(u8, result.value.diagnostic.message, "sample.d.zx:"));
    } else {
        if (result.value == .diagnostic) {
            std.debug.print(
                "unexpected diagnostic ({s}): {s}\n",
                .{ @tagName(result.value.diagnostic.code), result.value.diagnostic.message },
            );
        }

        try std.testing.expect(result.value == .ir);
        try std.testing.expect(try compiler.validateIr(allocator, result.value.ir) == null);
        try std.testing.expectEqual(@as(usize, 1), result.value.ir.functions.count());
    }
}

test "std:state is registered in standard interfaces and parses with zero runtime functions" {
    const allocator = std.testing.allocator;
    var found: ?[]const u8 = null;

    for (compiler.project.standard) |mod| {
        if (std.mem.eql(u8, mod.specifier, "std:state")) {
            found = mod.source;

            try std.testing.expectEqualStrings("std/interfaces/state.d.zx", mod.path);
            try std.testing.expectEqualStrings("zxc_standard", mod.module);
        }
    }

    const state_source = found orelse return error.MissingStdStateInterface;

    try std.testing.expect(std.mem.indexOf(u8, state_source, "export declare intrinsic createState") != null);
    try std.testing.expect(std.mem.indexOf(u8, state_source, "export declare intrinsic useEmit") != null);

    // Intrinsic-only interfaces do not expose a default callable namespace binding; named imports come in S0a-2.
    const std_state_main =
        \\import state from "std:state"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in
        \\}
        \\
    ;

    var ns_res = try compiler.project.analyze(allocator, &.{.{ .path = "main.zx", .source = std_state_main }}, .{
        .entry = "main.zx",
        .root_dir = "/project",
    });

    defer ns_res.deinit();

    try std.testing.expect(ns_res.value == .diagnostic);
    try std.testing.expectEqual(Code.module, ns_res.value.diagnostic.code);
    try std.testing.expect(std.mem.indexOf(u8, ns_res.value.diagnostic.message, "callable exports") != null);

    const combined = try std.fmt.allocPrint(allocator, "{s}\nexport declare function apply(input: u64): u64\n", .{state_source});

    defer allocator.free(combined);

    try analyzeSample(allocator, combined, null);
}

test "native interface accepts export declare intrinsic alongside types and functions" {
    try analyzeSample(std.testing.allocator, mixed_decl, null);

    var res = try compiler.project.analyze(std.testing.allocator, &.{.{ .path = "main.zx", .source = only_intrinsic_main }}, .{
        .entry = "main.zx",
        .root_dir = "/project",
        .native_interfaces = &.{.{ .specifier = "zig:stateonly", .path = "stateonly.d.zx", .source = only_intrinsic_decl, .module = "stateonly" }},
    });

    defer res.deinit();

    try std.testing.expect(res.value == .diagnostic);
    try std.testing.expectEqual(Code.module, res.value.diagnostic.code);
    try std.testing.expect(std.mem.indexOf(u8, res.value.diagnostic.message, "callable exports") != null);
}

test "native declaration diagnostics reject malformed or duplicate intrinsic declarations" {
    const cases = [_]struct { source: []const u8, code: Code }{
        .{ .source = "export declare intrinsic BadName\n", .code = .naming },
        .{ .source = "export declare intrinsic createState\nexport declare intrinsic createState\n", .code = .name },
        .{ .source = "export declare function apply(x: u64): u64\nexport declare intrinsic apply\n", .code = .name },
        .{ .source = "export declare intrinsic apply\nexport declare function apply(x: u64): u64\n", .code = .name },
        .{ .source = "export declare intrinsic createState;", .code = .syntax },
        .{ .source = "export declare intrinsic\n", .code = .syntax },
        .{ .source = "export declare intrinsic createState\nexport type Later = u64\n", .code = .contract },
    };

    for (cases) |case| try analyzeSample(std.testing.allocator, case.source, case.code);
}

test "native intrinsic interface releases every failed allocation" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, analyzeSample, .{ mixed_decl, @as(?Code, null) });
}

fn analyzeStdStateNamed(allocator: std.mem.Allocator, _: u8) !void {
    const named_main =
        \\import { createState, useState, useDispatch as useStateDispatch } from "std:state"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in
        \\}
        \\
    ;

    var res = try compiler.project.analyze(allocator, &.{.{ .path = "main.zx", .source = named_main }}, .{
        .entry = "main.zx",
        .root_dir = "/project",
    });

    defer res.deinit();

    if (res.value == .diagnostic) {
        std.debug.print(
            "unexpected std:state named import diagnostic ({s}): {s}\n",
            .{ @tagName(res.value.diagnostic.code), res.value.diagnostic.message },
        );
    }

    try std.testing.expect(res.value == .ir);
    try std.testing.expect(try compiler.validateIr(allocator, res.value.ir) == null);
    try std.testing.expectEqual(@as(usize, 0), res.value.ir.functions.count());
}

test "std:state supports named intrinsic imports and aliases" {
    try analyzeStdStateNamed(std.testing.allocator, 0);
}

test "std:state named intrinsics survive three SemanticCache passes" {
    const allocator = std.testing.allocator;
    var cache = compiler.project.SemanticCache.init(allocator);

    defer cache.deinit();

    const main_v1 =
        \\import { createState, useState, useDispatch as useStateDispatch } from "std:state"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in + 1
        \\}
        \\
    ;
    const main_v2 =
        \\import { createState, useState, useDispatch as useStateDispatch } from "std:state"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in + 2
        \\}
        \\
    ;
    const main_v3 =
        \\import { createState, useState, useDispatch as useStateDispatch } from "std:state"
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return in + 3
        \\}
        \\
    ;

    var first = try compiler.project.analyzeIncremental(allocator, &.{.{ .path = "main.zx", .source = main_v1 }}, .{
        .entry = "main.zx",
        .root_dir = "/project",
    }, &cache);

    defer first.deinit();

    try std.testing.expect(first.value == .ir);
    try std.testing.expectEqual(@as(usize, 0), first.value.ir.functions.count());
    try std.testing.expectEqual(@as(usize, 1), cache.native.analyzed);
    try std.testing.expectEqual(@as(usize, 0), cache.native.reused);

    var second = try compiler.project.analyzeIncremental(allocator, &.{.{ .path = "main.zx", .source = main_v2 }}, .{
        .entry = "main.zx",
        .root_dir = "/project",
    }, &cache);

    defer second.deinit();

    try std.testing.expect(second.value == .ir);
    try std.testing.expectEqual(@as(usize, 0), second.value.ir.functions.count());
    try std.testing.expectEqual(@as(usize, 1), cache.native.analyzed);
    try std.testing.expectEqual(@as(usize, 1), cache.native.reused);

    var third = try compiler.project.analyzeIncremental(allocator, &.{.{ .path = "main.zx", .source = main_v3 }}, .{
        .entry = "main.zx",
        .root_dir = "/project",
    }, &cache);

    defer third.deinit();

    try std.testing.expect(third.value == .ir);
    try std.testing.expectEqual(@as(usize, 0), third.value.ir.functions.count());
    try std.testing.expectEqual(@as(usize, 1), cache.native.analyzed);
    try std.testing.expectEqual(@as(usize, 2), cache.native.reused);
}

test "std:state diagnostics reject missing names, cross-module leak, and expression calls" {
    const allocator = std.testing.allocator;

    const cases = [_]struct { source: []const u8, code: Code, fragment: []const u8 }{
        .{
            .source =
            \\import { notAnIntrinsic } from "std:state"
            \\export type Input = u64
            \\export type Output = u64
            \\export default function (in: Input): Output { return in }
            ,
            .code = .module,
            .fragment = "native",
        },
        .{
            .source =
            \\import { createState } from "std:utils"
            \\export type Input = u64
            \\export type Output = u64
            \\export default function (in: Input): Output { return in }
            ,
            .code = .module,
            .fragment = "native",
        },
        .{
            .source =
            \\import { createState } from "std:state"
            \\export type Input = u64
            \\export type Output = u64
            \\export default function (in: Input): Output { return createState(in) }
            ,
            .code = .contract,
            .fragment = "state intrinsic is not valid in this context",
        },
    };

    for (cases) |case| {
        var res = try compiler.project.analyze(allocator, &.{.{ .path = "main.zx", .source = case.source }}, .{
            .entry = "main.zx",
            .root_dir = "/project",
        });

        defer res.deinit();

        try std.testing.expect(res.value == .diagnostic);
        try std.testing.expectEqual(case.code, res.value.diagnostic.code);
        try std.testing.expect(std.mem.indexOf(u8, res.value.diagnostic.message, case.fragment) != null);
    }
}

test "std:state named import releases every failed allocation" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, analyzeStdStateNamed, .{@as(u8, 0)});
}
