const std = @import("std");
const compiler = @import("compiler");
const manifest_types = @import("generation_manifest.zig");

const ManifestRun = struct {
    name: []const u8,
    scope: []const u8,
    manifest_path: []const u8,
    cwd: []const u8,
    partitions: bool = false,
};

const RawEntry = struct {
    path: []const u8,
    name: []const u8,
};

const RawManifest = struct {
    roots: []const manifest_types.Root,
    entries: []const RawEntry,
    packages: []const manifest_types.Package,
    interfaces: []const manifest_types.Interface,
};

pub fn run(init: std.process.Init, args: []const []const u8) !void {
    const allocator = init.arena.allocator();
    var stdout_buffer: [4096]u8 = undefined;
    var stderr_buffer: [4096]u8 = undefined;
    var stdout_file = std.Io.File.Writer.initStreaming(.stdout(), init.io, &stdout_buffer);
    var stderr_file = std.Io.File.Writer.initStreaming(.stderr(), init.io, &stderr_buffer);
    const stdout = &stdout_file.interface;
    const stderr = &stderr_file.interface;

    const code = execute(init, allocator, args, stdout, stderr) catch |err| {
        stderr.print("[report_unreferenced] ERROR: {s}\n", .{@errorName(err)}) catch {};
        stderr.flush() catch {};
        stdout.flush() catch {};
        std.process.exit(2);
    };

    stdout.flush() catch {};
    stderr.flush() catch {};

    if (code != 0) std.process.exit(code);
}

