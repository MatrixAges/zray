const std = @import("std");

pub fn add(b: *std.Build, compiler: *std.Build.Dependency, cli: *std.Build.Dependency, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step {
    const step = b.step("test-standard-json", "Validate RFC 8259 std:json parsing, recursive transformation, and stringification");
    const conformance = b.step("test-standard-json-conformance", "Compare std:json against the simdjson oracle");
    const options = b.addOptions();
    const data = b.option([]const u8, "data-dir", "Path to simdjson-data");
    const oracle = b.option([]const u8, "oracle-file", "Path to the simdjson oracle");

    options.addOption([]const u8, "data_dir", data orelse "../../tmp/simdjson-lab/upstream/simdjson-data");
    options.addOption([]const u8, "oracle_file", oracle orelse "../../tmp/simdjson-lab/cpp_bench/oracle.txt");
    options.addOption(bool, "explicit", data != null or oracle != null);
    step.dependOn(conformance);

    const generated_objects = compiler.builder.modules.get("generated_objects");

    const tool = b.addExecutable(.{
        .name = "compile-standard-json",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/standard/json/extended_compile.zig"),
            .target = target,
            .optimize = optimize,
            .strip = if (optimize == .safe) true else null,
            .imports = &.{.{ .name = "compiler", .module = compiler.module("compiler") }},
        }),
    });

    if (generated_objects) |objects| tool.root_module.addImport("zxc_generated_objects", objects);

    const compile = b.addRunArtifact(tool);

    for ([_][]const u8{ "source", "library", "extended", "conformance" }) |route| {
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

            run_tests.has_side_effects = true;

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
