const std = @import("std");

// CAP = 4 holds ReleaseSmall zxc-bootstrap <= 13.00 MB until per-partition ABI duplication shrinks.
fn defaultGeneratedPartitions(target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) u32 {
    if (!target.query.isNative()) return 0;
    if (optimize == .debug) return 64;

    if (optimize == .safe or optimize == .small or optimize == .fast) {
        const cpus: u32 = @intCast(std.Thread.getCpuCount() catch 4);

        return @min(@max(cpus, 4), 4);
    }

    return 0;
}

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const stage0 = b.option([]const u8, "stage0", "Pinned bootstrap generator executable") orelse "";
    const prebuilt_zxc = b.option([]const u8, "zxc", "Reuse an existing prebuilt zxc executable instead of compiling zxc") orelse "";
    const partitions = b.option(u32, "generated-partitions", "Compile generated bootstrap functions as this many separately cached objects (default 64 in Debug, min(max(cpus, 4), 4) in native Safe/Small/Fast, otherwise 0 = one unit)") orelse defaultGeneratedPartitions(target, optimize);
    const compiler = b.dependency("compiler", .{ .target = target, .optimize = optimize, .stage0 = stage0, .@"generated-partitions" = partitions });
    const pkgs = b.dependency("pkgs", .{ .target = target, .optimize = optimize, .stage0 = stage0, .@"share-compiler-standard" = true, .@"generated-partitions" = partitions });
    const module = compiler.module("compiler");
    const standard = compiler.module("standard");
    const generated_objects = compiler.builder.modules.get("generated_objects");
    const core = module.import_table.get("zx").?;
    const cli_source = @import("build/source.zig").create(b, compiler, pkgs, target, optimize);
    const napi = b.dependency("napi", .{ .target = target, .optimize = optimize });

    const host = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .strip = if (optimize == .safe or optimize == .fast) true else null,
        .imports = &.{
            .{ .name = "cli_source", .module = cli_source },
            .{ .name = "rx", .module = compiler.module("rx") },
            .{ .name = "rx_analysis", .module = compiler.module("rx_analysis") },
            .{ .name = "lint", .module = compiler.module("lint") },
            .{ .name = "pkgs", .module = pkgs.module("pkgs") },
            .{ .name = "pkgs_source", .module = pkgs.module("pkgs").import_table.get("pkgs_source").? },
            .{ .name = "compiler", .module = module },
            .{ .name = "napi_resources", .module = napi.module("resources") },
            .{ .name = "zx", .module = core },
        },
    });

    host.addImport("package_store", @import("build/source.zig").store(b, target, optimize, core, pkgs.module("pkgs"), cli_source));
    host.addImport("backend_protocol", @import("build/source.zig").backend(b, core, target, optimize, cli_source));
    host.addImport("watch_inputs", @import("build/source.zig").observations(b, core, target, optimize, cli_source));
    host.addImport("artifact_io", b.modules.get("artifact_io").?);

    const publication = b.addModule("publication_host", .{
        .root_source_file = b.path("src/cli/publication/directory.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zx", .module = host.import_table.get("zx").? },
        },
    });

    host.addImport("publication_host", publication);
    host.import_table.get("cli_source").?.addImport("publication_host", publication);
    publication.addImport("publication_abi", host.import_table.get("cli_source").?.import_table.get("zxc_abi").?);

    const native_resources = b.createModule(.{
        .root_source_file = b.path("src/cli/native_sources.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "watch_inputs", .module = host.import_table.get("watch_inputs").? },
            .{ .name = "cli_source", .module = host.import_table.get("cli_source").? },
            .{ .name = "publication_host", .module = publication },
            .{ .name = "zx", .module = host.import_table.get("zx").? },
        },
    });

    host.addImport("native_resource_host", native_resources);
    native_resources.addImport("native_resource_abi", host.import_table.get("cli_source").?.import_table.get("zxc_abi").?);

    for ([_][]const u8{
        "package_workspace_host",
        "native_build_host",
    }) |name| cli_source.addImport(name, host);

    host.addImport("cli_abi", cli_source.import_table.get("zxc_abi").?);

    const yaml = @import("build/yaml.zig").link(b, host, target, optimize);

    if (b.option(bool, "strip", "Omit debug information from hand-written zxc code as well (generated modules already omit it); faster and lighter to compile, without source locations in stack traces")) |strip| host.strip = strip;

    const cache_identity = @import("build/cache_identity.zig").create(b, target, optimize, compiler, pkgs);

    host.addImport("cache_identity", cache_identity.module(b, partitions == 0));

    const pkgs_index = pkgs.namedLazyPath("index");
    const bundle = @import("build/toolchain.zig").create(b, target, pkgs_index, b.dependency("zxc_std", .{}).builder.root.join(b.allocator, "src") catch @panic("OOM"), compiler.namedLazyPath("host_metadata_tool"));
    // Only release packages embed the official Zig archive. Other builds read it from this build cache, or take
    // the Zig executable named by ZXC_ZIG, so linking zxc does not copy the archive into the binary.
    const zig_archive = b.addOptions();

    zig_archive.addOption(bool, "embedded", b.option(bool, "embed-zig", "Embed the official Zig archive in zxc, as release packages do") orelse false);
    zig_archive.addOptionPath("path", bundle.zig_archive);
    // The path may be relative to the directory the build ran in.
    zig_archive.addOption([]const u8, "base", std.process.currentPathAlloc(b.graph.io, b.allocator) catch @panic("unable to read the working directory"));
    host.addImport("bundle", bundle.module);

    const toolchain = b.addModule("toolchain_cache", .{
        .root_source_file = b.path("src/cli/toolchain.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "bundle", .module = bundle.module },
            .{ .name = "cli_source", .module = cli_source },
            .{ .name = "cli_abi", .module = cli_source.import_table.get("zxc_abi").? },
            .{ .name = "zx", .module = core },
        },
    });

    toolchain.addOptions("zig_archive", zig_archive);
    host.addImport("toolchain_cache", toolchain);
    cli_source.addImport("toolchain_host", toolchain);

    const binary: @import("build/binary.zig").Binary = if (prebuilt_zxc.len != 0) blk: {
        const resolved_zxc = if (std.fs.path.isAbsolute(prebuilt_zxc))
            prebuilt_zxc
        else cwd_blk: {
            const cwd = std.process.currentPathAlloc(b.graph.io, b.allocator) catch @panic("unable to read the working directory");

            break :cwd_blk std.fs.path.resolve(b.allocator, &.{ cwd, prebuilt_zxc }) catch @panic("OOM");
        };

        break :blk .{ .file = .{ .cwd_relative = resolved_zxc } };
    } else @import("build/binary.zig").create(b, target, optimize, .{
        .host = host,
        .yaml = yaml,
        .cache_identity = cache_identity,
        .partitions = if (partitions == 0) null else generated_objects.?,
        .self_hosted_partitions = compiler.builder.named_lazy_paths.get("generated_objects_self_hosted"),
        .partition_count = partitions,
    });

    b.addNamedLazyPath("pkgs_index", pkgs_index);
    b.addNamedLazyPath("zxc", binary.path());

    if (prebuilt_zxc.len == 0) binary.install(b);

    const host_compiler = if (target.query.isNative()) null else b.dependency("compiler", .{ .target = b.graph.host, .optimize = optimize, .stage0 = stage0 });

    const std_bundle_gen = b.addExecutable(.{ .name = "std-bundle-generator", .root_module = b.createModule(.{
        .root_source_file = b.path("build/std_bundle/main.zig"),
        .target = if (target.query.isNative()) target else b.graph.host,
        .optimize = optimize,
        .strip = if (optimize == .safe or optimize == .fast) true else null,
        .imports = &.{.{ .name = "compiler", .module = if (host_compiler) |hc| hc.module("compiler") else module }},
    }) });

    if (if (host_compiler) |hc| hc.builder.modules.get("generated_objects") else generated_objects) |objects| std_bundle_gen.root_module.addImport("zxc_generated_objects", objects);

    const run_std_bundle = b.addRunArtifact(std_bundle_gen);
    const std_bundle_file = run_std_bundle.addOutputFileArg("std.zxcir");

    b.addNamedLazyPath("std_bundle", std_bundle_file);
    b.getInstallStep().dependOn(&b.addInstallFile(std_bundle_file, "share/zxc/std.zxcir").step);

    const runtime_tests_module = b.createModule(.{ .root_source_file = b.path("tests/runtime/generated_test.zig"), .target = target, .optimize = optimize });

    for ([_][]const u8{ "collections", "transforms", "optional", "enums", "spread", "spread_nested", "subscript", "modules", "splice", "arithmetic", "short_circuit", "operators", "control_flow", "aggregate_values", "string_values", "collection_boundaries", "void_return", "splice_ranges", "overwritten_evaluation", "numeric_u8", "numeric_u16", "numeric_u32", "numeric_u64", "numeric_i32", "numeric_i64", "numeric_f32", "numeric_f64" }) |case_name| {
        const compile_case = binary.run(b);

        compile_case.setCwd(b.path("."));
        compile_case.addFileArg(b.path(b.fmt("tests/runtime/cases/{s}.zx", .{case_name})));
        compile_case.addArg("--out");

        const output_file = compile_case.addOutputFileArg(b.fmt("{s}.zig", .{case_name}));

        runtime_tests_module.addImport(case_name, b.createModule(.{
            .root_source_file = output_file,
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "zxc_standard", .module = standard }},
        }));
    }

    const external_generator = b.addExecutable(.{ .name = "external-generator", .root_module = b.createModule(.{
        .root_source_file = b.path("tests/runtime/generate_external.zig"),
        .target = target,
        .optimize = optimize,
        .strip = if (optimize == .safe or optimize == .fast) true else null,
        .imports = &.{.{ .name = "compiler", .module = module }},
    }) });

    if (generated_objects) |objects| external_generator.root_module.addImport("zxc_generated_objects", objects);

    const generate_external = b.addRunArtifact(external_generator);
    const external_file = generate_external.addOutputFileArg("external.zig");
    const external_types = generate_external.addOutputFileArg("abi.zig");
    const external_abi = b.createModule(.{ .root_source_file = external_types, .target = target, .optimize = optimize });

    const native_fixture = b.createModule(.{
        .root_source_file = b.path("tests/runtime/native_fixture.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "zxc_abi", .module = external_abi }},
    });

    const external = b.createModule(.{
        .root_source_file = external_file,
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zxc_abi", .module = external_abi },
            .{ .name = "native_fixture", .module = native_fixture },
        },
    });

    runtime_tests_module.addImport("external", external);

    const store_generator = b.addExecutable(.{ .name = "store-generator", .root_module = b.createModule(.{
        .root_source_file = b.path("tests/runtime/generate_store.zig"),
        .target = target,
        .optimize = optimize,
        .strip = if (optimize == .safe or optimize == .fast) true else null,
        .imports = &.{.{ .name = "compiler", .module = module }},
    }) });

    if (generated_objects) |objects| store_generator.root_module.addImport("zxc_generated_objects", objects);

    const generate_store = b.addRunArtifact(store_generator);
    const store_file = generate_store.addOutputFileArg("store.zig");

    const store_tests = b.addTest(.{ .name = "zx-store-tests", .root_module = b.createModule(.{
        .root_source_file = b.path("tests/runtime/store_test.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "store", .module = b.createModule(.{
            .root_source_file = store_file,
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "zxc_standard", .module = standard }},
        }) }},
    }) });

    const run_store_tests = b.addRunArtifact(store_tests);

    b.step("test-stores", "Run generated Store snapshot and commit tests").dependOn(&run_store_tests.step);

    const runtime_tests = b.addTest(.{ .name = "zx-runtime-tests", .root_module = runtime_tests_module });
    const run_runtime_tests = b.addRunArtifact(runtime_tests);

    b.step("test-runtime", "Run generated ZX runtime regression cases").dependOn(&run_runtime_tests.step);

    const run_cache_identity_tests = cache_identity.addTest(b);

    b.step("test-cache-identity", "Run cache identity stdlib and package index regression tests").dependOn(&run_cache_identity_tests.step);

    const test_step = b.step("test", "Run CLI generated program regressions");

    test_step.dependOn(&run_cache_identity_tests.step);
    test_step.dependOn(&run_runtime_tests.step);
    test_step.dependOn(&run_store_tests.step);

    const generate = binary.run(b);

    generate.addFileArg(b.path("examples/quote.zx"));
    generate.addArg("--out");

    const generated = generate.addOutputFileArg("quote.zig");

    const example = b.addExecutable(.{
        .name = "zx-example",
        .root_module = b.createModule(.{
            .root_source_file = b.path("examples/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "quote", .module = b.createModule(.{
                .root_source_file = generated,
                .imports = &.{.{ .name = "zxc_standard", .module = standard }},
                .target = target,
                .optimize = optimize,
            }) }},
        }),
    });

    b.installArtifact(example);

    const run_example = b.addRunArtifact(example);
    const example_step = b.step("example", "Compile and run the ZX example");

    example_step.dependOn(&run_example.step);
}