fn execute(init: std.process.Init, allocator: std.mem.Allocator, args: []const []const u8, stdout: *std.Io.Writer, stderr: *std.Io.Writer) !u8 {
    var workspace_mode = false;
    var no_workspace_packages = false;
    var json_mode = false;
    var out_json: []const u8 = "";
    var fail_on_findings = false;
    var cwd_override: []const u8 = "";
    var manifests: std.ArrayList([]const u8) = .empty;
    var reports: std.ArrayList([]const u8) = .empty;
    var i: usize = 0;

    while (i < args.len) : (i += 1) {
        const arg = args[i];

        if (std.mem.eql(u8, arg, "--workspace")) {
            workspace_mode = true;
        } else if (std.mem.eql(u8, arg, "--no-workspace-packages")) {
            no_workspace_packages = true;
        } else if (std.mem.eql(u8, arg, "--json")) {
            json_mode = true;
        } else if (std.mem.eql(u8, arg, "--fail-on-findings")) {
            fail_on_findings = true;
        } else if (std.mem.eql(u8, arg, "--out-json")) {
            i += 1;

            if (i >= args.len) {
                try stderr.writeAll("[report_unreferenced] ERROR: --out-json requires a path\n");

                return 2;
            }

            out_json = args[i];
        } else if (std.mem.eql(u8, arg, "--cwd")) {
            i += 1;

            if (i >= args.len) {
                try stderr.writeAll("[report_unreferenced] ERROR: --cwd requires a path\n");

                return 2;
            }

            cwd_override = args[i];
        } else if (std.mem.eql(u8, arg, "--manifest")) {
            i += 1;

            if (i >= args.len) {
                try stderr.writeAll("[report_unreferenced] ERROR: --manifest requires [scope=]path\n");

                return 2;
            }

            try manifests.append(allocator, args[i]);
        } else if (std.mem.eql(u8, arg, "--reports")) {
            i += 1;

            while (i < args.len and !std.mem.startsWith(u8, args[i], "--")) : (i += 1) {
                try reports.append(allocator, args[i]);
            }

            i -= 1;
        } else {
            try stderr.print("[report_unreferenced] ERROR: unknown option '{s}'\n", .{arg});

            return 2;
        }
    }

    if (reports.items.len != 0 and !workspace_mode and manifests.items.len == 0) {
        var forward_args: std.ArrayList([]const u8) = .empty;

        try forward_args.append(allocator, "--reports");
        try forward_args.appendSlice(allocator, reports.items);
        if (json_mode) try forward_args.append(allocator, "--json");

        if (out_json.len != 0) {
            try forward_args.append(allocator, "--out-json");
            try forward_args.append(allocator, out_json);
        }

        if (fail_on_findings) try forward_args.append(allocator, "--fail-on-findings");

        const ok = try compiler.unreferenced.runReportsCli(init.io, allocator, forward_args.items, stdout, stderr);

        return if (ok) 0 else 1;
    }

    if (!workspace_mode and manifests.items.len == 0) {
        try stderr.writeAll("[report_unreferenced] ERROR: specify --workspace, --manifest, or --reports\n");

        return 2;
    }

    const repo_root = try std.Io.Dir.cwd().realPathFileAlloc(init.io, ".", allocator);
    const tmp_root = try createTempRoot(init.io, allocator, repo_root);

    defer std.Io.Dir.cwd().deleteTree(init.io, tmp_root) catch {};

    var runs: std.ArrayList(ManifestRun) = .empty;

    if (workspace_mode) {
        try collectWorkspaceRuns(init.io, allocator, repo_root, tmp_root, !no_workspace_packages, &runs, stderr);
    }

    for (manifests.items, 0..) |spec, idx| {
        const parsed = parseScopedSpec(spec);
        const manifest_abs = try std.fs.path.resolve(allocator, &.{ repo_root, parsed.path });

        const fallback_cwd = if (cwd_override.len != 0)
            try std.fs.path.resolve(allocator, &.{ repo_root, cwd_override })
        else
            std.fs.path.dirname(manifest_abs) orelse repo_root;

        try runs.append(allocator, .{
            .name = try std.fmt.allocPrint(allocator, "manifest_{d}", .{idx}),
            .scope = parsed.scope,
            .manifest_path = manifest_abs,
            .cwd = fallback_cwd,
        });
    }

    if (runs.items.len == 0) {
        try stderr.writeAll("[report_unreferenced] ERROR: no manifests resolved\n");

        return 2;
    }

    var collector = compiler.unreferenced.Collector.init(allocator);

    defer collector.deinit();

    for (reports.items) |spec| {
        const parsed = parseScopedSpec(spec);
        const bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, parsed.path, allocator, .unlimited);

        try collector.mergeJson(bytes, parsed.scope);
    }

    const exe_path = try std.process.executablePathAlloc(init.io, allocator);

    for (runs.items) |item| {
        const payload = try runGeneratorManifest(init, allocator, exe_path, tmp_root, item);

        try collector.mergeJson(payload, item.scope);
    }

    var report = try collector.buildReport(allocator, &.{});

    defer report.deinit();

    try compiler.unreferenced.emitMergedReport(init.io, allocator, runs.items.len + reports.items.len, &collector, &report, json_mode, out_json, stdout);

    return if (fail_on_findings and report.findings.len != 0) 1 else 0;
}

fn parseScopedSpec(spec: []const u8) struct { scope: []const u8, path: []const u8 } {
    if (std.mem.indexOfScalar(u8, spec, '=')) |eq| {
        const candidate_scope = spec[0..eq];

        if (std.mem.indexOfAny(u8, candidate_scope, "/\\.") == null and candidate_scope.len != 0) {
            return .{ .scope = candidate_scope, .path = spec[eq + 1 ..] };
        }
    }

    return .{ .scope = "compiler", .path = spec };
}

fn createTempRoot(io: std.Io, allocator: std.mem.Allocator, repo_root: []const u8) ![]const u8 {
    var nonce: u64 = undefined;

    io.random(std.mem.asBytes(&nonce));

    const ver_tmp = try std.fs.path.join(allocator, &.{ repo_root, ".zig-cache", "verification-tmp" });
    const base_dir = if (isDir(io, ver_tmp)) ver_tmp else "/tmp";
    const name = try std.fmt.allocPrint(allocator, "zxc-unref-{x:0>16}", .{nonce});
    const path = try std.fs.path.join(allocator, &.{ base_dir, name });

    try std.Io.Dir.cwd().createDirPath(io, path);

    return path;
}

