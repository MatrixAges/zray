const std = @import("std");
const zx = @import("zx");
const frontend = @import("frontend");
const verified = @import("verified_compile.zig");
pub const ir = zx.ir;
pub const bytes = zx.bytes;
pub const native_lookup = zx.native_lookup;

pub const resolveNative = native_lookup.Resolver(&.{
    @This(),
}).resolve;

pub const parallel = zx.parallel;
pub const input_snapshot = input_generation.Snapshot;
pub const input_fingerprint = input_generation.Fingerprint;
pub const input_generation = @import("inputs/generation.zig");
pub const file_versions = input_generation.FileVersions;
pub const SourceIndex = frontend.SourceIndex;
pub const resident_modules = input_generation.ModuleVersions;
pub const resident_protocol = @import("inputs/resident.zig");
pub const Sha256 = zx.Sha256;
pub const parse = frontend.parse;
pub const ParseResult = frontend.ParseResult;
pub const parseExpression = frontend.parseExpression;
pub const ExpressionParseResult = frontend.ExpressionParseResult;
pub const expressions = frontend.expressions;
pub const loop_copy = @import("genz").zx.loop_copy;
pub const function_analysis = @import("genz").zx.function_analysis;
pub const analyze = frontend.analyze;
pub const Context = frontend.Context;
pub const analyzeWithContext = frontend.analyzeWithContext;
pub const AnalysisResult = frontend.AnalysisResult;
pub const library = @import("library/root.zig");
pub const zig = @import("backends/zig/modules.zig").Backend;
pub const Diagnostic = zx.Diagnostic;
pub const validateIr = frontend.validateIr;
pub const inferEffects = frontend.inferEffects;
pub const ProgramEffects = frontend.ProgramEffects;
pub const unreferenced = frontend.project.unreferenced;
pub const verification = @import("verification/root.zig");
pub const hardware = @import("backends/hardware/root.zig");
pub const profile = zx.profile;

pub const verilog = struct {
    pub fn emit(allocator: std.mem.Allocator, module: hardware.ir.Module, clocked: bool) ![]u8 {
        return emitGraph(allocator, module, clocked);
    }

    pub fn emitCircuit(allocator: std.mem.Allocator, module: hardware.Circuit, clocked: bool) ![]u8 {
        return emitGraph(allocator, module, clocked);
    }
    fn emitGraph(owner: std.mem.Allocator, module: anytype, clocked: bool) ![]u8 {
        var scratch: std.heap.ArenaAllocator = .init(owner);

        defer scratch.deinit();

        const allocator = scratch.allocator();
        var view: hardware.GraphView = undefined;

        try view.init(allocator, module);

        const render = zx.facade.OperationWith(@import("generated_execution_compiler_facade"), "RenderVerilog", "render_verilog", .{ .wrap_out = true });
        const scan = view.scan();

        const text = render.executeCanonical(allocator, .{ .circuit = scan, .clocked = clocked, .module_name = null, .skid_buffer = null, .multi_cycle_div = null }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => unreachable,
        };

        return owner.dupe(u8, text orelse return error.InvalidHardwareIr);
    }
};

pub const compileProjectVerified = verified.compile;
pub const emitProgramVerified = verified.emit;
pub const emitLibraryVerified = verified.emitLibrary;
pub const emitModulesVerified = verified.emitModules;
pub const compileProjectModulesVerified = verified.compileModules;
pub const CompileOptions = verified.Options;

pub const Result = union(enum) {
    source: []u8,
    diagnostic: Diagnostic,
    pub fn deinit(self: Result, allocator: std.mem.Allocator) void {
        switch (self) {
            .source => |source| allocator.free(source),
            .diagnostic => |issue| issue.deinit(),
        }
    }
};

pub const MultiResult = union(enum) {
    source: []u8,
    diagnostics: []Diagnostic,
    pub fn deinit(self: MultiResult, allocator: std.mem.Allocator) void {
        switch (self) {
            .source => |source| allocator.free(source),
            .diagnostics => |issues| {
                for (issues) |issue| issue.deinit();

                allocator.free(issues);
            },
        }
    }
};

pub fn compile(allocator: std.mem.Allocator, source: []const u8, file_name: []const u8) zx.HostError!Result {
    return compileWithContext(allocator, source, file_name, .{});
}

