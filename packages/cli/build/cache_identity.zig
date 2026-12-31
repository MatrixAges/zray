const std = @import("std");

/// The directory holding the raw digest and its assembly representation (see `cache_identity/digest.zig`).
pub const Identity = struct {
    directory: std.Build.LazyPath,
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

    run.addArgs(&.{ "text", @import("builtin").zig_version_string, "text", target.result.zigTriple(b.allocator) catch @panic("out of memory"), "text", @tagName(optimize) });
    source(run, "directory", "cli", b.path("src"));
    source(run, "directory", "cli-build", b.path("build"));
    source(run, "file", "cli/build.zig", b.path("build.zig"));
    source(run, "file", "cli/build.zig.zon", b.path("build.zig.zon"));

    const standard = b.dependency("zxc_std", .{});

    source(run, "file", "std/modules.json", standard.path("modules.json"));
    source(run, "directory", "std/interfaces", standard.path("interfaces"));
    source(run, "directory", "std/src/bytes", standard.path("src/bytes"));
    source(run, "directory", "std/src/child_process_std", standard.path("src/child_process_std"));
    source(run, "directory", "std/src/cli", standard.path("src/cli"));
    source(run, "directory", "std/src/crypto", standard.path("src/crypto"));
    source(run, "directory", "std/src/crypto_blake3", standard.path("src/crypto_blake3"));
    source(run, "directory", "std/src/encoding_std", standard.path("src/encoding_std"));
    source(run, "directory", "std/src/float_std", standard.path("src/float_std"));
    source(run, "directory", "std/src/fs_std", standard.path("src/fs_std"));
    source(run, "directory", "std/src/http_std", standard.path("src/http_std"));
    source(run, "directory", "std/src/integer", standard.path("src/integer"));
    source(run, "directory", "std/src/log", standard.path("src/log"));
    source(run, "directory", "std/src/os_std", standard.path("src/os_std"));
    source(run, "directory", "std/src/path", standard.path("src/path"));
    source(run, "directory", "std/src/process_std", standard.path("src/process_std"));
    source(run, "directory", "std/src/random", standard.path("src/random"));
    source(run, "directory", "std/src/string", standard.path("src/string"));
    source(run, "directory", "std/src/time_std", standard.path("src/time_std"));
    source(run, "directory", "std/src/url", standard.path("src/url"));
    source(run, "directory", "std/src/utf", standard.path("src/utf"));
    source(run, "file", "pkgs/build/pkg.yaml", pkgs.path("build/pkg.yaml"));
    source(run, "directory", "kit/src/deque", b.path("../kit/src/deque"));
    source(run, "directory", "kit/src/lru", b.path("../kit/src/lru"));

    for ([_][]const u8{ "compiler", "core", "lint", "genz", "pkgs", "napi" }) |name| {
        const dependency = if (std.mem.eql(u8, name, "compiler")) compiler else if (std.mem.eql(u8, name, "pkgs")) pkgs else if (std.mem.eql(u8, name, "lint"))
            b.dependency("lint", .{ .target = target, .optimize = optimize, .generated = compiler.namedLazyPath("generated") })

        else
            b.dependency(name, .{ .target = target, .optimize = optimize });

        source(run, "directory", name, dependency.path("src"));
        source(run, "file", b.fmt("{s}/build.zig", .{name}), dependency.path("build.zig"));
        source(run, "file", b.fmt("{s}/build.zig.zon", .{name}), dependency.path("build.zig.zon"));

        if (std.mem.eql(u8, name, "core")) source(run, "directory", "core-interfaces", dependency.path("interfaces"));

        if (std.mem.eql(u8, name, "compiler")) {
            source(run, "directory", "compiler-build", dependency.path("build"));
            source(run, "directory", "compiler-bootstrap", dependency.path("bootstrap"));
        }
    }

    // The tool reads the sources itself on every build; hashing about 10 MB on every core takes milliseconds.
    run.has_side_effects = true;

    return .{ .directory = directory };
}

fn source(run: *std.Build.Step.Run, kind: []const u8, name: []const u8, path: std.Build.LazyPath) void {
    run.addArgs(&.{ kind, name });

    if (std.mem.eql(u8, kind, "directory")) run.addDirectoryArg(path) else run.addFileArg(path);
}