fn isDir(io: std.Io, path: []const u8) bool {
    const info = std.Io.Dir.cwd().statFile(io, path, .{ .follow_symlinks = true }) catch return false;

    return info.kind == .directory;
}

fn isDirRelative(io: std.Io, dir: std.Io.Dir, sub_path: []const u8) bool {
    const info = dir.statFile(io, sub_path, .{ .follow_symlinks = true }) catch return false;

    return info.kind == .directory;
}

fn collectWorkspaceRuns(io: std.Io, allocator: std.mem.Allocator, repo_root: []const u8, tmp_root: []const u8, include_packages: bool, runs: *std.ArrayList(ManifestRun), stderr: *std.Io.Writer) !void {
    const compiler_cwd = try std.fs.path.join(allocator, &.{ repo_root, "packages", "compiler" });
    const compiler_cache_o = try std.fs.path.join(allocator, &.{ compiler_cwd, ".zig-cache", "o" });
    const names = [_][]const u8{ "main", "execution", "io", "host" };
    var found_paths: [names.len]?[]const u8 = .{ null, null, null, null };
    var found_mtimes: [names.len]i96 = .{ 0, 0, 0, 0 };

    if (isDir(io, compiler_cache_o)) {
        var cache_dir = try std.Io.Dir.cwd().openDir(io, compiler_cache_o, .{ .iterate = true });

        defer cache_dir.close(io);

        var it = cache_dir.iterate();

        while (try it.next(io)) |entry| {
            if (entry.kind != .directory) continue;

            for (names, 0..) |name, idx| {
                const rel = try std.fmt.allocPrint(allocator, "{s}/manifests/{s}.json", .{ entry.name, name });
                const info = cache_dir.statFile(io, rel, .{ .follow_symlinks = true }) catch continue;

                if (found_paths[idx] == null or info.mtime.nanoseconds > found_mtimes[idx]) {
                    found_mtimes[idx] = info.mtime.nanoseconds;
                    found_paths[idx] = try std.fs.path.join(allocator, &.{ compiler_cache_o, entry.name, "manifests", try std.fmt.allocPrint(allocator, "{s}.json", .{name}) });
                }
            }
        }
    }

    var compiler_count: usize = 0;

    for (names, 0..) |name, idx| {
        if (found_paths[idx]) |manifest_path| {
            compiler_count += 1;

            try runs.append(allocator, .{
                .name = name,
                .scope = "compiler",
                .manifest_path = manifest_path,
                .cwd = compiler_cwd,
                .partitions = std.mem.eql(u8, name, "main") or std.mem.eql(u8, name, "execution"),
            });
        }
    }

    if (compiler_count == 0) {
        try stderr.print("[report_unreferenced] ERROR: no compiler manifests found under {s}\n", .{compiler_cache_o});

        return error.NoCompilerManifests;
    }

    if (!include_packages) return;

    const cli_cache_o = try std.fs.path.join(allocator, &.{ repo_root, "packages", "cli", ".zig-cache", "o" });

    if (try findLatestPackageManifest(io, allocator, cli_cache_o, &.{ "arguments", "compiler_path" }, &.{})) |found| {
        try runs.append(allocator, .{ .name = "cli_0", .scope = "cli", .manifest_path = found.manifest_path, .cwd = found.dir_path });
    }

    const pkgs_cache_o = try std.fs.path.join(allocator, &.{ repo_root, "packages", "pkgs", ".zig-cache", "o" });

    if (try findLatestPackageManifest(io, allocator, pkgs_cache_o, &.{ "version", "lock" }, &.{"arguments"})) |found| {
        try runs.append(allocator, .{ .name = "pkgs_0", .scope = "pkgs", .manifest_path = found.manifest_path, .cwd = found.dir_path });
    }

    if (found_paths[0]) |main_manifest| {
        const test_manifest = try buildTestEntriesManifest(io, allocator, repo_root, main_manifest, tmp_root);

        try runs.append(allocator, .{ .name = "test_entries", .scope = "test", .manifest_path = test_manifest, .cwd = compiler_cwd });
    }
}