pub fn compileWithContext(allocator: std.mem.Allocator, source: []const u8, file_name: []const u8, context: Context) zx.HostError!Result {
    var parsed = try frontend.parseAnalysisModule(allocator, source, file_name);

    defer parsed.deinit();

    if (parsed.diagnostic()) |issue| return .{ .diagnostic = try issue.clone(allocator) };
    if (try parsed.check(allocator)) |issue| return .{ .diagnostic = issue };

    var analyzed = try frontend.analyzeModule(allocator, &parsed, context);

    defer analyzed.deinit();

    return switch (analyzed.value) {
        .diagnostic => |issue| .{ .diagnostic = try issue.clone(allocator) },
        .ir => |program| .{ .source = zig.emit(allocator, program) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InternalOverflow => return .{ .diagnostic = .{ .code = .contract, .span = .{ .start = 0, .end = 0 }, .message = "internal compiler error: integer overflow during code generation" } },
            error.InvalidIr => return .{ .diagnostic = .{ .code = .contract, .span = .{ .start = 0, .end = 0 }, .message = "internal compiler error: generated invalid IR" } },
            error.NativeRequiresBundle => return .{ .diagnostic = .{ .code = .module, .span = .{ .start = 0, .end = 0 }, .message = "native modules require shared type output; use analyzeProject with zig.emitBundle" } },
            error.UnverifiedContracts => return .{ .diagnostic = .{ .code = .contract, .span = .{ .start = 0, .end = 0 }, .message = "formal contract verification is required before code generation" } },
        } },
    };
}

pub fn checkAndFormatSource(allocator: std.mem.Allocator, source: []const u8, file_name: []const u8) zx.HostError!Result {
    return checkAndFormatSourceImpl(allocator, source, file_name, false);
}

pub fn lintAndFormatSource(allocator: std.mem.Allocator, source: []const u8, file_name: []const u8) zx.HostError!Result {
    return checkAndFormatSourceImpl(allocator, source, file_name, true);
}

pub fn lintAndFormatAll(allocator: std.mem.Allocator, source: []const u8, file_name: []const u8) zx.HostError!MultiResult {
    if (std.mem.endsWith(u8, file_name, ".d.zx")) {
        return switch (try frontend.formatNative(allocator, source)) {
            .diagnostic => |issue| block: {
                errdefer issue.deinit();

                const res = try allocator.alloc(Diagnostic, 1);
                res[0] = issue;

                break :block .{ .diagnostics = res };
            },
            .source => |formatted| block: {
                if (formatted.first_change) |span| {
                    allocator.free(formatted.text);

                    const res = try allocator.alloc(Diagnostic, 1);

                    res[0] = .{
                        .code = .style,
                        .span = span,
                        .message = "enum declarations must use one member per line; run zxc format",
                    };

                    break :block .{ .diagnostics = res };
                }

                break :block .{ .source = formatted.text };
            },
        };
    }

    var parsed = try frontend.parseModule(allocator, source, file_name);

    defer parsed.deinit();

    if (parsed.diagnostic()) |issue| {
        const res = try allocator.alloc(Diagnostic, 1);

        errdefer allocator.free(res);

        res[0] = try issue.clone(allocator);

        return .{ .diagnostics = res };
    }

    if (std.mem.eql(u8, std.fs.path.basename(file_name), "index.zx")) {
        if (parsed.checkBarrel()) |issue| {
            const res = try allocator.alloc(Diagnostic, 1);

            errdefer allocator.free(res);

            res[0] = try issue.clone(allocator);

            return .{ .diagnostics = res };
        }
    }

    const issues = try parsed.checkAll(allocator);

    if (issues.len != 0) return .{ .diagnostics = issues };

    return .{ .source = try parsed.format(allocator) };
}

fn checkAndFormatSourceImpl(allocator: std.mem.Allocator, source: []const u8, file_name: []const u8, check_spacing: bool) zx.HostError!Result {
    if (std.mem.endsWith(u8, file_name, ".d.zx")) {
        return switch (try frontend.formatNative(allocator, source)) {
            .diagnostic => |issue| .{ .diagnostic = issue },
            .source => |formatted| block: {
                if (formatted.first_change) |span| {
                    allocator.free(formatted.text);

                    break :block .{ .diagnostic = .{
                        .code = .style,
                        .span = span,
                        .message = "enum declarations must use one member per line; run zxc format",
                    } };
                }

                break :block .{ .source = formatted.text };
            },
        };
    }

    var parsed = try frontend.parseModule(allocator, source, file_name);

    defer parsed.deinit();

    if (parsed.diagnostic()) |issue| return .{ .diagnostic = try issue.clone(allocator) };

    if (std.mem.eql(u8, std.fs.path.basename(file_name), "index.zx")) {
        if (parsed.checkBarrel()) |issue| return .{ .diagnostic = issue };
    }

    const style_issue = if (check_spacing) try parsed.check(allocator) else try parsed.checkStyle(allocator);

    if (style_issue) |issue| return .{ .diagnostic = try issue.clone(allocator) };

    return .{ .source = try parsed.format(allocator) };
}

