const std = @import("std");
const compiler = @import("compiler");
const zx = @import("zx");
const Export = @import("../../../package/manifest/model.zig").Export;
const Text = @import("../../sources/text.zig");
const Libraries = @import("../inputs.zig");
const analysis = @import("../analyze.zig");
const state = @import("publication_host").effects.state;
const abi = @import("cli_abi").layouts.@"zig:library_workflow_host";

pub const State = struct {
    allocator: std.mem.Allocator,
    options: *const analysis.Options,
    result: ?analysis.Result = null,
    count: usize = 0,
    cache: *compiler.project.ParseCache = undefined,
    libraries: ?Libraries = null,
    texts: ?Text.Cache = null,
    active: ?compiler.project.Options = null,
    detected: []const compiler.project.Source = &.{},
    pub fn deinit(self: *State) void {
        if (self.texts) |*texts| texts.deinit();
        if (self.libraries) |*libraries| libraries.deinit();

        if (self.result) |*result| {
            result.modules = result.modules[0..self.count];

            result.deinit();
        }
    }

    pub fn take(self: *State) analysis.Result {
        const result = self.result.?;
        self.result = null;

        return result;
    }
    fn memory(self: *State) std.mem.Allocator {
        return self.result.?.arena.allocator();
    }

    fn exports(self: *const State) []const Export {
        return self.options.loaded.config.exports;
    }
};

pub fn loadCompiledLibrary(handle: *const anyopaque) anyerror!void {
    const self = state(State, handle);

    self.result = try @import("../compiled.zig").load(self.allocator, self.options.*);
}

pub fn beginLibraryAnalysis(handle: *const anyopaque) anyerror!void {
    const self = state(State, handle);
    const allocator = self.allocator;
    const arena = try allocator.create(std.heap.ArenaAllocator);
    arena.* = .init(allocator);
    self.result = .{ .arena = arena, .modules = &.{} };

    const owned = arena.allocator();

    self.result.?.modules = try owned.alloc(analysis.Module, self.exports().len);

    self.cache = self.options.parse_cache orelse local: {
        const cache = try owned.create(compiler.project.ParseCache);
        cache.* = .{ .allocator = allocator, .keeps_replaced = true };
        self.result.?.parse_cache = cache;

        break :local cache;
    };

    self.libraries = .{ .allocator = owned };
    self.texts = .{ .allocator = owned };
}

pub fn readLibraryDependencies(handle: *const anyopaque, path: []const u8) anyerror!bool {
    const self = state(State, handle);
    var project = self.options.loaded.project;
    project.entry = try self.memory().dupe(u8, path);

    const options = self.options;
    const stored = try @import("../../sources.zig").readLibrary(options.io, self.memory(), project, self.cache, options.inputs, &self.libraries.?, &self.texts.?);

    project.compiled_libraries = self.libraries.?.libraries.items;
    self.active = project;
    self.detected = stored.sources;

    return stored.has_rx;
}

pub fn inferLibraryRx(handle: *const anyopaque, row: u64, name: []const u8, path: []const u8) anyerror!*const abi.Inference {
    const self = state(State, handle);
    const options = self.options;

    const project = self.active orelse direct: {
        var direct = options.loaded.project;

        direct.entry = try self.memory().dupe(u8, path);

        break :direct direct;
    };

    self.active = null;

    const prepared = (try @import("../../rx/analyze.zig").run(self.memory(), .{
        .io = options.io,
        .project = project,
        .writer = options.writer,
        .parse_cache = self.cache,
        .inputs = options.inputs,
        .exports = &.{.{ .name = name, .path = project.entry }},
        .texts = &self.texts.?,
    })) orelse return &.{ .valid = false, .issue = null };

    return append(self, row, .{
        .name = name,
        .analysis = prepared.analysis,
        .sources = prepared.sources,
        .store_definitions = prepared.store_definitions,
    });
}

pub fn inferLibraryZx(handle: *const anyopaque, row: u64, name: []const u8) anyerror!*const abi.Inference {
    const self = state(State, handle);
    const inferred = try compiler.analyzeProjectWithCache(self.memory(), self.detected, self.active.?, self.cache);

    self.active = null;

    return append(self, row, .{ .name = name, .analysis = inferred, .sources = self.detected });
}

fn append(self: *State, row: u64, value: analysis.Module) !*const abi.Inference {
    const module = &self.result.?.modules[@intCast(row)];
    const allocator = self.memory();

    module.* = value;
    self.count += 1;
    module.name = try allocator.dupe(u8, value.name);

    if (module.analysis.value != .diagnostic) return &.{ .valid = true, .issue = null };

    const issue = module.analysis.value.diagnostic;
    const source = module.sources[issue.source_index orelse 0];
    const location = zx.source.locate(source.original orelse source.source, issue.span.start);
    const diagnostic = try allocator.create(abi.AnalysisIssue);
    const outcome = try allocator.create(abi.Inference);

    diagnostic.* = .{
        .path = source.path,
        .line = location.line,
        .column = location.column,
        .code = @tagName(issue.code),
        .message = issue.message,
    };

    outcome.* = .{ .valid = false, .issue = diagnostic };

    return outcome;
}