const PackageManifest = struct {
    manifest_path: []const u8,
    dir_path: []const u8,
};

fn findLatestPackageManifest(io: std.Io, allocator: std.mem.Allocator, cache_o: []const u8, required_dirs: []const []const u8, forbidden_dirs: []const []const u8) !?PackageManifest {
    if (!isDir(io, cache_o)) return null;

    var cache_dir = try std.Io.Dir.cwd().openDir(io, cache_o, .{ .iterate = true });

    defer cache_dir.close(io);

    var it = cache_dir.iterate();
    var best: ?PackageManifest = null;
    var best_mtime: i96 = 0;

    while (try it.next(io)) |entry| {
        if (entry.kind != .directory) continue;

        var sub = cache_dir.openDir(io, entry.name, .{}) catch continue;

        defer sub.close(io);

        const stat = sub.statFile(io, "manifest.json", .{ .follow_symlinks = true }) catch continue;
        var ok = true;

        for (required_dirs) |req| {
            if (!isDirRelative(io, sub, req)) {
                ok = false;

                break;
            }
        }

        if (!ok) continue;

        for (forbidden_dirs) |forbid| {
            if (isDirRelative(io, sub, forbid)) {
                ok = false;

                break;
            }
        }

        if (!ok) continue;

        if (best == null or stat.mtime.nanoseconds > best_mtime) {
            best_mtime = stat.mtime.nanoseconds;
            const dir_path = try std.fs.path.join(allocator, &.{ cache_o, entry.name });

            best = .{
                .dir_path = dir_path,
                .manifest_path = try std.fs.path.join(allocator, &.{ dir_path, "manifest.json" }),
            };
        }
    }

    return best;
}

fn buildTestEntriesManifest(io: std.Io, allocator: std.mem.Allocator, repo_root: []const u8, base_main_manifest: []const u8, tmp_root: []const u8) ![]const u8 {
    const raw_bytes = try std.Io.Dir.cwd().readFileAlloc(io, base_main_manifest, allocator, .unlimited);
    const parsed = try std.json.parseFromSliceLeaky(RawManifest, allocator, raw_bytes, .{ .ignore_unknown_fields = true });
    var roots: std.ArrayList(manifest_types.Root) = .empty;

    try roots.appendSlice(allocator, parsed.roots);

    try roots.appendSlice(allocator, &.{
        .{
            .path = try std.fs.path.join(allocator, &.{ repo_root, "packages", "test", "tests", "bootstrap", "expression_preparation" }),
            .prefix = "fixtures/expression_preparation/",
        },
        .{
            .path = try std.fs.path.join(allocator, &.{ repo_root, "packages", "test", "tests", "bootstrap", "type_parser" }),
            .prefix = "fixtures/type_parser/",
        },
        .{
            .path = try std.fs.path.join(allocator, &.{ repo_root, "packages", "test", "tests", "ownership", "lifetimes", "source" }),
            .prefix = "probe/",
        },
    });

    var packages: std.ArrayList(manifest_types.Package) = .empty;

    try packages.appendSlice(allocator, parsed.packages);

    const extra_pkgs = [_]manifest_types.Package{
        .{ .specifier = "genz/scope_reads", .entry = "genz/analysis/scope/reads/collect.rx" },
        .{ .specifier = "genz/scope_reads/model", .entry = "genz/analysis/scope/reads/model.zx" },
        .{ .specifier = "core/bytes_index", .entry = "core/bytes_index/index.zx" },
        .{ .specifier = "core/u64_map", .entry = "core/u64_map/index.zx" },
    };

    for (extra_pkgs) |candidate| {
        var exists = false;

        for (parsed.packages) |existing| {
            if (std.mem.eql(u8, existing.specifier, candidate.specifier) and std.mem.eql(u8, existing.entry, candidate.entry)) {
                exists = true;

                break;
            }
        }

        if (!exists) try packages.append(allocator, candidate);
    }

    const test_entries = [_]RawEntry{
        .{ .path = "zx/frontend/parser/templates/prepare.rx", .name = "test_template_direct" },
        .{ .path = "zx/frontend/lexical.rx", .name = "test_template_module" },
        .{ .path = "fixtures/expression_preparation/source.rx", .name = "test_expression_direct" },
        .{ .path = "zx/frontend/parser/prepare.rx", .name = "test_expression_module" },
        .{ .path = "fixtures/type_parser/source.rx", .name = "test_type_plain" },
        .{ .path = "zx/frontend/parser/type.rx", .name = "test_type_template" },
        .{ .path = "zx/ir/canonical/functions/analyze.zx", .name = "test_analyze_effects" },
        .{ .path = "probe/build.rx", .name = "test_loan_report" },
        .{ .path = "probe/collect.zx", .name = "test_loan_collect" },
        .{ .path = "genz/analysis/scope/reads/collect.rx", .name = "test_loan_reads" },
        .{ .path = "probe/access.zx", .name = "test_loan_access" },
        .{ .path = "probe/plan.zx", .name = "test_loan_plan" },
        .{ .path = "backends/zig/output/type_shards/run.rx", .name = "test_type_shards" },
        .{ .path = "core/bytes_index/index.zx", .name = "test_bytes_index" },
        .{ .path = "core/u64_map/index.zx", .name = "test_u64_map" },
    };

    const updated = RawManifest{
        .roots = roots.items,
        .entries = &test_entries,
        .packages = packages.items,
        .interfaces = parsed.interfaces,
    };

    const out_bytes = try std.json.Stringify.valueAlloc(allocator, updated, .{});
    const out_path = try std.fs.path.join(allocator, &.{ tmp_root, "test_entries.json" });

    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = out_path, .data = out_bytes });

    return out_path;
}

