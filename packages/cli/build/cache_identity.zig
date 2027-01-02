const std = @import("std");

/// The directory holding the raw digest and its assembly representation (see `cache_identity/digest.zig`).
pub const Identity = struct {
    directory: std.Build.LazyPath,
    tool: *std.Build.Step.Compile,
    inputs: []const []const u8,
    pub fn module(self: Identity, b: *std.Build, embed: bool) *std.Build.Module {
        const identity = b.createModule(.{ .root_source_file = b.path("src/host/identity.zig") });
        const options = b.addOptions();

        options.addOption(bool, "embed", embed);
        identity.addOptions("cache_identity_options", options);

        if (embed) identity.addAnonymousImport("cache_identity_bytes", .{
            .root_source_file = self.directory.path(b, "digest.bin"),
        });

        return identity;
    }
    /// An assembly source defining the `zxc_cache_identity` symbol, for a platform link.
    pub fn assembly(self: Identity, b: *std.Build) std.Build.LazyPath {
        return self.directory.path(b, "cache_identity.s");
    }
    /// Runs regression tests verifying stdlib tree and package index coverage and digest invalidation.
    pub fn addTest(self: Identity, b: *std.Build) *std.Build.Step.Run {
        const test_options = b.addOptions();

        test_options.addOption([]const []const u8, "inputs", self.inputs);
        test_options.addOption([]const u8, "base", std.process.currentPathAlloc(b.graph.io, b.allocator) catch @panic("unable to read the working directory"));
        test_options.addOptionPath("tool", self.tool.getEmittedBin());
        test_options.addOptionPath("digest", self.directory.path(b, "digest.bin"));
        test_options.addOptionPath("assembly", self.directory.path(b, "cache_identity.s"));

        const tests = b.addTest(.{
            .name = "cache-identity-tests",
            .root_module = b.createModule(.{
                .root_source_file = b.path("tests/cache_identity_test.zig"),
                .target = b.graph.host,
                .optimize = .Debug,
            }),
        });

        tests.root_module.addOptions("cache_identity_test_options", test_options);

        return b.addRunArtifact(tests);
    }
};

/// Fingerprints the compiler sources in a build step, so editing them leaves the build configuration cached.
pub fn create(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, compiler: *std.Build.Dependency, pkgs: *std.Build.Dependency) Identity {
    const tool = b.addExecutable(.{ .name = "cache-identity", .root_module = b.createModule(.{
        .root_source_file = b.path("build/cache_identity/digest.zig"),
        .target = b.graph.host,
        .optimize = .ReleaseSmall,
        .imports = &.{.{
            .name = "simd",
            .module = b.dependency("core", .{
                .target = b.graph.host,
                .optimize = .ReleaseSmall,
            }).module("core").import_table.get("simd").?,
        }},
    }) });

    const run = b.addRunArtifact(tool);
    const directory = run.addOutputDirectoryArg("identity");
    var inputs: std.ArrayList([]const u8) = .empty;

    run.addArgs(&.{ "text", @import("builtin").zig_version_string, "text", target.result.zigTriple(b.allocator) catch @panic("out of memory"), "text", @tagName(optimize) });
    source(b, run, &inputs, "directory", "cli", b.path("src"));
    source(b, run, &inputs, "directory", "cli-build", b.path("build"));
    source(b, run, &inputs, "file", "cli/build.zig", b.path("build.zig"));
    source(b, run, &inputs, "file", "cli/build.zig.zon", b.path("build.zig.zon"));

    const standard = b.dependency("zxc_std", .{});

    source(b, run, &inputs, "file", "std/modules.json", standard.path("modules.json"));
    source(b, run, &inputs, "directory", "std/interfaces", standard.path("interfaces"));
    source(b, run, &inputs, "directory", "std/src", standard.path("src"));
    source(b, run, &inputs, "file", "pkgs/index.json", pkgs.namedLazyPath("index"));
    source(b, run, &inputs, "file", "pkgs/build/pkg.yaml", pkgs.path("build/pkg.yaml"));
    source(b, run, &inputs, "directory", "kit/src/deque", b.path("../kit/src/deque"));
    source(b, run, &inputs, "directory", "kit/src/lru", b.path("../kit/src/lru"));

    for ([_][]const u8{ "compiler", "core", "lint", "genz", "pkgs", "napi" }) |name| {
        const dependency = if (std.mem.eql(u8, name, "compiler")) compiler else if (std.mem.eql(u8, name, "pkgs")) pkgs else if (std.mem.eql(u8, name, "lint"))
            b.dependency("lint", .{ .target = target, .optimize = optimize, .generated = compiler.namedLazyPath("generated") })

        else
            b.dependency(name, .{ .target = target, .optimize = optimize });

        source(b, run, &inputs, "directory", name, dependency.path("src"));
        source(b, run, &inputs, "file", b.fmt("{s}/build.zig", .{name}), dependency.path("build.zig"));
        source(b, run, &inputs, "file", b.fmt("{s}/build.zig.zon", .{name}), dependency.path("build.zig.zon"));

        if (std.mem.eql(u8, name, "core")) source(b, run, &inputs, "directory", "core-interfaces", dependency.path("interfaces"));

        if (std.mem.eql(u8, name, "compiler")) {
            source(b, run, &inputs, "directory", "compiler-build", dependency.path("build"));
            source(b, run, &inputs, "directory", "compiler-bootstrap", dependency.path("bootstrap"));
        }
    }

    // The tool reads the sources itself on every build; hashing about 10 MB on every core takes milliseconds.
    run.has_side_effects = true;

    return .{ .directory = directory, .tool = tool, .inputs = inputs.items };
}

fn source(b: *std.Build, run: *std.Build.Step.Run, inputs: *std.ArrayList([]const u8), kind: []const u8, name: []const u8, path: std.Build.LazyPath) void {
    inputs.append(b.allocator, b.fmt("{s}:{s}", .{ kind, name })) catch @panic("out of memory");
    run.addArgs(&.{ kind, name });

    if (std.mem.eql(u8, kind, "directory")) run.addDirectoryArg(path) else run.addFileArg(path);
}