pub fn privateFunctionCount(allocator: std.mem.Allocator, source: []const u8, file_name: []const u8) zx.HostError!usize {
    if (!std.mem.endsWith(u8, file_name, ".zx") or std.mem.endsWith(u8, file_name, ".d.zx")) return 0;

    var parsed = try frontend.parseModule(allocator, source, file_name);

    defer parsed.deinit();

    return parsed.privateFunctionCount();
}

pub fn format(allocator: std.mem.Allocator, source: []const u8, file_name: []const u8) zx.HostError!Result {
    if (std.mem.endsWith(u8, file_name, ".d.zx")) {
        return switch (try frontend.formatNative(allocator, source)) {
            .source => |formatted| .{ .source = formatted.text },
            .diagnostic => |issue| .{ .diagnostic = issue },
        };
    }

    if (std.mem.endsWith(u8, file_name, ".rx")) {
        return switch (try frontend.formatXmlText(allocator, source)) {
            .source => |formatted| .{ .source = formatted },
            .diagnostic => |issue| .{ .diagnostic = issue },
        };
    }

    var parsed = try frontend.parseModule(allocator, source, file_name);

    defer parsed.deinit();

    if (parsed.diagnostic()) |issue| return .{ .diagnostic = try issue.clone(allocator) };

    return .{ .source = try parsed.format(allocator) };
}

pub const project = frontend.project;

pub fn analyzeProject(allocator: std.mem.Allocator, sources: []const project.Source, options: project.Options) zx.HostError!AnalysisResult {
    var cache = project.ParseCache{ .allocator = allocator };

    defer cache.deinit();

    return analyzeProjectWithCache(allocator, sources, options, &cache);
}

pub fn analyzeProjectWithCache(allocator: std.mem.Allocator, sources: []const project.Source, options: project.Options, cache: *project.ParseCache) zx.HostError!AnalysisResult {
    if (try checkProjectSources(allocator, sources, options, cache)) |issue| return analysisDiagnostic(allocator, issue);

    return project.analyzeWithCache(allocator, sources, options, cache);
}

pub fn analyzeProjectIncremental(allocator: std.mem.Allocator, sources: []const project.Source, options: project.Options, cache: *project.SemanticCache) zx.HostError!AnalysisResult {
    if (try checkProjectSources(allocator, sources, options, &cache.parse_cache)) |issue| return analysisDiagnostic(allocator, issue);

    return project.analyzeIncremental(allocator, sources, options, cache);
}

fn analysisDiagnostic(allocator: std.mem.Allocator, issue: Diagnostic) std.mem.Allocator.Error!AnalysisResult {
    defer issue.deinit();

    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    var owned = issue;
    owned.message = try arena.allocator().dupe(u8, issue.message);
    owned.message_allocator = null;

    return .{ .arena = arena, .value = .{ .diagnostic = owned } };
}

fn checkProjectSources(allocator: std.mem.Allocator, sources: []const project.Source, options: project.Options, cache: *project.ParseCache) zx.HostError!?Diagnostic {
    for (sources, 0..) |source, index| {
        const path = try std.fs.path.resolve(allocator, &.{ options.root_dir, source.path });

        defer allocator.free(path);

        const parsed = try cache.getModule(source.source, path);
        var issue = try parsed.check(allocator);

        if (issue) |*diagnostic| {
            if (source.template_origins.len != 0) {
                const previous = diagnostic.*;
                diagnostic.* = try project.resources.diagnostic(allocator, source, previous);

                if (diagnostic.message.ptr != previous.message.ptr) {
                    previous.deinit();

                    diagnostic.message_allocator = allocator;
                }
            }

            diagnostic.source_index = index;

            return diagnostic.*;
        }
    }

    return null;
}

pub fn compileProject(allocator: std.mem.Allocator, sources: []const project.Source, options: project.Options) zx.HostError!Result {
    var analyzed = try analyzeProject(allocator, sources, options);

    defer analyzed.deinit();

    return switch (analyzed.value) {
        .diagnostic => |issue| .{ .diagnostic = try issue.clone(allocator) },
        .ir => |program| .{ .source = zig.emit(allocator, program) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InternalOverflow => return .{ .diagnostic = .{ .code = .contract, .span = .{ .start = 0, .end = 0 }, .message = "internal compiler error: integer overflow during code generation" } },
            error.InvalidIr => return .{ .diagnostic = .{ .code = .contract, .span = .{ .start = 0, .end = 0 }, .message = "invalid project IR" } },
            error.NativeRequiresBundle => return .{ .diagnostic = .{ .code = .module, .span = .{ .start = 0, .end = 0 }, .message = "native modules require shared type output; use analyzeProject with zig.emitBundle" } },
            error.UnverifiedContracts => return .{ .diagnostic = .{ .code = .contract, .span = .{ .start = 0, .end = 0 }, .message = "formal contract verification is required before code generation" } },
        } },
    };
}
