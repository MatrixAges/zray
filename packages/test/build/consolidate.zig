const std = @import("std");

pub const SuiteEntry = struct {
    name: []const u8,
    module: *std.Build.Module,
};

pub fn applyStrip(optimize: std.builtin.OptimizeMode, module: *std.Build.Module) void {
    if ((optimize == .safe or optimize == .fast) and module.strip == null) module.strip = true;
}

pub fn addTestExecutable(
    b: *std.Build,
    name: []const u8,
    optimize: std.builtin.OptimizeMode,
    module: *std.Build.Module,
) *std.Build.Step.Compile {
    applyStrip(optimize, module);

    const clean_name = b.allocator.dupe(u8, name) catch @panic("out of memory");

    for (clean_name) |*c| {
        if (c.* == '/' or c.* == '\\') c.* = '-';
    }

    return b.addTest(.{ .name = clean_name, .root_module = module });
}

pub fn addTestRun(
    b: *std.Build,
    name: []const u8,
    optimize: std.builtin.OptimizeMode,
    module: *std.Build.Module,
) *std.Build.Step {
    return &b.addRunArtifact(addTestExecutable(b, name, optimize, module)).step;
}

pub fn addMultiTestRun(
    b: *std.Build,
    name: []const u8,
    optimize: std.builtin.OptimizeMode,
    entries: []const SuiteEntry,
) *std.Build.Step {
    // Keep this dependency group private to its named test step.
    const group = b.allocator.create(std.Build.Step.TopLevel) catch @panic("out of memory");

    group.* = .{
        .step = .init(.{ .tag = .top_level, .name = name, .owner = b }),
        .description = "",
    };

    for (entries) |entry| {
        const test_name = b.fmt("{s}-{s}", .{ name, entry.name });

        group.step.dependOn(addTestRun(b, test_name, optimize, entry.module));
    }

    return &group.step;
}

pub fn trackDirectory(b: *std.Build, run: *std.Build.Step.Run, path: []const u8) !void {
    const io = b.graph.io;
    const absolute = try b.root.joinString(b.allocator, path);
    var dir = try std.Io.Dir.cwd().openDir(io, absolute, .{ .iterate = true });

    defer dir.close(io);

    var walker = try dir.walk(b.allocator);

    defer walker.deinit();

    const root = b.path(path);

    b.dependOnDirectoryContents(root);

    var files: std.ArrayList([]const u8) = .empty;

    while (try walker.next(io)) |entry| {
        if (entry.kind == .directory) {
            if (std.mem.eql(u8, entry.basename, ".zig-cache") or std.mem.eql(u8, entry.basename, "zig-out") or std.mem.eql(u8, entry.basename, "node_modules")) {
                walker.leave(io);

                continue;
            }

            b.dependOnDirectoryContents(root.path(b, entry.path));
        } else if (entry.kind == .file) {
            try files.append(b.allocator, try b.allocator.dupe(u8, entry.path));
        }
    }

    std.mem.sort([]const u8, files.items, {}, struct {
        fn lessThan(_: void, a: []const u8, b_path: []const u8) bool {
            return std.mem.lessThan(u8, a, b_path);
        }
    }.lessThan);

    for (files.items) |file| run.addFileInput(root.path(b, file));
}

/// Runs one or more deterministic `src/generate_*.ts --check` (or `audit_matrix.ts`)
/// scripts inside a single Node process via `scripts/batch_node_runner.mjs` and
/// emits an explicit `.ok` stamp file so Zig caches the check without
/// `has_side_effects = true`.
pub fn addBatchCheck(
    b: *std.Build,
    stamp_name: []const u8,
    scripts: []const []const u8,
    extra_inputs: []const []const u8,
) *std.Build.Step.Run {
    return addBatchCheckWithZxc(b, stamp_name, scripts, extra_inputs, null);
}

pub fn addBatchCheckWithZxc(
    b: *std.Build,
    stamp_name: []const u8,
    scripts: []const []const u8,
    extra_inputs: []const []const u8,
    zxc: ?std.Build.LazyPath,
) *std.Build.Step.Run {
    const run = b.addSystemCommand(&.{"node"});

    run.addFileArg(b.path("scripts/batch_node_runner.mjs"));
    run.addFileInput(b.path("src/shared/catalog.ts"));
    run.addFileInput(b.path("src/shared/json.ts"));
    run.addArg("--check");
    run.addArg("--stamp");

    _ = run.addOutputFileArg(stamp_name);

    if (zxc) |binary| {
        run.addArg("--zxc");
        run.addFileArg(binary);
    }

    for (scripts) |script| {
        run.addFileInput(b.path(script));
        run.addArg(script);
    }

    for (extra_inputs) |input| {
        run.addFileInput(b.path(input));
    }

    return run;
}

pub fn createAllocationTesting(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) *std.Build.Module {
    return b.createModule(.{
        .root_source_file = b.path("tests/support/allocation_testing.zig"),
        .target = target,
        .optimize = optimize,
    });
}

/// Copies `dir_path` into a `WriteFile` step and generates a `root.zig`
/// importing every `names[i]` (`tests/{name}_test.zig`) so all tests in that
/// directory share sibling fixtures (`fixture.zig`, `check.zig`, etc.) inside
/// a single Zig module without `file exists in multiple modules` conflicts.
pub fn addDirectoryTestModule(
    b: *std.Build,
    dir_path: []const u8,
    names: []const []const u8,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
    imports: []const std.Build.Module.Import,
) *std.Build.Module {
    const files = b.addWriteFiles();
    _ = files.addCopyDirectory(b.path(dir_path), "tests", .{});

    var source: std.ArrayList(u8) = .empty;

    source.appendSlice(b.allocator, "comptime {\n") catch @panic("out of memory");

    for (names) |name| {
        source.print(b.allocator, "    _ = @import(\"tests/{s}_test.zig\");\n", .{name}) catch @panic("out of memory");
    }

    source.appendSlice(b.allocator, "}\n") catch @panic("out of memory");

    const root_file = files.add("root.zig", source.items);

    return b.createModule(.{
        .root_source_file = root_file,
        .target = target,
        .optimize = optimize,
        .imports = imports,
    });
}