fn runGeneratorManifest(init: std.process.Init, allocator: std.mem.Allocator, exe_path: []const u8, tmp_root: []const u8, item: ManifestRun) ![]u8 {
    const report_path = try std.fs.path.join(allocator, &.{ tmp_root, try std.fmt.allocPrint(allocator, "{s}.json", .{item.name}) });
    const out_dir = try std.fs.path.join(allocator, &.{ tmp_root, try std.fmt.allocPrint(allocator, "{s}_out", .{item.name}) });
    const cache_dir = try std.fs.path.join(allocator, &.{ tmp_root, try std.fmt.allocPrint(allocator, "{s}_cache", .{item.name}) });

    try std.Io.Dir.cwd().createDirPath(init.io, out_dir);
    try std.Io.Dir.cwd().createDirPath(init.io, cache_dir);

    var env = try init.environ_map.clone(allocator);

    try env.put("ZXC_RESIDENT_GENERATOR", "0");
    try env.put("ZXC_REPORT_UNREFERENCED", report_path);
    try env.put("ZXC_UNREFERENCED_ONLY", "1");

    var argv: std.ArrayList([]const u8) = .empty;

    try argv.appendSlice(allocator, &.{ exe_path, "--manifest", item.manifest_path, out_dir, cache_dir });
    if (item.partitions) try argv.appendSlice(allocator, &.{ "--partitions", "4" });

    const proc = try std.process.run(allocator, init.io, .{
        .argv = argv.items,
        .cwd = .{ .path = item.cwd },
        .environ_map = &env,
        .stdout_limit = .limited64(1024 * 1024),
        .stderr_limit = .limited64(1024 * 1024),
    });

    if (proc.term != .exited or proc.term.exited != 0) {
        std.debug.print("generator failed on {s}:\n{s}\n{s}\n", .{ item.manifest_path, proc.stdout, proc.stderr });

        return error.GeneratorFailed;
    }

    return std.Io.Dir.cwd().readFileAlloc(init.io, report_path, allocator, .unlimited);
}
