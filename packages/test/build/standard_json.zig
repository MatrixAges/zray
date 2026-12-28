const std = @import("std");

pub fn add(b: *std.Build, compiler: *std.Build.Dependency, cli: *std.Build.Dependency, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step {
    const step = b.step("test-standard-json", "Validate RFC 8259 std:json parsing, recursive transformation, and stringification");
    const conformance = b.step("test-standard-json-conformance", "Check std:json vectors and optional simdjson corpus");
    const options = b.addOptions();
    const data = b.option([]const u8, "data-dir", "Path to simdjson-data");
    const oracle = b.option([]const u8, "oracle-file", "Path to the simdjson oracle");

    options.addOption([]const u8, "data_dir", data orelse "");
    options.addOption([]const u8, "oracle_file", oracle orelse "");
    options.addOption(bool, "explicit", oracle != null or data != null);
    step.dependOn(conformance);

    const generated_objects = compiler.builder.modules.get("generated_objects");

    const tool = b.addExecutable(.{
        .name = "compile-standard-json",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/standard/json/extended_compile.zig"),
            .target = target,
            .optimize = optimize,
            .strip = if (optimize == .safe or optimize == .fast) true else null,
            .imports = &.{.{ .name = "compiler", .module = compiler.module("compiler") }},
        }),
    });

    if (generated_objects) |objects| tool.root_module.addImport("zxc_generated_objects", objects);

    const compile = b.addRunArtifact(tool);

    for ([_][]const u8{ "source", "library", "extended", "conformance", "typed_pilot" }) |route| {
        const source = compile.addOutputFileArg(b.fmt("{s}.zig", .{route}));
        const types = compile.addOutputFileArg(b.fmt("{s}_abi.zig", .{route}));
        const abi = b.createModule(.{ .root_source_file = types, .target = target, .optimize = optimize });

        const standard = b.createModule(.{
            .root_source_file = b.dependency("zxc_std", .{}).path("src/root.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "zxc_abi", .module = abi }},
        });

        standard.addImport("sha256_backend", b.dependency("zxc_std", .{ .target = target, .optimize = optimize }).module("sha256_backend"));
        standard.addImport("bytes_backend", b.dependency("zxc_std", .{ .target = target, .optimize = optimize }).module("bytes_backend"));

        const program = b.createModule(.{
            .root_source_file = source,
            .target = target,
            .optimize = optimize,
            .imports = &.{ .{ .name = "zxc_abi", .module = abi }, .{ .name = "zxc_standard", .module = standard } },
        });

        const corpus = std.mem.eql(u8, route, "conformance");

        const tests = b.addTest(.{
            .name = b.fmt("standard-json-{s}", .{route}),
            .root_module = b.createModule(.{
                .root_source_file = if (corpus)
                    b.path("tests/standard/json/conformance_test.zig")
                else if (std.mem.eql(u8, route, "typed_pilot"))
                    b.path("tests/standard/json/typed_pilot_test.zig")
                else if (std.mem.eql(u8, route, "extended"))
                    b.path("tests/standard/json/extended_test.zig")
                else
                    b.path("tests/standard/json/execution_test.zig"),
                .target = target,
                .optimize = optimize,
                .imports = &.{.{ .name = "program", .module = program }},
            }),
        });

        tests.root_module.addAnonymousImport("allocation_testing", .{
            .root_source_file = b.path("tests/support/allocation_testing.zig"),
            .target = target,
            .optimize = optimize,
        });

        const run_tests = b.addRunArtifact(tests);

        if (corpus) {
            tests.root_module.addOptions("config", options);
            run_tests.setCwd(b.path("."));

            if (oracle) |file| {
                run_tests.addFileInput(if (std.fs.path.isAbsolute(file)) .{ .cwd_relative = file } else b.path(file));
            }

            if (data) |root| {
                addCorpusInputs(b, run_tests, root) catch |err|
                    std.debug.panic("Cannot read JSON corpus {s}: {s}", .{ root, @errorName(err) });
            }

            conformance.dependOn(&run_tests.step);
        } else {
            step.dependOn(&run_tests.step);
        }
    }

    const app = b.step("test-standard-json-app", "Build and execute std:json through an RX application");
    const build_app = @import("zxc.zig").run(b, cli);

    build_app.addArg("build");
    build_app.addFileArg(b.path("tests/standard/json/app_e2e/main.rx"));
    build_app.addFileInput(b.path("tests/standard/json/app_e2e/run.zx"));
    build_app.addArgs(&.{ "--mode", "app", "--optimize", "safe", "--result", "json", "--out" });

    const exe = build_app.addOutputFileArg("json-app");
    const run = std.Build.Step.Run.create(b, "check std:json application output");

    run.addFileArg(exe);

    run.addArg(
        \\"{ \"id\": 42 }"
    );

    run.expectStdOutEqual("true\n");
    app.dependOn(&run.step);
    step.dependOn(app);

    return step;
}

fn addCorpusInputs(b: *std.Build, run: *std.Build.Step.Run, root: []const u8) !void {
    const io = b.graph.io;
    const base = if (std.fs.path.isAbsolute(root)) root else try b.root.joinString(b.allocator, root);

    for ([_][]const u8{ "jsonchecker", "jsonchecker/minefield", "jsonexamples" }) |subdir| {
        const path = b.pathJoin(&.{ base, subdir });
        var dir = try std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true });

        defer dir.close(io);

        b.dependOnDirectoryContents(.{ .cwd_relative = path });

        var it = dir.iterate();

        while (try it.next(io)) |entry| {
            if (entry.kind == .file and std.mem.endsWith(u8, entry.name, ".json")) {
                run.addFileInput(.{ .cwd_relative = b.pathJoin(&.{ path, entry.name }) });
            }
        }
    }
}
