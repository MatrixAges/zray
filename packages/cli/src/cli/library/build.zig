const std = @import("std");
const compiler = @import("compiler");
const Compile = @import("../compilation/state.zig");
const Compilation = @import("../compilation/state.zig").State;
const Loaded = @import("../project.zig").Loaded;
const Export = @import("../../package/manifest/model.zig").Export;
const analysis = @import("analyze.zig");
const installation = @import("toolchain_cache");

pub const Build = struct {
    configured: Loaded,
    fallback: [1]Export = undefined,
    analyzed: ?analysis.Result = null,
    library: ?compiler.library.Result = null,
    sources: std.ArrayList(compiler.project.Source) = .empty,
    bundle: ?compiler.zig.LibraryBundle = null,
    native: Loaded = undefined,
    staging: ?[]const u8 = null,
    managed_paths: []const []const u8 = &.{},
    pub fn deinit(self: *Build, context: *const Compile.Context) void {
        if (self.staging) |path| std.Io.Dir.cwd().deleteTree(context.io, path) catch {};
        if (self.bundle) |*bundle| bundle.deinit();

        self.sources.deinit(context.allocator);

        if (self.library) |*library| library.deinit();
        if (self.analyzed) |*result| result.deinit();
    }
};

pub fn analyzeLibraryBuild(self: *Compilation, entry: ?[]const u8) !bool {
    const context = &self.context;
    const build = &self.library_build.?;
    const parses = if (context.watch) |attempt| attempt.parse_cache else null;

    if (entry) |path| {
        build.fallback = .{.{ .path = ".", .source = path }};
        build.configured.config.exports = &build.fallback;
    }

    build.analyzed = try analysis.run(context.allocator, .{
        .io = context.io,
        .backing = context.backing,
        .loaded = build.configured,
        .writer = context.stderr,
        .inputs = self.inputs().?,
        .parse_cache = parses,
        .preserve_zig_entry = true,
    });

    return build.analyzed != null;
}

pub fn linkLibraryBuild(self: *Compilation) !void {
    const build = &self.library_build.?;

    build.library = try build.analyzed.?.link(self.context.allocator);
}

pub fn collectBuildSources(self: *Compilation) !void {
    const build = &self.library_build.?;

    build.sources = try build.analyzed.?.collectSources(self.context.allocator);
}

pub fn generateLibraryBundle(self: *Compilation) !bool {
    const context = &self.context;
    const build = &self.library_build.?;

    const emitted = try compiler.emitLibraryVerified(context.allocator, .{
        .io = context.io,
        .sources = build.sources.items,
        .project = self.loaded.project,
        .generation_cache = if (context.options.cache) &self.generation.? else null,
        .solver = context.options.solver,
        .verification_allocator = std.heap.page_allocator,
        .writer = context.stderr,
    }, &build.library.?);

    switch (emitted) {
        .bundle => |bundle| build.bundle = bundle,
        .diagnostic => |issue| {
            defer issue.deinit();

            try context.stderr.print("{s}: {t}: {s}\n", .{ context.options.input, issue.code, issue.message });

            return false;
        },
    }

    return true;
}

pub fn resolveLibraryToolchain(self: *Compilation) !void {
    const context = &self.context;

    self.paths = try installation.resolve(context.io, context.allocator, context.environment);
}

pub fn resolveLibraryNativeProject(self: *Compilation) !void {
    const build = &self.library_build.?;
    var publication = self.loaded;

    if (build.analyzed.?.legacy_single) publication.config.exports = &.{};

    build.native = try @import("../standard.zig").resolve(self.context.allocator, publication, build.bundle.?.native_modules.import_names, self.paths.standard, &.{});
}

pub fn createLibraryStaging(self: *Compilation) !void {
    const context = &self.context;

    var random: [16]u8 = undefined;

    std.Io.random(context.io, &random);

    const name = std.fmt.bytesToHex(random, .lower);
    const path = try std.fs.path.resolve(context.allocator, &.{ self.inputs().?.cwd, ".zxc", "build", "library", &name });

    try std.Io.Dir.cwd().createDirPath(context.io, path);

    self.library_build.?.staging = path;
}

pub fn stageLibraryBuild(self: *Compilation) !void {
    const context = &self.context;
    const build = &self.library_build.?;

    build.managed_paths = try @import("publish.zig").write(.{
        .io = context.io,
        .allocator = context.allocator,
        .backing = context.backing,
        .directory = build.staging.?,
        .library = &build.library.?,
        .bundle = &build.bundle.?,
        .loaded = &build.native,
        .inputs = self.inputs().?,
    });
}
