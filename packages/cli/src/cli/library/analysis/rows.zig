const std = @import("std");
const compiler = @import("compiler");
const zx = @import("zx");
const Export = @import("../../../package/manifest/model.zig").Export;
const Text = @import("../../sources/text.zig");
const Libraries = @import("../inputs.zig");
const analysis = @import("../analyze.zig");
const state = @import("publication_host").effects.state;
const abi = @import("cli_abi").layouts.@"zig:library_workflow_host";
const constants = @import("cli_source").library_publication_constants.@"zx.constants";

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

pub fn loadCompiledLibrary(handle: *const anyopaque, selected: *const abi.CompiledSelection) anyerror!void {
    const self = state(State, handle);

    self.result = try loadCompiled(self.allocator, self.options.*, selected);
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

    const prepared = (try @import("../../rx/preparation/project.zig").run(self.memory(), .{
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

fn loadCompiled(allocator: std.mem.Allocator, options: analysis.Options, selected: *const abi.CompiledSelection) !analysis.Result {
    const arena = try allocator.create(std.heap.ArenaAllocator);
    arena.* = std.heap.ArenaAllocator.init(allocator);

    errdefer {
        arena.deinit();
        allocator.destroy(arena);
    }

    const owned = arena.allocator();
    const project = options.loaded.project;
    const config = options.loaded.config;
    const path = try std.fs.path.resolve(owned, &.{ project.root_dir, config.library.? });

    var decoded = try @import("../artifact.zig").open(options.backing, .{
        .io = options.io,
        .path = path,
        .scopes = project.package_scopes,
        .inputs = options.inputs,
    });

    defer decoded.deinit();

    if (!selected.valid) return error.InvalidCompiledExport;

    const exports = try owned.alloc(compiler.library.PublicReference, selected.references.len);

    for (selected.references, exports) |item, *slot| {
        slot.* = .{ .name = item.name, .module = item.module };
    }

    const legacy_single = selected.legacy and try legacySingle(owned, options);

    const library = try compiler.library.load(allocator, .{
        .instance = project.root_dir,
        .artifact = path,
        .program = decoded.program,
        .exports = decoded.exports,
        .nominal_types = decoded.nominal_types,
        .store_initializers = decoded.store_initializers,
    }, exports);

    return .{ .arena = arena, .modules = &.{}, .compiled = library, .legacy_single = legacy_single };
}

fn legacySingle(allocator: std.mem.Allocator, options: analysis.Options) !bool {
    const path = try std.fs.path.resolve(allocator, &.{ options.loaded.project.root_dir, constants.inventory_name });

    if (options.inputs) |inputs| try inputs.add(options.io, path);

    @import("../../../package/source.zig").validateWithInputs(options.io, allocator, path, options.loaded.project.package_scopes, options.inputs) catch |err| switch (err) {
        error.FileNotFound => return false,
        else => return err,
    };

    const bytes = std.Io.Dir.cwd().readFileAlloc(options.io, path, options.backing, .limited(constants.inventory_limit)) catch |err| switch (err) {
        error.FileNotFound => return false,
        else => return err,
    };

    defer options.backing.free(bytes);

    if (options.inputs) |inputs| try inputs.record(options.io, path, bytes);

    const Metadata = struct { public_modules: []const struct { name: []const u8, path: []const u8 } = &.{} };
    var scratch = std.heap.ArenaAllocator.init(options.backing);

    defer scratch.deinit();

    const metadata = try std.json.parseFromSliceLeaky(Metadata, scratch.allocator(), bytes, .{ .ignore_unknown_fields = true });
    const modules = metadata.public_modules;
    const layout = @import("cli_source").library_legacy_output;
    const Legacy = std.meta.Child(layout.Input);

    const facade: Legacy = .{
        .count = modules.len,
        .name = if (modules.len == 0) null else modules[0].name,
        .path = if (modules.len == 0) null else modules[0].path,
        .form = .Facade,
    };

    var fixed = std.heap.FixedBufferAllocator.init(&.{});

    return zx.columns.invoke(layout.executeValue, fixed.allocator(), &facade) catch unreachable;
}
