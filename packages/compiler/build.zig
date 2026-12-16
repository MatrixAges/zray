const std = @import("std");

// CAP = 4 holds ReleaseSmall zxc-bootstrap <= 13.00 MB until per-partition ABI duplication shrinks.
fn defaultGeneratedPartitions(target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) u32 {
    if (!target.query.isNative()) return 0;
    if (optimize == .debug) return 64;

    if (optimize == .safe or optimize == .small) {
        const cpus: u32 = @intCast(std.Thread.getCpuCount() catch 4);

        return @min(@max(cpus, 4), 4);
    }

    return 0;
}

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const stage0 = b.option([]const u8, "stage0", "Pinned bootstrap generator executable; empty uses the initial seed") orelse "";
    const standard = b.addModule("standard", .{ .root_source_file = b.dependency("zxc_std", .{}).path("src/root.zig"), .target = target, .optimize = optimize });

    standard.addImport("sha256_backend", b.dependency("zxc_std", .{ .target = target, .optimize = optimize }).module("sha256_backend"));
    standard.addImport("bytes_backend", b.dependency("zxc_std", .{ .target = target, .optimize = optimize }).module("bytes_backend"));

    const generator = @import("build/bootstrap_tool.zig").create(b, optimize, stage0);
    const parser = @import("build/parser.zig");
    const generated_partitions = b.option(u32, "generated-partitions", "Compile generated bootstrap functions as this many separately cached objects; artifacts link them by importing `generated_objects` (default 64 in Debug, min(max(cpus, 4), 4) in native Safe/Small, otherwise 0 = one unit)") orelse defaultGeneratedPartitions(target, optimize);
    const parser_source = parser.generate(b, target, optimize, stage0, generated_partitions, generator);
    const generated_debug = b.option(bool, "generated-debug", "Keep debug information in generated bootstrap modules (slower and heavier zxc compiles)") orelse false;
    const generated_strip: ?bool = if (generated_debug) null else true;

    b.addNamedLazyPath("source_generator", if (stage0.len == 0) generator.? else .{ .cwd_relative = stage0 });
    b.addNamedLazyPath("generated", parser_source.main);

    const lint = b.dependency("lint", .{
        .target = target,
        .optimize = optimize,
        .generated = parser_source.main,
    }).module("lint");

    b.modules.put(b.allocator, "lint", lint) catch @panic("out of memory");

    const natives = parser.shared(b, target, optimize, parser_source, generated_strip, generated_partitions);
    const base_core = b.dependency("core", .{ .target = target, .optimize = optimize }).module("core");

    const core = b.createModule(.{
        .root_source_file = base_core.root_source_file,
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "sha256_backend", .module = base_core.import_table.get("sha256_backend").? },
            .{ .name = "bytes_backend", .module = base_core.import_table.get("bytes_backend").? },
            .{ .name = "memory", .module = base_core.import_table.get("memory").? },
            .{ .name = "ir_abi", .module = natives.generated.import_table.get("zxc_abi").? },
        },
    });

    lint.addImport("zx", core);
    lint.import_table.get("lint_facade").?.addImport("generated", natives.generated);

    const parser_modules = parser.modules(b, target, optimize, core, parser_source, natives, generated_strip);

    for (parser_modules.bindings) |binding| {
        if (binding.metadata.entry.owner == .core) core.addImport(binding.metadata.import_name, binding.module);
    }

    const modules = @import("build/compiler.zig").create(b, target, optimize, core, parser_modules, lint);

    b.addNamedLazyPath("host_metadata_tool", parser_modules.host_metadata.getEmittedBin());

    const frontend = modules.frontend;
    const module = modules.compiler;

    b.modules.put(b.allocator, "frontend", frontend) catch @panic("out of memory");
    b.modules.put(b.allocator, "compiler", module) catch @panic("out of memory");
    if (natives.objects) |objects| b.modules.put(b.allocator, "generated_objects", objects) catch @panic("out of memory");

    b.modules.put(b.allocator, "generated_standard", natives.generated.import_table.get("zxc_standard").?) catch @panic("out of memory");
    b.modules.put(b.allocator, "generated_string", natives.generated.import_table.get("zxc_string").?) catch @panic("out of memory");

    if (natives.self_hosted_objects) |objects| b.addNamedLazyPath("generated_objects_self_hosted", objects);

    const rx = b.addModule("rx", .{
        .root_source_file = b.path("src/rx/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "dsl", .module = b.dependency("dsl", .{ .target = target, .optimize = optimize }).module("dsl") },
            .{ .name = "frontend", .module = frontend },
            .{ .name = "zx", .module = core },
        },
    });

    rx.addImport("zxc_standard", parser_modules.standard);
    rx.addImport("generated_execution_rx_facade", parser_modules.get("execution_rx_facade"));

    const rx_analysis = b.addModule("rx_analysis", .{
        .root_source_file = b.path("src/rx/analysis/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "rx", .module = rx },
            .{ .name = "dsl", .module = b.dependency("dsl", .{ .target = target, .optimize = optimize }).module("dsl") },
            .{ .name = "zx", .module = core },
            .{ .name = "frontend", .module = frontend },
            .{ .name = "lint", .module = lint },
            .{ .name = "zxc_standard", .module = parser_modules.standard },
        },
    });

    rx_analysis.addImport("rx_execution_abi", parser_modules.execution.import_table.get("zxc_abi").?);
    rx_analysis.addImport("generated_execution_compiler_facade", parser_modules.get("execution_compiler_facade"));
    parser_modules.execution.addImport("rx_graph_host", rx_analysis);
    parser_modules.execution.addImport("rx_project_host", rx_analysis);

    for (parser_modules.bindings) |binding| {
        const owner = switch (binding.metadata.entry.owner) {
            .rx => rx,
            .rx_analysis => rx_analysis,
            else => continue,
        };

        owner.addImport(binding.metadata.import_name, binding.module);
    }

    const bootstrap_strip = generated_strip orelse false;

    const root = b.createModule(.{
        .root_source_file = b.path("build/generate_parser.zig"),
        .target = target,
        .optimize = if (optimize == .debug or optimize == .safe) .small else optimize,
        .unwind_tables = if (bootstrap_strip) .none else null,
        .omit_frame_pointer = if (bootstrap_strip) true else null,
        .strip = generated_strip,
        .imports = &.{
            .{ .name = "compiler", .module = module },
            .{ .name = "rx", .module = rx },
            .{ .name = "rx_analysis", .module = rx_analysis },
            .{ .name = "zx", .module = core },
            .{ .name = "lint", .module = lint },
        },
    });

    for (parser_modules.bindings) |binding| {
        if (binding.metadata.entry.owner == .bootstrap) root.addImport(binding.metadata.import_name, binding.module);
    }

    root.addImport("generation_execution_abi", parser_modules.io.import_table.get("zxc_abi").?);
    parser_modules.io.addImport("generation_host", root);

    if (natives.objects) |objects| root.addImport("zxc_generated_objects", objects);

    const system_link = @import("build/system_link.zig");
    const use_platform_link = natives.objects != null and system_link.available(b, target);

    if (use_platform_link) {
        root.link_libc = true;

        const host = b.addLibrary(.{ .name = "zxc_bootstrap_host", .linkage = .static, .root_module = root });

        if (bootstrap_strip) {
            host.link_function_sections = true;
            host.link_data_sections = true;
        }

        const rt_obj = @import("build/compiler_rt.zig").buildObject(b, root);

        if (rt_obj != null) {
            host.bundle_compiler_rt = false;
        } else {
            host.bundle_compiler_rt = true;
            host.bundle_ubsan_rt = true;
        }

        var linked: std.ArrayList(*std.Build.Step.Compile) = .empty;
        var files: std.ArrayList(std.Build.LazyPath) = .empty;

        if (rt_obj) |obj| linked.append(b.allocator, obj) catch @panic("OOM");

        for (natives.objects.?.link_objects.items) |item| switch (item) {
            .other_step => |partition| {
                host.step.dependOn(&partition.step);
                linked.append(b.allocator, partition) catch @panic("OOM");
            },
            .static_path => |path| {
                path.addStepDependencies(&host.step);
                files.append(b.allocator, path) catch @panic("OOM");
            },
            else => {},
        };

        const bootstrap_bin = system_link.link(b, target, host, linked.items, files.items, bootstrap_strip);

        b.addNamedLazyPath("bootstrap_generator", bootstrap_bin);
        b.step("bootstrap-stage", "Build the next bootstrap generator using the selected stage0").dependOn(&b.addInstallBinFile(bootstrap_bin, "zxc-bootstrap").step);
    } else {
        const bootstrap_tool = b.addExecutable(.{ .name = "zxc-bootstrap", .root_module = root });

        if (bootstrap_strip) {
            bootstrap_tool.discard_local_symbols = true;
            bootstrap_tool.link_gc_sections = true;
            bootstrap_tool.link_function_sections = true;
            bootstrap_tool.link_data_sections = true;
            bootstrap_tool.dead_strip_dylibs = true;
        }

        b.addNamedLazyPath("bootstrap_generator", bootstrap_tool.getEmittedBin());
        @import("build/compiler_rt.zig").configure(b, bootstrap_tool);
        b.step("bootstrap-stage", "Build the next bootstrap generator using the selected stage0").dependOn(&b.addInstallArtifact(bootstrap_tool, .{}).step);
    }

    const rx_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("tests/rx/root.zig"),
        .target = target,
        .optimize = optimize,
        .strip = if (optimize == .safe) true else null,
        .imports = &.{.{ .name = "rx", .module = rx }},
    }) });

    linkGenerated(rx_tests, natives);

    const run_rx_tests = b.addRunArtifact(rx_tests);

    b.step("test-rx", "Run RX syntax and dependency graph tests").dependOn(&run_rx_tests.step);
    b.step("bootstrap-lexer", "Install the generated ZX lexer entry").dependOn(&b.addInstallFile(parser_source.main.path(b, "frontend_syntax_facade.zig"), "bootstrap/frontend_syntax_facade.zig").step);

    const bootstrap_parser = b.step("bootstrap-parser", "Generate RX and ZX syntax parsers with the selected stage0");

    bootstrap_parser.dependOn(&b.addInstallFile(parser_source.main.path(b, "frontend_syntax_facade.zig"), "bootstrap/frontend_syntax_facade.zig").step);
    bootstrap_parser.dependOn(&b.addInstallFile(parser_source.main.path(b, "rx_facade.zig"), "bootstrap/rx_facade.zig").step);
    standard.addImport("zxc_abi", b.createModule(.{ .root_source_file = parser_source.standard_abi, .target = target, .optimize = optimize }));

    const library = b.addLibrary(.{ .name = "zxc_compiler", .root_module = module });

    const frontend_tests = b.addTest(.{
        .name = "zx-frontend-tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/root.zig"),
            .target = target,
            .optimize = optimize,
            .strip = if (optimize == .safe) true else null,
            .imports = &.{
                .{ .name = "compiler", .module = frontend },
                .{ .name = "zx", .module = core },
            },
        }),
    });

    linkGenerated(frontend_tests, natives);

    const run_frontend_tests = b.addRunArtifact(frontend_tests);
    const frontend_test_step = b.step("test-frontend", "Run ZX grammar and semantic analysis tests");

    frontend_test_step.dependOn(&run_frontend_tests.step);
    b.installArtifact(library);

    const integration_tests = b.addTest(.{ .name = "zx-integration-tests", .root_module = b.createModule(.{
        .root_source_file = b.path("tests/integration_root.zig"),
        .target = target,
        .optimize = optimize,
        .strip = if (optimize == .safe) true else null,
        .imports = &.{.{ .name = "compiler", .module = module }},
    }) });

    linkGenerated(integration_tests, natives);

    const run_integration_tests = b.addRunArtifact(integration_tests);
    const test_step = b.step("test", "Run compiler language and API tests");

    test_step.dependOn(&run_rx_tests.step);
    test_step.dependOn(&run_frontend_tests.step);
    test_step.dependOn(&run_integration_tests.step);
}

fn linkGenerated(artifact: *std.Build.Step.Compile, natives: @import("build/parser.zig").Shared) void {
    if (natives.objects) |objects| artifact.root_module.addImport("zxc_generated_objects", objects);
}
