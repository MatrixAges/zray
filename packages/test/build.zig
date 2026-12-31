const std = @import("std");
const consolidate = @import("build/consolidate.zig");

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

    const optimize = b.option(
        std.builtin.OptimizeMode,
        "optimize",
        "Prioritize performance, safety, or binary size",
    ) orelse .safe;

    const stage0 = b.option([]const u8, "stage0", "Pinned bootstrap generator executable") orelse "";
    const zxc = b.option([]const u8, "zxc", "Reuse an existing prebuilt zxc executable instead of compiling zxc") orelse "";

    const resolved_zxc = if (zxc.len == 0 or std.fs.path.isAbsolute(zxc))
        zxc

    else blk: {
        const cwd = std.process.currentPathAlloc(b.graph.io, b.allocator) catch @panic("unable to read the working directory");

        break :blk std.fs.path.resolve(b.allocator, &.{ cwd, zxc }) catch @panic("OOM");
    };

    const partitions = b.option(u32, "generated-partitions", "Compile generated bootstrap functions as this many separately cached objects (default 64 in Debug, min(max(cpus, 4), 4) in native Safe/Small/Fast, otherwise 0 = one unit)") orelse defaultGeneratedPartitions(target, optimize);
    const compiler = b.dependency("compiler", .{ .target = target, .optimize = optimize, .stage0 = stage0, .@"generated-partitions" = partitions });
    const zig_archive = b.option([]const u8, "zig-archive", "Official Zig archive for the zxc host");
    const cli_dependency = if (zig_archive) |path| b.dependency("cli", .{ .target = target, .optimize = optimize, .@"zig-archive" = path, .stage0 = stage0, .zxc = resolved_zxc, .@"generated-partitions" = partitions }) else b.dependency("cli", .{ .target = target, .optimize = optimize, .stage0 = stage0, .zxc = resolved_zxc, .@"generated-partitions" = partitions });
    const pkgs = b.dependency("pkgs", .{ .target = target, .optimize = optimize, .stage0 = stage0, .@"share-compiler-standard" = true, .@"generated-partitions" = partitions });
    const test_step = b.step("test", "Run ZX conformance tests");
    const suites = @import("build/catalog.zig").load(b);
    const parser_programs = @import("build/parser_programs.zig").create(b, compiler, target, optimize);
    const allocation_testing = consolidate.createAllocationTesting(b, target, optimize);

    const type_column_fixture = b.createModule(.{
        .root_source_file = b.path("tests/support/type_column_fixture.zig"),
        .target = target,
        .optimize = optimize,
    });

    const compiler_mod = compiler.module("compiler");

    if (compiler.builder.modules.get("generated_objects")) |objects| {
        compiler_mod.addImport("zxc_generated_objects", objects);
        compiler.module("frontend").addImport("zxc_generated_objects", objects);
        compiler.module("rx").addImport("zxc_generated_objects", objects);
        compiler.module("rx_analysis").addImport("zxc_generated_objects", objects);
    }

    test_step.dependOn(@import("build/types_sharding.zig").add(b, compiler, target, optimize));
    test_step.dependOn(@import("build/function_analysis.zig").add(b, compiler, target, optimize));
    test_step.dependOn(@import("build/function_updates.zig").add(b, compiler, target, optimize));
    test_step.dependOn(@import("build/predicates.zig").add(b, compiler, target, optimize));
    test_step.dependOn(@import("build/predicate_allocation.zig").add(b, compiler, target, optimize));
    test_step.dependOn(@import("build/filter_result_kind.zig").add(b, compiler, target, optimize));
    test_step.dependOn(@import("build/context_effects.zig").add(b, compiler, target, optimize));
    test_step.dependOn(@import("build/context_borrow.zig").add(b, compiler, target, optimize));
    test_step.dependOn(@import("build/field_facts.zig").add(b, compiler, target, optimize));
    test_step.dependOn(@import("build/callback_arguments.zig").add(b, compiler, target, optimize));
    test_step.dependOn(@import("build/reduce_initial.zig").add(b, compiler, target, optimize));
    test_step.dependOn(@import("build/reduce_runtime.zig").add(b, cli_dependency, target, optimize));
    test_step.dependOn(@import("build/multiple_append.zig").add(b, compiler, target, optimize));
    test_step.dependOn(@import("build/store_ownership_proof.zig").add(b, compiler, target, optimize));

    const bitwise_wrapping_step = @import("build/bitwise_wrapping.zig").add(b, compiler, target, optimize);

    test_step.dependOn(bitwise_wrapping_step);
    test_step.dependOn(@import("build/simd_vectors.zig").add(b, compiler, target, optimize));
    test_step.dependOn(@import("build/compaction_lexer.zig").add(b, compiler, target, optimize));
    test_step.dependOn(@import("build/writable_buffers.zig").add(b, compiler, target, optimize));

    const store_reclamation = @import("build/store_reclamation.zig").add(b, compiler, target, optimize);

    test_step.dependOn(store_reclamation);
    test_step.dependOn(@import("build/store_alias_lifetime.zig").add(b, compiler, target, optimize));
    test_step.dependOn(@import("build/cached_ownership.zig").add(b, compiler, target, optimize));
    test_step.dependOn(@import("build/field_ownership.zig").add(b, compiler, target, optimize));
    test_step.dependOn(@import("build/ownership_lifetimes.zig").add(b, cli_dependency, target, optimize));
    test_step.dependOn(@import("build/loan_report.zig").add(b, compiler, target, optimize, stage0));
    test_step.dependOn(@import("build/object_append.zig").add(b, compiler, target, optimize));
    test_step.dependOn(@import("build/object_reduce.zig").add(b, compiler, target, optimize));
    test_step.dependOn(@import("build/value_return.zig").add(b, compiler, target, optimize));
    test_step.dependOn(@import("build/owned_input.zig").add(b, compiler, target, optimize));
    test_step.dependOn(@import("build/process_entry.zig").add(b, cli_dependency, optimize));
    test_step.dependOn(@import("build/url_api_library.zig").add(b, cli_dependency, optimize));

    const wasm_protocol_step = b.step("test-wasm-protocol", "Execute WebAssembly scalar JSON state lifecycle and WASI contracts");
    const napi_protocol_step = b.step("test-napi-protocol", "Execute Node addon scalar collection exception and Worker contracts");
    const napi_bindings_step = b.step("test-napi-bindings", "Validate Node module declarations loading and publication protection");
    const simd_semantics_step = b.step("test-simd-semantics", "Execute floating-point SIMD tails scalar fallbacks and WASM targets");

    for ([_][]const u8{ "wasm", "napi", "napi_bindings", "simd" }, [_]*std.Build.Step{ wasm_protocol_step, napi_protocol_step, napi_bindings_step, simd_semantics_step }) |name, owner| {
        const run = b.addSystemCommand(&.{ "node", "--expose-gc" });
        const bindings = std.mem.eql(u8, name, "napi_bindings");
        const fixtures = if (bindings) "napi" else name;

        consolidate.trackDirectory(b, run, b.fmt("tests/targets/{s}", .{name})) catch @panic("cannot enumerate target inputs");
        run.addFileInput(b.path("tests/targets/app_entry.ts"));

        if (bindings) {
            consolidate.trackDirectory(b, run, "tests/targets/napi") catch @panic("cannot enumerate N-API inputs");
        } else if (std.mem.eql(u8, name, "simd")) {
            run.addFileInput(b.path("tests/targets/napi/load.ts"));
            run.addFileInput(b.path("tests/targets/wasm/host.ts"));
        }

        run.addFileArg(b.path(b.fmt("tests/targets/{s}/run_test.ts", .{name})));
        run.addFileArg(cli_dependency.namedLazyPath("zxc"));
        run.addDirectoryArg(b.path(b.fmt("tests/targets/{s}/fixtures", .{fixtures})));
        if (bindings) run.addFileArg(b.path("tests/targets/napi_bindings/fixtures/consumer.mts"));

        run.addArg(@tagName(optimize));
        run.expectExitCode(0);
        owner.dependOn(&run.step);
    }

    test_step.dependOn(wasm_protocol_step);
    test_step.dependOn(napi_protocol_step);
    test_step.dependOn(napi_bindings_step);
    test_step.dependOn(simd_semantics_step);
    test_step.dependOn(@import("build/gateway.zig").add(b, cli_dependency, compiler, target, optimize));
    test_step.dependOn(@import("build/frontend.zig").add(b, compiler, target, optimize, suites.frontend));
    test_step.dependOn(@import("build/scanner_metadata.zig").add(b, compiler, target, optimize));
    test_step.dependOn(@import("build/type_parser.zig").add(b, parser_programs, compiler, target, optimize));
    test_step.dependOn(@import("build/type_resolution.zig").add(b, compiler, target, optimize));
    test_step.dependOn(@import("build/type_query.zig").add(b, compiler, target, optimize));
    test_step.dependOn(@import("build/function_effects.zig").add(b, compiler, target, optimize));
    test_step.dependOn(@import("build/native_modules.zig").add(b, compiler, target, optimize));
    test_step.dependOn(@import("build/template_preparation.zig").add(b, parser_programs, compiler, target, optimize));
    test_step.dependOn(@import("build/expression_preparation.zig").add(b, parser_programs, compiler, target, optimize));
    test_step.dependOn(@import("build/import_paths.zig").add(b, cli_dependency, compiler, target, optimize));

    const mp1_paths_step = b.step("test-mp1-paths", "Validate MP-1 scoped package ~scope/pkg, ..N/, ^<dir>/, and @<prefix>/ module paths");

    const mp1_paths_mod = b.createModule(.{
        .root_source_file = b.path("tests/modules/mp1_module_paths_test.zig"),
        .target = target,
        .optimize = optimize,
        .strip = if (optimize == .safe or optimize == .fast) true else null,
        .imports = &.{
            .{ .name = "compiler", .module = compiler_mod },
            .{ .name = "rx", .module = compiler.module("rx") },
            .{ .name = "rx_analysis", .module = compiler.module("rx_analysis") },
        },
    });

    const mp1_paths_test = b.addTest(.{
        .name = "mp1-paths-tests",
        .root_module = mp1_paths_mod,
    });

    mp1_paths_step.dependOn(&b.addRunArtifact(mp1_paths_test).step);
    test_step.dependOn(mp1_paths_step);

    const mp2_prefixes_step = b.step("test-mp2-prefixes", "Validate MP-2a ZX import prefix and RX <Prefix> local path prefixes");

    const mp2_prefixes_mod = b.createModule(.{
        .root_source_file = b.path("tests/modules/mp2_local_prefixes_test.zig"),
        .target = target,
        .optimize = optimize,
        .strip = if (optimize == .safe or optimize == .fast) true else null,
        .imports = &.{
            .{ .name = "compiler", .module = compiler_mod },
            .{ .name = "rx", .module = compiler.module("rx") },
            .{ .name = "rx_analysis", .module = compiler.module("rx_analysis") },
        },
    });

    const mp2_prefixes_test = b.addTest(.{
        .name = "mp2-prefixes-tests",
        .root_module = mp2_prefixes_mod,
    });

    mp2_prefixes_step.dependOn(&b.addRunArtifact(mp2_prefixes_test).step);
    test_step.dependOn(mp2_prefixes_step);
    test_step.dependOn(@import("build/import_order.zig").add(b, cli_dependency, compiler, target, optimize));
    test_step.dependOn(@import("build/runtime.zig").add(b, compiler, cli_dependency, target, optimize, suites.runtime));
    test_step.dependOn(@import("build/object_shorthand.zig").add(b, compiler, target, optimize, suites.runtime));
    test_step.dependOn(@import("build/iterate.zig").add(b, cli_dependency, compiler, target, optimize));
    test_step.dependOn(@import("build/loop_initial_ownership.zig").add(b, compiler, target, optimize));
    test_step.dependOn(@import("build/loop_call_origins.zig").add(b, compiler, target, optimize));
    test_step.dependOn(@import("build/reverse_ownership.zig").add(b, compiler, target, optimize));
    test_step.dependOn(@import("build/iterate_buffer.zig").add(b, cli_dependency, target, optimize));
    test_step.dependOn(@import("build/aggregate_loop.zig").add(b, compiler, target, optimize));
    test_step.dependOn(@import("build/loop_columns.zig").add(b, compiler, target, optimize));
    test_step.dependOn(@import("build/nested_buffer.zig").add(b, compiler, target, optimize));
    test_step.dependOn(@import("build/product_transfer.zig").add(b, compiler, target, optimize));
    test_step.dependOn(@import("build/modular_loop.zig").add(b, compiler, target, optimize));
    test_step.dependOn(@import("build/bytes_index.zig").add(b, compiler, target, optimize));
    test_step.dependOn(@import("build/u64_map.zig").add(b, compiler, target, optimize));

    const arena_step = b.step("test-arena", "Validate ScratchArena in-place rawResize growth");

    const arena_mod = b.createModule(.{
        .root_source_file = b.path("tests/core/arena_test.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "zx", .module = compiler.module("frontend").import_table.get("zx").? }},
    });

    arena_mod.addImport("allocation_testing", allocation_testing);

    const memory = arena_mod.import_table.get("zx").?.import_table.get("memory").?;

    test_step.dependOn(@import("build/rt_debug.zig").add(b, cli_dependency, target, memory, allocation_testing));

    const string_interner_mod = b.createModule(.{
        .root_source_file = b.path("tests/core/string_interner_test.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zx", .module = compiler.module("frontend").import_table.get("zx").? },
            .{ .name = "allocation_testing", .module = allocation_testing },
        },
    });

    const external_table_mod = b.createModule(.{
        .root_source_file = b.path("tests/core/external_table_test.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "zx", .module = compiler.module("frontend").import_table.get("zx").? }},
    });

    test_step.dependOn(arena_step);
    test_step.dependOn(@import("build/deep_state_updates.zig").add(b, compiler, target, optimize));
    test_step.dependOn(@import("build/state_threading.zig").add(b, compiler, target, optimize));
    test_step.dependOn(@import("build/detached_reader.zig").add(b, compiler, target, optimize));
    test_step.dependOn(@import("build/native_value_boundary.zig").add(b, compiler, target, optimize));
    test_step.dependOn(@import("build/native_borrowed_runtime.zig").add(b, compiler, target, optimize));
    test_step.dependOn(@import("build/iterate_calls.zig").add(b, compiler, cli_dependency, target, optimize));
    test_step.dependOn(@import("build/loop_policy.zig").add(b, compiler, cli_dependency, target, optimize));
    test_step.dependOn(@import("build/rx_value_policy.zig").add(b, compiler, cli_dependency, target, optimize));
    test_step.dependOn(@import("build/rx_task_output.zig").add(b, compiler, cli_dependency, target, optimize));
    test_step.dependOn(@import("build/typed_try.zig").add(b, compiler, target, optimize));
    test_step.dependOn(@import("build/throw_tests.zig").add(b, compiler, target, optimize));
    test_step.dependOn(@import("build/scalar_wrapper.zig").add(b, compiler, target, optimize));
    test_step.dependOn(@import("build/tagged_union.zig").add(b, compiler, target, optimize));
    test_step.dependOn(@import("build/recursive_types.zig").add(b, compiler, target, optimize));
    test_step.dependOn(@import("build/slice_views.zig").add(b, compiler, target, optimize));

    const native_reference_tests = @import("build/native_references.zig").add(b, compiler, target, optimize);

    native_reference_tests.dependOn(@import("build/native_reference_targets.zig").add(b, cli_dependency, optimize));
    test_step.dependOn(native_reference_tests);
    test_step.dependOn(@import("build/tasks.zig").add(b, compiler, target, optimize));
    test_step.dependOn(@import("build/safety.zig").add(b, compiler, cli_dependency, target, optimize, suites.safety));
    test_step.dependOn(@import("build/stores.zig").add(b, compiler, target, optimize, suites.stores));
    test_step.dependOn(@import("build/evaluation_order.zig").add(b, compiler, target, optimize, suites.evaluation_order));

    const expression_step = b.step("test-expression-bindings", "Validate standalone expression binding paths and programs");

    const expression_mod = b.createModule(.{
        .root_source_file = b.path("tests/expressions/bindings/input_test.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "compiler", .module = compiler_mod },
            .{ .name = "allocation_testing", .module = allocation_testing },
        },
    });

    test_step.dependOn(expression_step);

    const store_loop = @import("build/rx_store_runtime.zig").addLoop(b, compiler, cli_dependency, target, optimize);

    store_reclamation.dependOn(store_loop.batch);
    test_step.dependOn(@import("build/rx_runtime.zig").add(b, compiler, target, optimize, store_loop.batch));
    test_step.dependOn(store_loop.loop);
    test_step.dependOn(@import("build/rx_parallel_runtime.zig").add(b, compiler, target, optimize));
    test_step.dependOn(@import("build/rx_parallel_inference.zig").add(b, compiler, target, optimize));
    test_step.dependOn(@import("build/expression_runtime.zig").add(b, compiler, target, optimize));

    const contracts_step = b.step("test-contracts", "Validate contract analysis and code generation gates");

    const contracts_mod = consolidate.addDirectoryTestModule(b, "tests/contracts", &.{ "contracts", "ir" }, target, optimize, &.{
        .{ .name = "compiler", .module = compiler_mod },
        .{ .name = "allocation_testing", .module = allocation_testing },
    });

    test_step.dependOn(contracts_step);

    const cz1_step = b.step("test-cz1", "Validate CZ-1/CZ-2/CZ-5 compact precedence, hex float, and small error codegen");

    const cz1_mod = b.createModule(.{
        .root_source_file = b.path("tests/midend/cz1_compact_codegen_test.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "compiler", .module = compiler_mod },
        },
    });

    const midend_opt_step = b.step("test-midend-opt", "Validate mid-end inlining, SROA, in-place loop state, and block folding optimizations");

    const midend_opt_mod = b.createModule(.{
        .root_source_file = b.path("tests/ir/s2c1_midend_test.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "compiler", .module = compiler_mod },
        },
    });

    const midend_opt_bce_mod = b.createModule(.{
        .root_source_file = b.path("tests/ir/s2c2_bce_effects_test.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "compiler", .module = compiler_mod },
        },
    });

    const midend_opt_inplace_mod = b.createModule(.{
        .root_source_file = b.path("tests/ir/s2c2b_inplace_test.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "compiler", .module = compiler_mod },
        },
    });

    const s4a2_slice_mod = b.createModule(.{
        .root_source_file = b.path("tests/ir/s4a2_slice_test.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "compiler", .module = compiler_mod },
        },
    });

    const loop_string_copy_step = b.step("test-loop-string-copy", "Validate loop string append fusion and loop-copy diagnostics");

    const s4a2b_loop_string_copy_mod = b.createModule(.{
        .root_source_file = b.path("tests/collections/s4a2b_loop_string_copy_test.zig"),
        .target = target,
        .optimize = optimize,
        .strip = if (optimize == .safe or optimize == .fast) true else null,
        .imports = &.{
            .{ .name = "compiler", .module = compiler_mod },
        },
    });

    const s4a2b_loop_string_copy_test = b.addTest(.{
        .name = "loop-string-copy-tests",
        .root_module = s4a2b_loop_string_copy_mod,
    });

    loop_string_copy_step.dependOn(&b.addRunArtifact(s4a2b_loop_string_copy_test).step);

    const ergonomics_step = b.step("test-ergonomics", "Validate zero-new-IR builtin properties, pair properties, ordinals, and variadic pick/omit");

    const ergonomics_mod = b.createModule(.{
        .root_source_file = b.path("tests/ergonomics/builtin_properties_test.zig"),
        .target = target,
        .optimize = optimize,
        .strip = if (optimize == .safe or optimize == .fast) true else null,
        .imports = &.{
            .{ .name = "compiler", .module = compiler_mod },
            .{ .name = "rx", .module = compiler.module("rx") },
            .{ .name = "rx_analysis", .module = compiler.module("rx_analysis") },
        },
    });

    const ergonomics_test = b.addTest(.{
        .name = "ergonomics-tests",
        .root_module = ergonomics_mod,
    });

    ergonomics_step.dependOn(&b.addRunArtifact(ergonomics_test).step);
    test_step.dependOn(ergonomics_step);

    const fs2b_step = b.step("test-fs2b", "Run FS-2b atomic and aligned/page memory tests");

    const fs2b_mod = b.createModule(.{
        .root_source_file = b.path("tests/ergonomics/fs2b_system_memory_test.zig"),
        .target = target,
        .optimize = optimize,
        .strip = if (optimize == .safe or optimize == .fast) true else null,
        .imports = &.{
            .{ .name = "compiler", .module = compiler_mod },
            .{ .name = "rx", .module = compiler.module("rx") },
            .{ .name = "rx_analysis", .module = compiler.module("rx_analysis") },
        },
    });

    const fs2b_test = b.addTest(.{
        .name = "fs2b-tests",
        .root_module = fs2b_mod,
    });

    fs2b_step.dependOn(&b.addRunArtifact(fs2b_test).step);
    test_step.dependOn(fs2b_step);

    const m2a_step = b.step("test-m2a", "Run M2-a writable AlignedSlice/PageRegion, FixedArray, and field align(N) tests");

    const m2a_mod = b.createModule(.{
        .root_source_file = b.path("tests/ergonomics/m2a_system_memory_test.zig"),
        .target = target,
        .optimize = optimize,
        .strip = if (optimize == .safe or optimize == .fast) true else null,
        .imports = &.{
            .{ .name = "compiler", .module = compiler_mod },
        },
    });

    const m2a_test = b.addTest(.{
        .name = "m2a-tests",
        .root_module = m2a_mod,
    });

    m2a_step.dependOn(&b.addRunArtifact(m2a_test).step);
    test_step.dependOn(m2a_step);

    const m2b_step = b.step("test-m2b", "Run M2-b items.parallelMap compiler, runtime, and safety tests");

    const m2b_mod = b.createModule(.{
        .root_source_file = b.path("tests/ergonomics/m2b_parallel_map_test.zig"),
        .target = target,
        .optimize = optimize,
        .strip = if (optimize == .safe or optimize == .fast) true else null,
        .imports = &.{
            .{ .name = "compiler", .module = compiler_mod },
            .{ .name = "rx", .module = compiler.module("rx") },
            .{ .name = "rx_analysis", .module = compiler.module("rx_analysis") },
        },
    });

    const m2b_test = b.addTest(.{
        .name = "m2b-tests",
        .root_module = m2b_mod,
    });

    m2b_step.dependOn(&b.addRunArtifact(m2b_test).step);
    test_step.dependOn(m2b_step);

    const m3_step = b.step("test-m3", "Run M3 Plan B C header translate-c E2E tests");
    const m3_run = b.addSystemCommand(&.{"node"});

    m3_run.addFileArg(b.path("tests/ergonomics/m3_c_translate_test.ts"));
    m3_run.addFileArg(cli_dependency.namedLazyPath("zxc"));
    m3_step.dependOn(&m3_run.step);
    test_step.dependOn(m3_step);

    const m4_step = b.step("test-m4", "Run M4-light generalized capability Provider static monomorphization tests");

    const m4_mod = b.createModule(.{
        .root_source_file = b.path("tests/ergonomics/m4_provider_monomorphization_test.zig"),
        .target = target,
        .optimize = optimize,
        .strip = if (optimize == .safe or optimize == .fast) true else null,
        .imports = &.{
            .{ .name = "compiler", .module = compiler_mod },
            .{ .name = "rx", .module = compiler.module("rx") },
            .{ .name = "rx_analysis", .module = compiler.module("rx_analysis") },
        },
    });

    const m4_test = b.addTest(.{
        .name = "m4-tests",
        .root_module = m4_mod,
    });

    m4_step.dependOn(&b.addRunArtifact(m4_test).step);
    test_step.dependOn(m4_step);

    const fs2c_step = b.step("test-fs2c", "Run FS-2c C-ABI export declaration tests");

    const fs2c_mod = b.createModule(.{
        .root_source_file = b.path("tests/ergonomics/fs2c_cabi_export_test.zig"),
        .target = target,
        .optimize = optimize,
        .strip = if (optimize == .safe or optimize == .fast) true else null,
        .imports = &.{
            .{ .name = "compiler", .module = compiler_mod },
        },
    });

    const fs2c_test = b.addTest(.{
        .name = "fs2c-tests",
        .root_module = fs2c_mod,
    });

    fs2c_step.dependOn(&b.addRunArtifact(fs2c_test).step);
    test_step.dependOn(fs2c_step);

    const fs2d_step = b.step("test-fs2d", "Run FS-2d privileged typed Zig std binding tests");
    const fs2d_options = b.addOptions();
    const cwd = std.process.currentPathAlloc(b.graph.io, b.allocator) catch @panic("OOM");

    const resolveRel = struct {
        fn call(alloc: std.mem.Allocator, base: []const u8, rel: []const u8) []const u8 {
            return std.fs.path.resolve(alloc, &.{ base, rel }) catch @panic("OOM");
        }
    }.call;

    fs2d_options.addOption([]const u8, "std_root_path", resolveRel(b.allocator, cwd, "../std/src/root.zig"));
    fs2d_options.addOption([]const u8, "sha256_backend_path", resolveRel(b.allocator, cwd, "../std/src/crypto/sha256.zig"));
    fs2d_options.addOption([]const u8, "bytes_backend_path", resolveRel(b.allocator, cwd, "../std/src/bytes/fast.zig"));

    const fs2d_mod = b.createModule(.{
        .root_source_file = b.path("tests/ergonomics/fs2d_privileged_bindings_test.zig"),
        .target = target,
        .optimize = optimize,
        .strip = if (optimize == .safe or optimize == .fast) true else null,
        .imports = &.{
            .{ .name = "compiler", .module = compiler_mod },
            .{ .name = "rx", .module = compiler.module("rx") },
            .{ .name = "rx_analysis", .module = compiler.module("rx_analysis") },
        },
    });

    fs2d_mod.addOptions("options", fs2d_options);

    const fs2d_test = b.addTest(.{
        .name = "fs2d-tests",
        .root_module = fs2d_mod,
    });

    fs2d_step.dependOn(&b.addRunArtifact(fs2d_test).step);
    test_step.dependOn(fs2d_step);

    const fs3a_step = b.step("test-fs3a", "Run FS-3a source-implemented capability and hook tests");

    const fs3a_mod = b.createModule(.{
        .root_source_file = b.path("tests/ergonomics/fs3a_source_capability_test.zig"),
        .target = target,
        .optimize = optimize,
        .strip = if (optimize == .safe or optimize == .fast) true else null,
        .imports = &.{
            .{ .name = "compiler", .module = compiler_mod },
            .{ .name = "rx", .module = compiler.module("rx") },
            .{ .name = "rx_analysis", .module = compiler.module("rx_analysis") },
        },
    });

    fs3a_mod.addOptions("options", fs2d_options);

    const fs3a_test = b.addTest(.{
        .name = "fs3a-tests",
        .root_module = fs3a_mod,
    });

    fs3a_step.dependOn(&b.addRunArtifact(fs3a_test).step);
    test_step.dependOn(fs3a_step);

    const dx123_step = b.step("test-dx123", "Run DX-1..3 diagnostic wording, detail, and CLI caret tests");
    const dx123_options = b.addOptions();

    dx123_options.addOptionPath("zxc_path", cli_dependency.namedLazyPath("zxc"));
    dx123_options.addOption([]const u8, "packages_path", resolveRel(b.allocator, cwd, ".."));

    const dx123_mod = b.createModule(.{
        .root_source_file = b.path("tests/ergonomics/dx123_diagnostics_test.zig"),
        .target = target,
        .optimize = optimize,
        .strip = if (optimize == .safe or optimize == .fast) true else null,
        .imports = &.{
            .{ .name = "compiler", .module = compiler_mod },
        },
    });

    dx123_mod.addOptions("options", dx123_options);

    const dx123_test = b.addTest(.{
        .name = "dx123-tests",
        .root_module = dx123_mod,
    });

    dx123_step.dependOn(&b.addRunArtifact(dx123_test).step);
    test_step.dependOn(dx123_step);

    const dx46_step = b.step("test-dx46", "Run DX-4 writable-buffer capacity diagnostics and DX-6(1) system-kind tests");

    const dx46_mod = b.createModule(.{
        .root_source_file = b.path("tests/ergonomics/dx46_capacity_exhaustiveness_test.zig"),
        .target = target,
        .optimize = optimize,
        .strip = if (optimize == .safe or optimize == .fast) true else null,
        .imports = &.{
            .{ .name = "compiler", .module = compiler_mod },
        },
    });

    const dx46_test = b.addTest(.{
        .name = "dx46-tests",
        .root_module = dx46_mod,
    });

    dx46_step.dependOn(&b.addRunArtifact(dx46_test).step);
    test_step.dependOn(dx46_step);

    const bounds_proof_step = b.step("test-bounds-proof", "Run AR-16/BT-12 bounds proof elimination, soundness, and dual-backend diff tests");

    const bounds_proof_mod = consolidate.addDirectoryTestModule(b, "tests/bounds", &.{ "bounds_elimination", "bounds_soundness" }, target, optimize, &.{
        .{ .name = "compiler", .module = compiler_mod },
    });

    const bounds_diff_run = b.addSystemCommand(&.{"node"});

    bounds_diff_run.addFileArg(b.path("tests/bounds/backend_diff_test.ts"));
    bounds_diff_run.addFileArg(cli_dependency.namedLazyPath("zxc"));
    bounds_diff_run.expectExitCode(0);
    bounds_proof_step.dependOn(consolidate.addTestRun(b, "bounds-proof", optimize, bounds_proof_mod));
    bounds_proof_step.dependOn(&bounds_diff_run.step);
    test_step.dependOn(bounds_proof_step);

    const doc_examples_step = b.step("test-doc-examples", "Validate official documentation standalone ZX/RX examples against zxc");
    const doc_examples_run = b.addSystemCommand(&.{"node"});

    doc_examples_run.addFileArg(b.path("tests/ergonomics/doc_examples_drift_test.ts"));
    doc_examples_run.addFileArg(cli_dependency.namedLazyPath("zxc"));
    doc_examples_run.addDirectoryArg(b.path("../.."));
    doc_examples_step.dependOn(&doc_examples_run.step);
    test_step.dependOn(doc_examples_step);

    const kit_pilot_step = b.step("test-kit-pilot", "Validate packages/kit pilot structures against zxc");
    const kit_pilot_run = b.addSystemCommand(&.{"node"});

    kit_pilot_run.addFileArg(b.path("tests/kit/pilot/pilot_test.ts"));
    kit_pilot_run.addFileArg(cli_dependency.namedLazyPath("zxc"));
    kit_pilot_run.addDirectoryArg(b.path("../.."));
    kit_pilot_step.dependOn(&kit_pilot_run.step);
    test_step.dependOn(kit_pilot_step);

    const kit_containers_step = b.step("test-kit-containers", "Validate packages/kit KIT-2 11 container and compact structures against zxc");
    const kit_containers_run = b.addSystemCommand(&.{"node"});

    kit_containers_run.addFileArg(b.path("tests/kit/containers/containers_test.ts"));
    kit_containers_run.addFileArg(cli_dependency.namedLazyPath("zxc"));
    kit_containers_run.addDirectoryArg(b.path("../.."));
    kit_containers_step.dependOn(&kit_containers_run.step);
    test_step.dependOn(kit_containers_step);

    const kit_ordered_step = b.step("test-kit-ordered", "Validate packages/kit KIT-3 6 Domain II ordered, range, and matrix structures against zxc");
    const kit_ordered_run = b.addSystemCommand(&.{"node"});

    kit_ordered_run.addFileArg(b.path("tests/kit/ordered/ordered_test.ts"));
    kit_ordered_run.addFileArg(cli_dependency.namedLazyPath("zxc"));
    kit_ordered_run.addDirectoryArg(b.path("../.."));
    kit_ordered_step.dependOn(&kit_ordered_run.step);
    test_step.dependOn(kit_ordered_step);

    const kit_text_step = b.step("test-kit-text", "Validate packages/kit KIT-4 Domain IV 6 text and search structures against zxc");
    const kit_text_run = b.addSystemCommand(&.{"node"});

    kit_text_run.addFileArg(b.path("tests/kit/text/text_test.ts"));
    kit_text_run.addFileArg(cli_dependency.namedLazyPath("zxc"));
    kit_text_run.addDirectoryArg(b.path("../.."));
    kit_text_step.dependOn(&kit_text_run.step);
    test_step.dependOn(kit_text_step);

    const kit_spatial_step = b.step("test-kit-spatial", "Validate packages/kit KIT-4 Domain V 4 spatial and metric structures against zxc");
    const kit_spatial_run = b.addSystemCommand(&.{"node"});

    kit_spatial_run.addFileArg(b.path("tests/kit/spatial/spatial_test.ts"));
    kit_spatial_run.addFileArg(cli_dependency.namedLazyPath("zxc"));
    kit_spatial_run.addDirectoryArg(b.path("../.."));
    kit_spatial_step.dependOn(&kit_spatial_run.step);
    test_step.dependOn(kit_spatial_step);

    const kit_graph_step = b.step("test-kit-graph", "Validate packages/kit KIT-5 Domain VI graph container and CSR algorithms against zxc");
    const kit_graph_run = b.addSystemCommand(&.{"node"});

    kit_graph_run.addFileArg(b.path("tests/kit/graph/graph_test.ts"));
    kit_graph_run.addFileArg(cli_dependency.namedLazyPath("zxc"));
    kit_graph_run.addDirectoryArg(b.path("../.."));
    kit_graph_step.dependOn(&kit_graph_run.step);
    test_step.dependOn(kit_graph_step);

    const kit_persistent_step = b.step("test-kit-persistent", "Validate packages/kit KIT-5 persistent HAMT, vector trie, stack, and history against zxc");
    const kit_persistent_run = b.addSystemCommand(&.{"node"});

    kit_persistent_run.addFileArg(b.path("tests/kit/persistent/persistent_test.ts"));
    kit_persistent_run.addFileArg(cli_dependency.namedLazyPath("zxc"));
    kit_persistent_run.addDirectoryArg(b.path("../.."));
    kit_persistent_step.dependOn(&kit_persistent_run.step);
    test_step.dependOn(kit_persistent_step);

    const kit_property_step = b.step("test-kit-property", "Validate packages/kit KIT-7 pure ZX Tape differential suite and OOM zero-leak harness");
    const kit_property_run = b.addSystemCommand(&.{"node"});

    kit_property_run.addFileArg(b.path("tests/kit/property/property_test.ts"));
    kit_property_run.addFileArg(cli_dependency.namedLazyPath("zxc"));
    kit_property_run.addDirectoryArg(b.path("../.."));
    kit_property_step.dependOn(&kit_property_run.step);
    test_step.dependOn(kit_property_step);

    const shortcut_lint_step = b.step("test-shortcut-lint", "Validate E6 syntax and semantic shortcut property lint rules with zero false positives");

    const shortcut_lint_mod = b.createModule(.{
        .root_source_file = b.path("tests/ergonomics/shortcut_lint_test.zig"),
        .target = target,
        .optimize = optimize,
        .strip = if (optimize == .safe or optimize == .fast) true else null,
        .imports = &.{
            .{ .name = "compiler", .module = compiler_mod },
            .{ .name = "lint", .module = compiler.module("lint") },
            .{ .name = "rx", .module = compiler.module("rx") },
            .{ .name = "rx_analysis", .module = compiler.module("rx_analysis") },
        },
    });

    const shortcut_lint_test = b.addTest(.{
        .name = "shortcut-lint-tests",
        .root_module = shortcut_lint_mod,
    });

    shortcut_lint_step.dependOn(&b.addRunArtifact(shortcut_lint_test).step);
    test_step.dependOn(shortcut_lint_step);

    const integer_widening_step = b.step("test-integer-widening", "Validate lossless implicit integer widening coercions and @as lowering");

    const integer_widening_mod = b.createModule(.{
        .root_source_file = b.path("tests/ergonomics/integer_widening_test.zig"),
        .target = target,
        .optimize = optimize,
        .strip = if (optimize == .safe or optimize == .fast) true else null,
        .imports = &.{
            .{ .name = "compiler", .module = compiler_mod },
            .{ .name = "lint", .module = compiler.module("lint") },
        },
    });

    const integer_widening_test = b.addTest(.{
        .name = "integer-widening-tests",
        .root_module = integer_widening_mod,
    });

    integer_widening_step.dependOn(&b.addRunArtifact(integer_widening_test).step);
    test_step.dependOn(integer_widening_step);

    const expression_list_step = b.step("test-expression-list", "Validate ZX expression list evaluation, diagnostics and formatting");

    const expression_list_mod = b.createModule(.{
        .root_source_file = b.path("tests/ergonomics/expression_list_test.zig"),
        .target = target,
        .optimize = optimize,
        .strip = if (optimize == .safe or optimize == .fast) true else null,
        .imports = &.{
            .{ .name = "compiler", .module = compiler_mod },
        },
    });

    const expression_list_test = b.addTest(.{
        .name = "expression-list-tests",
        .root_module = expression_list_mod,
    });

    expression_list_step.dependOn(&b.addRunArtifact(expression_list_test).step);
    test_step.dependOn(expression_list_step);

    const rx_union_switch_step = b.step("test-rx-union-switch", "Validate RX tagged union Switch dispatch, payload narrowing, and variant constructors");

    const rx_union_switch_mod = b.createModule(.{
        .root_source_file = b.path("tests/rx/union_switch_test.zig"),
        .target = target,
        .optimize = optimize,
        .strip = if (optimize == .safe or optimize == .fast) true else null,
        .imports = &.{
            .{ .name = "compiler", .module = compiler_mod },
            .{ .name = "rx", .module = compiler.module("rx") },
            .{ .name = "rx_analysis", .module = compiler.module("rx_analysis") },
        },
    });

    const rx_union_switch_test = b.addTest(.{
        .name = "rx-union-switch-tests",
        .root_module = rx_union_switch_mod,
    });

    rx_union_switch_step.dependOn(&b.addRunArtifact(rx_union_switch_test).step);
    test_step.dependOn(rx_union_switch_step);

    const literals_patterns_step = b.step("test-literals-patterns", "Validate char/byte-string literals, inclusive range patterns, switch constants, and string->u8[] coercion");

    const literals_patterns_mod = b.createModule(.{
        .root_source_file = b.path("tests/language/literals_patterns_test.zig"),
        .target = target,
        .optimize = optimize,
        .strip = if (optimize == .safe or optimize == .fast) true else null,
        .imports = &.{
            .{ .name = "compiler", .module = compiler_mod },
            .{ .name = "rx", .module = compiler.module("rx") },
            .{ .name = "rx_analysis", .module = compiler.module("rx_analysis") },
        },
    });

    const literals_patterns_test = b.addTest(.{
        .name = "literals-patterns-tests",
        .root_module = literals_patterns_mod,
    });

    literals_patterns_step.dependOn(&b.addRunArtifact(literals_patterns_test).step);
    test_step.dependOn(literals_patterns_step);

    const find_append_step = b.step("test-collections-find-append", "Validate collection find/findIndex/indexOf/includes, string search, and append with TableFull");

    const find_append_mod = b.createModule(.{
        .root_source_file = b.path("tests/collections/find_append_test.zig"),
        .target = target,
        .optimize = optimize,
        .strip = if (optimize == .safe or optimize == .fast) true else null,
        .imports = &.{
            .{ .name = "compiler", .module = compiler_mod },
        },
    });

    const find_append_test = b.addTest(.{
        .name = "collections-find-append-tests",
        .root_module = find_append_mod,
    });

    find_append_step.dependOn(&b.addRunArtifact(find_append_test).step);
    test_step.dependOn(find_append_step);

    const private_functions_step = b.step("test-private-functions", "Validate file-private pure functions in zx modules");

    const private_functions_mod = b.createModule(.{
        .root_source_file = b.path("tests/language/private_functions_test.zig"),
        .target = target,
        .optimize = optimize,
        .strip = if (optimize == .safe or optimize == .fast) true else null,
        .imports = &.{
            .{ .name = "compiler", .module = compiler_mod },
            .{ .name = "rx", .module = compiler.module("rx") },
            .{ .name = "rx_analysis", .module = compiler.module("rx_analysis") },
        },
    });

    const private_functions_test = b.addTest(.{
        .name = "private-functions-tests",
        .root_module = private_functions_mod,
    });

    private_functions_step.dependOn(&b.addRunArtifact(private_functions_test).step);
    test_step.dependOn(private_functions_step);

    const walk_step = b.step("test-walk", "Validate built-in walk structured traversal primitive");

    const walk_mod = b.createModule(.{
        .root_source_file = b.path("tests/language/walk_test.zig"),
        .target = target,
        .optimize = optimize,
        .strip = if (optimize == .safe or optimize == .fast) true else null,
        .imports = &.{
            .{ .name = "compiler", .module = compiler_mod },
            .{ .name = "rx", .module = compiler.module("rx") },
            .{ .name = "rx_analysis", .module = compiler.module("rx_analysis") },
        },
    });

    const walk_test = b.addTest(.{
        .name = "walk-tests",
        .root_module = walk_mod,
    });

    walk_step.dependOn(&b.addRunArtifact(walk_test).step);
    test_step.dependOn(walk_step);

    const pipeline_step = b.step("test-pipeline", "Validate static pipeline expressions, formatting, lint, ownership, and codegen equivalence");

    const pipeline_mod = b.createModule(.{
        .root_source_file = b.path("tests/language/pipeline_test.zig"),
        .target = target,
        .optimize = optimize,
        .strip = if (optimize == .safe or optimize == .fast) true else null,
        .imports = &.{
            .{ .name = "compiler", .module = compiler_mod },
            .{ .name = "lint", .module = compiler.module("lint") },
            .{ .name = "rx", .module = compiler.module("rx") },
            .{ .name = "rx_analysis", .module = compiler.module("rx_analysis") },
        },
    });

    const pipeline_test = b.addTest(.{
        .name = "pipeline-tests",
        .root_module = pipeline_mod,
    });

    pipeline_step.dependOn(&b.addRunArtifact(pipeline_test).step);
    test_step.dependOn(pipeline_step);

    const generators_step = b.step("test-generators", "Validate semantic generator candidate census lint (G0)");

    const generators_mod = b.createModule(.{
        .root_source_file = b.path("tests/generators/census_test.zig"),
        .target = target,
        .optimize = optimize,
        .strip = if (optimize == .safe or optimize == .fast) true else null,
        .imports = &.{
            .{ .name = "compiler", .module = compiler_mod },
            .{ .name = "lint", .module = compiler.module("lint") },
            .{ .name = "rx", .module = compiler.module("rx") },
            .{ .name = "rx_analysis", .module = compiler.module("rx_analysis") },
        },
    });

    const generators_test = b.addTest(.{
        .name = "generators-tests",
        .root_module = generators_mod,
    });

    generators_step.dependOn(&b.addRunArtifact(generators_test).step);
    test_step.dependOn(generators_step);

    const generators_cursor_step = b.step("test-generators-cursor", "Validate stackless unidirectional Cursor<T> generators (G2-1)");

    const generators_cursor_mod = b.createModule(.{
        .root_source_file = b.path("tests/generators/cursor/cursor_test.zig"),
        .target = target,
        .optimize = optimize,
        .strip = if (optimize == .safe or optimize == .fast) true else null,
        .imports = &.{
            .{ .name = "compiler", .module = compiler_mod },
            .{ .name = "rx", .module = compiler.module("rx") },
            .{ .name = "rx_analysis", .module = compiler.module("rx_analysis") },
            .{ .name = "allocation_testing", .module = allocation_testing },
        },
    });

    const generators_cursor_test = b.addTest(.{
        .name = "generators-cursor-tests",
        .root_module = generators_cursor_mod,
    });

    generators_cursor_step.dependOn(&b.addRunArtifact(generators_cursor_test).step);
    test_step.dependOn(generators_cursor_step);

    const state_step = b.step("test-state", "Validate State & Hooks compiler intrinsics and native interface declarations");

    const state_mod = b.createModule(.{
        .root_source_file = b.path("tests/state/root.zig"),
        .target = target,
        .optimize = optimize,
        .strip = if (optimize == .safe or optimize == .fast) true else null,
        .imports = &.{
            .{ .name = "compiler", .module = compiler_mod },
            .{ .name = "rx", .module = compiler.module("rx") },
            .{ .name = "rx_analysis", .module = compiler.module("rx_analysis") },
            .{ .name = "allocation_testing", .module = allocation_testing },
        },
    });

    const state_test = b.addTest(.{
        .name = "state-tests",
        .root_module = state_mod,
    });

    state_step.dependOn(&b.addRunArtifact(state_test).step);
    test_step.dependOn(state_step);

    const lg1_step = b.step("test-lg1", "Validate LG-1 generics, named default exports, and barrel generator re-exports");

    const lg1_mod = b.createModule(.{
        .root_source_file = b.path("tests/generics/lg1_test.zig"),
        .target = target,
        .optimize = optimize,
        .strip = if (optimize == .safe or optimize == .fast) true else null,
        .imports = &.{
            .{ .name = "compiler", .module = compiler_mod },
            .{ .name = "rx", .module = compiler.module("rx") },
            .{ .name = "rx_analysis", .module = compiler.module("rx_analysis") },
        },
    });

    const lg1_test = b.addTest(.{
        .name = "lg1-tests",
        .root_module = lg1_mod,
    });

    lg1_step.dependOn(&b.addRunArtifact(lg1_test).step);
    test_step.dependOn(lg1_step);

    const lg2_step = b.step("test-lg2", "Validate LG-2 generic functions, monomorphization, generators, RX calls, and .zxcir round-trip");

    const lg2_mod = b.createModule(.{
        .root_source_file = b.path("tests/generics/lg2_test.zig"),
        .target = target,
        .optimize = optimize,
        .strip = if (optimize == .safe or optimize == .fast) true else null,
        .imports = &.{
            .{ .name = "compiler", .module = compiler_mod },
            .{ .name = "rx", .module = compiler.module("rx") },
            .{ .name = "rx_analysis", .module = compiler.module("rx_analysis") },
        },
    });

    lg2_step.dependOn(consolidate.addTestRun(b, "lg2-tests", optimize, lg2_mod));
    test_step.dependOn(lg2_step);

    const map_set_step = b.step("test-map-set", "Validate built-in Map<K, V> and Set<K> types and COW operations");

    const s4b1_map_set_mod = b.createModule(.{
        .root_source_file = b.path("tests/collections/s4b1_map_set_test.zig"),
        .target = target,
        .optimize = optimize,
        .strip = if (optimize == .safe or optimize == .fast) true else null,
        .imports = &.{
            .{ .name = "compiler", .module = compiler_mod },
        },
    });

    const s4b1_map_set_test = b.addTest(.{
        .name = "map-set-tests",
        .root_module = s4b1_map_set_mod,
    });

    map_set_step.dependOn(&b.addRunArtifact(s4b1_map_set_test).step);

    const cm2_views_mod = b.createModule(.{
        .root_source_file = b.path("tests/collections/columnar_map_views_test.zig"),
        .target = target,
        .optimize = optimize,
        .strip = if (optimize == .safe or optimize == .fast) true else null,
        .imports = &.{
            .{ .name = "compiler", .module = compiler_mod },
            .{ .name = "rx", .module = compiler.module("rx") },
            .{ .name = "rx_analysis", .module = compiler.module("rx_analysis") },
        },
    });

    const cm2_views_test = b.addTest(.{
        .name = "columnar-map-views-tests",
        .root_module = cm2_views_mod,
    });

    map_set_step.dependOn(&b.addRunArtifact(cm2_views_test).step);

    const bt16_step = b.step("test-bt16", "Validate BT-16 Map O(1) swap-remove, reserveExclusive inline push, and 8-bit MSD radix sort");

    const bt16_mod = b.createModule(.{
        .root_source_file = b.path("tests/collections/bt16_runtime_opt_test.zig"),
        .target = target,
        .optimize = optimize,
        .strip = if (optimize == .safe or optimize == .fast) true else null,
        .imports = &.{
            .{ .name = "compiler", .module = compiler_mod },
        },
    });

    const bt16_test = b.addTest(.{
        .name = "bt16-tests",
        .root_module = bt16_mod,
    });

    bt16_step.dependOn(&b.addRunArtifact(bt16_test).step);

    const ju2_step = b.step("test-ju2", "Validate JU-2 SWAR formatInt, template stack-buffer normalization, and 16B UmbraStr Map/Set/State keys");

    const ju2_mod = b.createModule(.{
        .root_source_file = b.path("tests/collections/ju2_template_umbra_test.zig"),
        .target = target,
        .optimize = optimize,
        .strip = if (optimize == .safe or optimize == .fast) true else null,
        .imports = &.{
            .{ .name = "compiler", .module = compiler_mod },
            .{ .name = "rx", .module = compiler.module("rx") },
            .{ .name = "rx_analysis", .module = compiler.module("rx_analysis") },
        },
    });

    const ju2_test = b.addTest(.{
        .name = "ju2-tests",
        .root_module = ju2_mod,
    });

    ju2_step.dependOn(&b.addRunArtifact(ju2_test).step);
    test_step.dependOn(bt16_step);
    test_step.dependOn(ju2_step);
    test_step.dependOn(cz1_step);
    test_step.dependOn(midend_opt_step);
    test_step.dependOn(@import("build/genz_mem_lowering.zig").add(b, compiler, target, optimize));
    test_step.dependOn(loop_string_copy_step);
    test_step.dependOn(map_set_step);
    test_step.dependOn(@import("build/link_runtime.zig").add(b, compiler, target, optimize));
    test_step.dependOn(@import("build/native_runtime.zig").add(b, compiler, target, optimize));

    const type_validation_step = b.step("test-type-validation", "Validate generated type table rules without runtime allocation");

    const type_validation_mod = consolidate.addDirectoryTestModule(b, "tests/ir/types/validation", &.{ "shape", "references", "names", "allowed" }, target, optimize, &.{
        .{ .name = "compiler", .module = compiler_mod },
    });

    const s4a1_recursive_mod = b.createModule(.{
        .root_source_file = b.path("tests/ir/s4a1_recursive_types_test.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "compiler", .module = compiler_mod },
        },
    });

    test_step.dependOn(type_validation_step);

    const type_merge_step = b.step("test-type-merge", "Validate structural and nominal module type merging");

    const type_merge_fixture = b.createModule(.{
        .root_source_file = b.path("tests/incremental/type_merge/preflight/fixture.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "compiler", .module = compiler_mod }},
    });

    const type_merge_mod = consolidate.addDirectoryTestModule(
        b,
        "tests/incremental/type_merge",
        &.{ "identity", "invalid", "resources", "storage", "storage_append", "preflight/prefix", "preflight/origins", "preflight/resources", "bulk/mapping", "bulk/permutation", "bulk/late_failure", "bulk/nominal", "bulk/ownership", "bulk/resources", "compaction/mapping", "compaction/resources" },
        target,
        optimize,
        &.{
            .{ .name = "compiler", .module = compiler_mod },
            .{ .name = "allocation_testing", .module = allocation_testing },
            .{ .name = "type_merge_fixture", .module = type_merge_fixture },
        },
    );

    test_step.dependOn(type_merge_step);

    const library_step = b.step("test-library-link", "Validate unified public module linkage identity ownership and failures");

    const library_link_mod = consolidate.addDirectoryTestModule(
        b,
        "tests/library",
        &.{ "identity", "resources", "store", "bundle", "bundle_cache", "imports/identity", "imports/rejection", "imports/native", "imports/native_conflicts", "compiled_store" },
        target,
        optimize,
        &.{
            .{ .name = "compiler", .module = compiler_mod },
            .{ .name = "rx", .module = compiler.module("rx") },
            .{ .name = "rx_analysis", .module = compiler.module("rx_analysis") },
            .{ .name = "allocation_testing", .module = allocation_testing },
        },
    );

    test_step.dependOn(library_step);
    test_step.dependOn(@import("build/library_initializers.zig").add(b, compiler, target, optimize));

    const library_codec_step = b.step("test-library-codec", "Validate unified library encoding ownership integrity and semantic rejection");

    const library_fixture = b.createModule(.{
        .root_source_file = b.path("tests/library/fixture.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "compiler", .module = compiler_mod }},
    });

    const library_codec_mod = consolidate.addDirectoryTestModule(
        b,
        "tests/library/codec",
        &.{ "roundtrip", "rejection", "type_columns" },
        target,
        optimize,
        &.{
            .{ .name = "compiler", .module = compiler_mod },
            .{ .name = "library_fixture", .module = library_fixture },
            .{ .name = "type_column_fixture", .module = type_column_fixture },
            .{ .name = "allocation_testing", .module = allocation_testing },
        },
    );

    library_step.dependOn(consolidate.addTestRun(b, "library-link", optimize, library_link_mod));
    library_codec_step.dependOn(consolidate.addTestRun(b, "library-codec", optimize, library_codec_mod));
    test_step.dependOn(library_codec_step);
    test_step.dependOn(@import("build/library_runtime.zig").add(b, compiler, target, optimize));

    const native_link_step = b.step("test-native-link", "Validate native artifact linking identity ABI and resources");

    const native_link_mod = consolidate.addDirectoryTestModule(b, "tests/incremental/native_link", &.{ "link", "resources" }, target, optimize, &.{
        .{ .name = "compiler", .module = compiler_mod },
        .{ .name = "allocation_testing", .module = allocation_testing },
    });

    test_step.dependOn(native_link_step);

    const slots_step = b.step("test-artifact-slots", "Validate module artifact capability slots and ownership");

    const slots_mod = consolidate.addDirectoryTestModule(b, "tests/incremental/artifact_slots", &.{ "slots", "resources" }, target, optimize, &.{
        .{ .name = "compiler", .module = compiler_mod },
        .{ .name = "allocation_testing", .module = allocation_testing },
    });

    test_step.dependOn(slots_step);
    test_step.dependOn(@import("build/artifact_imports.zig").add(b, compiler, target, optimize));

    const artifact_step = b.step("test-module-artifacts", "Validate local module extraction remapping and ownership");

    const record_fixture = b.createModule(.{
        .root_source_file = b.path("tests/incremental/module_records/fixture.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "compiler", .module = compiler_mod }},
    });

    const link_boundaries_step = b.step("test-link-boundaries", "Validate module link graph interface and allocation failure boundaries");
    const generation_step = b.step("test-module-generation", "Validate split generation cache gates and ownership");

    const generation_mod = consolidate.addDirectoryTestModule(
        b,
        "tests/incremental/module_generation",
        &.{ "cache", "gates", "resources", "value_eligibility", "buffer_eligibility", "buffer_resources", "buffer_recovery" },
        target,
        optimize,
        &.{
            .{ .name = "compiler", .module = compiler_mod },
            .{ .name = "record_fixture", .module = record_fixture },
            .{ .name = "allocation_testing", .module = allocation_testing },
        },
    );

    test_step.dependOn(generation_step);

    const codec_step = b.step("test-cache-codec", "Validate persistent semantic artifact encoding integrity and resources");

    const codec_mod = consolidate.addDirectoryTestModule(
        b,
        "tests/incremental/cache_codec",
        &.{ "roundtrip", "invalid", "resources", "type_columns" },
        target,
        optimize,
        &.{
            .{ .name = "compiler", .module = compiler_mod },
            .{ .name = "record_fixture", .module = record_fixture },
            .{ .name = "type_column_fixture", .module = type_column_fixture },
            .{ .name = "allocation_testing", .module = allocation_testing },
        },
    );

    test_step.dependOn(codec_step);

    const backend_step = b.step("test-backend-protocol", "Validate backend framing ownership and malformed diagnostics");
    const backend_protocol = cli_dependency.module("backend_protocol");

    test_step.dependOn(backend_step);

    const publish_step = b.step("test-backend-publish", "Validate real artifact publication gates and preserved outputs");

    const observed_root = b.addWriteFiles().add("root.zig",
        \\pub const Inputs = @import("watch_inputs").Inputs;
    );

    const observed = b.createModule(.{
        .root_source_file = observed_root,
        .imports = &.{
            .{ .name = "cli_source", .module = cli_dependency.module("cli_source") },
            .{ .name = "compiler", .module = compiler_mod },
            .{ .name = "toolchain_cache", .module = cli_dependency.module("toolchain_cache") },
            .{ .name = "watch_inputs", .module = cli_dependency.module("watch_inputs") },
            .{ .name = "artifact_io", .module = cli_dependency.module("artifact_io") },
            .{ .name = "backend_protocol", .module = backend_protocol },
            .{ .name = "cli_abi", .module = cli_dependency.module("cli_source").import_table.get("zxc_abi").? },
            .{ .name = "zx", .module = cli_dependency.module("watch_inputs").import_table.get("zx").? },
            .{ .name = "publication_host", .module = cli_dependency.module("publication_host") },
        },
        .target = target,
        .optimize = optimize,
    });

    const backend_protocol_mod = consolidate.addDirectoryTestModule(
        b,
        "tests/incremental/backend_protocol",
        &.{ "state", "invalid", "edges", "resources", "graph", "source" },
        target,
        optimize,
        &.{
            .{ .name = "backend_protocol", .module = backend_protocol },
            .{ .name = "cli_source", .module = observed.import_table.get("cli_source").? },
            .{ .name = "cli_abi", .module = observed.import_table.get("cli_abi").? },
            .{ .name = "allocation_testing", .module = allocation_testing },
        },
    );

    const publish_mod = consolidate.addDirectoryTestModule(
        b,
        "tests/incremental/backend_publish",
        &.{ "publish", "resolve", "paths", "command" },
        target,
        optimize,
        &.{
            .{ .name = "observed", .module = observed },
            .{ .name = "cli_source", .module = observed.import_table.get("cli_source").? },
            .{ .name = "cli_abi", .module = observed.import_table.get("cli_abi").? },
            .{ .name = "allocation_testing", .module = allocation_testing },
        },
    );

    backend_step.dependOn(consolidate.addTestRun(b, "backend-protocol", optimize, backend_protocol_mod));
    publish_step.dependOn(consolidate.addTestRun(b, "backend-publish", optimize, publish_mod));
    test_step.dependOn(publish_step);

    const backend_runtime_step = b.step("test-backend-runtime", "Build and publish through real backend protocol processes");

    const backend_driver = b.addExecutable(.{
        .name = "backend-driver",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/incremental/backend_runtime/driver.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "observed", .module = observed }},
        }),
    });

    const backend_runtime = b.addSystemCommand(&.{"node"});

    backend_runtime.addFileArg(b.path("tests/incremental/backend_runtime/runtime_test.ts"));
    backend_runtime.addArtifactArg(backend_driver);
    backend_runtime.addArg(b.graph.zig_exe);
    backend_runtime.addDirectoryArg(.zig_lib);
    backend_runtime_step.dependOn(&backend_runtime.step);
    test_step.dependOn(backend_runtime_step);

    const watch_step = b.step("test-watch-recovery", "Validate CLI watch rebuilding failure preservation and recovery");
    const watch_tests = b.addSystemCommand(&.{"node"});

    watch_tests.addFileArg(b.path("tests/incremental/watch/recovery_test.ts"));
    watch_tests.addFileArg(cli_dependency.namedLazyPath("zxc"));
    watch_step.dependOn(&watch_tests.step);
    test_step.dependOn(watch_step);

    const watch_library_step = b.step("test-watch-library", "Consume watched library exports across updates and failures");
    const watch_library = b.addSystemCommand(&.{"node"});

    watch_library.addFileArg(b.path("tests/incremental/watch/library_test.ts"));
    watch_library.addFileInput(b.path("tests/incremental/watch/consume_library.ts"));
    watch_library.addFileArg(cli_dependency.namedLazyPath("zxc"));
    watch_library.addArg(b.graph.zig_exe);
    watch_library_step.dependOn(&watch_library.step);
    test_step.dependOn(watch_library_step);

    const watch_headers_step = b.step("test-watch-headers", "Validate missing native headers retry and watch recovery");
    const watch_headers = b.addSystemCommand(&.{"node"});

    watch_headers.addFileArg(b.path("tests/incremental/watch/headers_test.ts"));
    watch_headers.addFileArg(cli_dependency.namedLazyPath("zxc"));
    watch_headers_step.dependOn(&watch_headers.step);
    test_step.dependOn(watch_headers_step);

    const semantic_step = b.step("test-semantic-cache", "Validate semantic cache reuse invalidation and result ownership");

    const parse_fixture = b.createModule(.{
        .root_source_file = b.path("tests/incremental/parse_cache/fixture.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "compiler", .module = compiler_mod }},
    });

    const semantic_mod = consolidate.addDirectoryTestModule(b, "tests/incremental/semantic_cache", &.{ "project", "resources" }, target, optimize, &.{
        .{ .name = "compiler", .module = compiler_mod },
        .{ .name = "parse_fixture", .module = parse_fixture },
        .{ .name = "allocation_testing", .module = allocation_testing },
    });

    test_step.dependOn(semantic_step);

    const link_boundaries_mod = consolidate.addDirectoryTestModule(b, "tests/incremental/link_boundaries", &.{ "graph", "interfaces", "resources" }, target, optimize, &.{
        .{ .name = "compiler", .module = compiler_mod },
        .{ .name = "record_fixture", .module = record_fixture },
        .{ .name = "allocation_testing", .module = allocation_testing },
    });

    test_step.dependOn(link_boundaries_step);

    const artifact_mixed_fixture = b.createModule(.{
        .root_source_file = b.path("tests/incremental/artifact/mixed/fixture.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "compiler", .module = compiler_mod }},
    });

    const artifact_mod = consolidate.addDirectoryTestModule(
        b,
        "tests/incremental/artifact",
        &.{ "extract", "invalid", "resources", "provenance", "dependencies", "provenance_priority", "provenance_resources", "native_keys", "native_order", "native_key_resources", "native_key_lifetime", "mixed/extract", "mixed/resources", "frontier/graph", "frontier/resources", "imports/mapping", "imports/rejection", "imports/lifetime", "imports/resources", "imports/columns" },
        target,
        optimize,
        &.{
            .{ .name = "compiler", .module = compiler_mod },
            .{ .name = "record_fixture", .module = record_fixture },
            .{ .name = "artifact_mixed_fixture", .module = artifact_mixed_fixture },
            .{ .name = "allocation_testing", .module = allocation_testing },
        },
    );

    test_step.dependOn(artifact_step);

    const nominal_step = b.step("test-nominal-origins", "Validate source native and external enum origins");

    const nominal_mod = consolidate.addDirectoryTestModule(b, "tests/incremental/nominal", &.{ "origins", "resources", "suffix", "suffix_resources" }, target, optimize, &.{
        .{ .name = "compiler", .module = compiler_mod },
        .{ .name = "allocation_testing", .module = allocation_testing },
    });

    test_step.dependOn(nominal_step);

    const records_step = b.step("test-module-records", "Validate project module metadata ownership and dependencies");

    const records_mod = consolidate.addDirectoryTestModule(b, "tests/incremental/module_records", &.{ "records", "resources" }, target, optimize, &.{
        .{ .name = "compiler", .module = compiler_mod },
        .{ .name = "allocation_testing", .module = allocation_testing },
    });

    test_step.dependOn(records_step);

    const cache_step = b.step("test-parse-cache", "Validate parsing cache invalidation ownership and allocation failures");

    const cache_mod = consolidate.addDirectoryTestModule(b, "tests/incremental/parse_cache", &.{ "cache", "project", "resources" }, target, optimize, &.{
        .{ .name = "compiler", .module = compiler_mod },
        .{ .name = "allocation_testing", .module = allocation_testing },
    });

    test_step.dependOn(cache_step);
    type_merge_step.dependOn(consolidate.addTestRun(b, "type-merge", optimize, type_merge_mod));
    native_link_step.dependOn(consolidate.addTestRun(b, "native-link", optimize, native_link_mod));
    slots_step.dependOn(consolidate.addTestRun(b, "artifact-slots", optimize, slots_mod));
    generation_step.dependOn(consolidate.addTestRun(b, "module-generation", optimize, generation_mod));
    link_boundaries_step.dependOn(consolidate.addTestRun(b, "link-boundaries", optimize, link_boundaries_mod));
    artifact_step.dependOn(consolidate.addTestRun(b, "module-artifacts", optimize, artifact_mod));
    nominal_step.dependOn(consolidate.addTestRun(b, "nominal-origins", optimize, nominal_mod));
    records_step.dependOn(consolidate.addTestRun(b, "module-records", optimize, records_mod));
    cache_step.dependOn(consolidate.addTestRun(b, "parse-cache", optimize, cache_mod));
    codec_step.dependOn(consolidate.addTestRun(b, "cache-codec", optimize, codec_mod));
    semantic_step.dependOn(consolidate.addTestRun(b, "semantic-cache", optimize, semantic_mod));

    const native_step = b.step("test-native-declarations", "Validate native declaration diagnostics and allocation failures");

    const native_mod = consolidate.addDirectoryTestModule(
        b,
        "tests/native",
        &.{ "declarations", "configuration", "type_import", "signatures/root", "namespace/validation", "namespace/order", "namespace/resources", "members/shape", "members/batch", "members/lifetime", "members/resources" },
        target,
        optimize,
        &.{
            .{ .name = "compiler", .module = compiler_mod },
            .{ .name = "allocation_testing", .module = allocation_testing },
        },
    );

    test_step.dependOn(native_step);

    const module_types_step = b.step("test-match-module-types", "Validate types and ownership in cross module match expressions");

    const module_types_mod = consolidate.addDirectoryTestModule(b, "tests/modules", &.{ "match", "match_ownership", "match_import_order" }, target, optimize, &.{
        .{ .name = "compiler", .module = compiler_mod },
    });

    test_step.dependOn(module_types_step);

    const ownership_step = b.step("test-ownership-contracts", "Validate function ownership summaries and forged IR rejection");

    const ownership_mod = b.createModule(.{
        .root_source_file = b.path("tests/ownership/returns_test.zig"),
        .target = target,
        .optimize = optimize,
        .strip = if (optimize == .safe or optimize == .fast) true else null,
        .imports = &.{
            .{ .name = "compiler", .module = compiler_mod },
            .{ .name = "allocation_testing", .module = allocation_testing },
            .{ .name = "rx", .module = compiler.module("rx") },
            .{ .name = "rx_analysis", .module = compiler.module("rx_analysis") },
        },
    });

    const ownership_tests = b.addTest(.{
        .name = "ownership-contracts",
        .root_module = ownership_mod,
    });

    ownership_step.dependOn(&b.addRunArtifact(ownership_tests).step);

    const mut_step = b.step("test-mut", "Validate mut syntax, exclusivity, RX boundaries, formatting, generated Zig, and execution");

    const mut_mod = b.createModule(.{
        .root_source_file = b.path("tests/ownership/mut_test.zig"),
        .target = target,
        .optimize = optimize,
        .strip = if (optimize == .safe or optimize == .fast) true else null,
        .imports = &.{
            .{ .name = "compiler", .module = compiler_mod },
            .{ .name = "lint", .module = compiler.module("lint") },
            .{ .name = "rx", .module = compiler.module("rx") },
            .{ .name = "rx_analysis", .module = compiler.module("rx_analysis") },
        },
    });

    const mut_tests = b.addTest(.{
        .name = "mut-tests",
        .root_module = mut_mod,
    });

    mut_step.dependOn(&b.addRunArtifact(mut_tests).step);

    const mut_lowering_tests = b.addTest(.{
        .name = "mut-lowering-tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/ownership/mut_lowering_test.zig"),
            .target = target,
            .optimize = optimize,
            .strip = if (optimize == .safe or optimize == .fast) true else null,
            .imports = &.{
                .{ .name = "compiler", .module = compiler_mod },
                .{ .name = "rx", .module = compiler.module("rx") },
                .{ .name = "rx_analysis", .module = compiler.module("rx_analysis") },
            },
        }),
    });

    mut_step.dependOn(&b.addRunArtifact(mut_lowering_tests).step);
    ownership_step.dependOn(mut_step);

    const m5_dx11_step = b.step("test-m5-dx11", "Validate M5 arena/RX loop scratch, DX-11 copy fast paths, and DX-12 zero-alloc rollbacks");

    const m5_dx11_specs = [_]struct { name: []const u8, path: []const u8 }{
        .{ .name = "m5-arena-tests", .path = "tests/ownership/m5_arena_test.zig" },
        .{ .name = "m5-rx-loop-scratch-tests", .path = "tests/ownership/m5_rx_loop_scratch_test.zig" },
        .{ .name = "dx11-copy-fastpath-tests", .path = "tests/ownership/dx11_copy_fastpath_test.zig" },
    };

    inline for (m5_dx11_specs) |spec| {
        const mod = b.createModule(.{
            .root_source_file = b.path(spec.path),
            .target = target,
            .optimize = optimize,
            .strip = if (optimize == .safe or optimize == .fast) true else null,
            .imports = &.{
                .{ .name = "compiler", .module = compiler_mod },
                .{ .name = "rx", .module = compiler.module("rx") },
                .{ .name = "rx_analysis", .module = compiler.module("rx_analysis") },
            },
        });

        const tests = b.addTest(.{
            .name = spec.name,
            .root_module = mod,
        });

        m5_dx11_step.dependOn(&b.addRunArtifact(tests).step);
    }

    const bt17_step = b.step("test-bt17", "Validate BT-17 graded Arena freelist/LargeNode, reclaiming execute, and deterministic Drop");

    const bt17_mod = b.createModule(.{
        .root_source_file = b.path("tests/ownership/bt17_memory_model_test.zig"),
        .target = target,
        .optimize = optimize,
        .strip = if (optimize == .safe or optimize == .fast) true else null,
        .imports = &.{
            .{ .name = "compiler", .module = compiler_mod },
            .{ .name = "rx", .module = compiler.module("rx") },
            .{ .name = "rx_analysis", .module = compiler.module("rx_analysis") },
        },
    });

    const bt17_tests = b.addTest(.{
        .name = "bt17-tests",
        .root_module = bt17_mod,
    });

    bt17_step.dependOn(&b.addRunArtifact(bt17_tests).step);
    ownership_step.dependOn(bt17_step);
    ownership_step.dependOn(m5_dx11_step);

    const zc_zero_copy_step = b.step("test-zc-zero-copy", "Validate ZC-1..4 and DX-25 zero-copy codegen invariants");

    const zc_zero_copy_specs = [_]struct { name: []const u8, path: []const u8 }{
        .{ .name = "zc1-projection-tests", .path = "tests/ownership/zc1_projection_test.zig" },
        .{ .name = "zc2-borrowing-tests", .path = "tests/ownership/zc2_borrowing_test.zig" },
        .{ .name = "zc3-call-thread-tests", .path = "tests/ownership/zc3_call_thread_test.zig" },
        .{ .name = "zc3-thread-update-tests", .path = "tests/ownership/zc3_thread_update_test.zig" },
        .{ .name = "zc4-dx25-tests", .path = "tests/ownership/zc4_dx25_test.zig" },
        .{ .name = "zc5-dx26-omit-pick-tests", .path = "tests/ownership/zc5_dx26_omit_pick_test.zig" },
        .{ .name = "zc5-dx26-ref-scope-tests", .path = "tests/ownership/zc5_dx26_ref_scope_test.zig" },
        .{ .name = "dx40-static-list-tests", .path = "tests/ownership/dx40_static_list_test.zig" },
    };

    inline for (zc_zero_copy_specs) |spec| {
        const mod = b.createModule(.{
            .root_source_file = b.path(spec.path),
            .target = target,
            .optimize = optimize,
            .strip = if (optimize == .safe or optimize == .fast) true else null,
            .imports = &.{
                .{ .name = "compiler", .module = compiler_mod },
                .{ .name = "rx", .module = compiler.module("rx") },
                .{ .name = "rx_analysis", .module = compiler.module("rx_analysis") },
            },
        });

        const tests = b.addTest(.{
            .name = spec.name,
            .root_module = mod,
        });

        zc_zero_copy_step.dependOn(&b.addRunArtifact(tests).step);
    }

    ownership_step.dependOn(zc_zero_copy_step);
    test_step.dependOn(ownership_step);

    const verification_step = b.step("test-verification", "Validate formal verification with a real Z3 solver");
    const verification = b.addSystemCommand(&.{"node"});

    verification.addFileArg(b.path("tests/verification/verify_test.ts"));
    verification.addFileArg(cli_dependency.namedLazyPath("zxc"));
    verification_step.dependOn(&verification.step);
    test_step.dependOn(verification_step);

    const public_verification_step = b.step("test-public-verification", "Verify every declared public ZX and RX library entry");
    const public_verification = b.addSystemCommand(&.{"node"});

    public_verification.addFileArg(b.path("tests/verification/public_test.ts"));
    public_verification.addFileInput(b.path("tests/verification/public_cases.ts"));
    public_verification.addFileArg(cli_dependency.namedLazyPath("zxc"));
    public_verification_step.dependOn(&public_verification.step);
    verification_step.dependOn(public_verification_step);

    const enum_verification_step = b.step("test-enum-verification", "Verify finite enum domains, counterexamples and infeasible preconditions");
    const enum_verification = b.addSystemCommand(&.{"node"});

    enum_verification.addFileArg(b.path("tests/verification/enumeration/verify_test.ts"));
    enum_verification.addFileInput(b.path("tests/verification/enumeration/cases.ts"));
    enum_verification.addFileArg(cli_dependency.namedLazyPath("zxc"));
    enum_verification_step.dependOn(&enum_verification.step);
    verification_step.dependOn(enum_verification_step);

    const resources_step = b.step("test-verification-resources", "Validate verification allocation failures and invalid IR");

    const verification_resources_mod = b.createModule(.{
        .root_source_file = b.path("tests/verification/resources_test.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "compiler", .module = compiler_mod },
            .{ .name = "allocation_testing", .module = allocation_testing },
        },
    });

    test_step.dependOn(resources_step);

    const modes_step = b.step("test-build-modes", "Install compiler and consume app and relocated library outputs");
    const modes = b.addSystemCommand(&.{"node"});

    modes.addFileArg(b.path("tests/build_modes/build_test.ts"));
    modes.addFileInput(b.path("tests/build_modes/native_declaration_test.ts"));
    modes.addFileInput(b.path("tests/support/allocation_testing.zig"));
    modes.addDirectoryArg(cli_dependency.path("."));

    if (zig_archive) |path| modes.addFileArg(.{ .cwd_relative = path });
    if (stage0.len != 0) modes.setEnvironmentVariable("ZXC_BUILD_MODES_STAGE0", stage0);
    if (partitions != 0) modes.setEnvironmentVariable("ZXC_BUILD_MODES_PARTITIONS", b.fmt("{d}", .{partitions}));

    modes_step.dependOn(&modes.step);
    test_step.dependOn(modes_step);

    const evaluation_step = b.step("test-hardware-evaluation", "Compare real RTL behavior using external Yosys");
    const evaluation = b.addSystemCommand(&.{"node"});

    evaluation.addFileArg(b.path("tests/hardware/evaluation_test.ts"));
    evaluation.addFileArg(cli_dependency.namedLazyPath("zxc"));
    evaluation_step.dependOn(&evaluation.step);

    const hardware_step = b.step("test-hardware-resources", "Validate hardware graph boundaries and allocation cleanup");

    const hardware_mod = consolidate.addDirectoryTestModule(b, "tests/hardware", &.{ "resources", "validate" }, target, optimize, &.{
        .{ .name = "compiler", .module = compiler_mod },
        .{ .name = "allocation_testing", .module = allocation_testing },
    });

    test_step.dependOn(hardware_step);

    arena_step.dependOn(consolidate.addMultiTestRun(b, "core-arena-tests", optimize, &.{
        .{ .name = "core-arena", .module = arena_mod },
        .{ .name = "core-string-interner", .module = string_interner_mod },
        .{ .name = "core-external-table", .module = external_table_mod },
    }));

    expression_step.dependOn(consolidate.addTestRun(b, "expression-bindings", optimize, expression_mod));
    contracts_step.dependOn(consolidate.addTestRun(b, "contracts", optimize, contracts_mod));
    cz1_step.dependOn(consolidate.addTestRun(b, "cz1-tests", optimize, cz1_mod));

    midend_opt_step.dependOn(consolidate.addMultiTestRun(b, "midend-opt-tests", optimize, &.{
        .{ .name = "midend-opt", .module = midend_opt_mod },
        .{ .name = "midend-opt-bce", .module = midend_opt_bce_mod },
        .{ .name = "midend-opt-inplace", .module = midend_opt_inplace_mod },
        .{ .name = "s4a2-slice", .module = s4a2_slice_mod },
    }));

    type_validation_step.dependOn(consolidate.addMultiTestRun(b, "type-validation-tests", optimize, &.{
        .{ .name = "type-validation", .module = type_validation_mod },
        .{ .name = "s4a1-recursive-types", .module = s4a1_recursive_mod },
    }));

    native_step.dependOn(consolidate.addTestRun(b, "native-declarations", optimize, native_mod));
    module_types_step.dependOn(consolidate.addTestRun(b, "match-module-types", optimize, module_types_mod));
    resources_step.dependOn(consolidate.addTestRun(b, "verification-resources", optimize, verification_resources_mod));
    hardware_step.dependOn(consolidate.addTestRun(b, "hardware-resources", optimize, hardware_mod));

    const rx = compiler;
    const rx_inference_step = b.step("test-rx-inference", "Validate inferred RX contracts through real XML");

    const rx_collection_fixtures = b.createModule(.{
        .root_source_file = b.path("tests/rx/support/collections/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    const rx_inference_mod = b.createModule(.{
        .root_source_file = b.path("tests/rx/inference/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "rx", .module = compiler.module("rx") },
            .{ .name = "rx_analysis", .module = compiler.module("rx_analysis") },
            .{ .name = "compiler", .module = compiler_mod },
            .{ .name = "allocation_testing", .module = allocation_testing },
            .{ .name = "rx_collection_fixtures", .module = rx_collection_fixtures },
        },
    });

    test_step.dependOn(rx_inference_step);

    const xml_expression_step = b.step("test-xml-expression", "Validate XML expression source positions and ownership");

    const xml_expression_mod = b.createModule(.{
        .root_source_file = b.path("tests/expressions/xml/position_test.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "compiler", .module = compiler_mod },
            .{ .name = "rx_compiler", .module = compiler.module("rx_analysis") },
            .{ .name = "rx", .module = rx.module("rx") },
            .{ .name = "allocation_testing", .module = allocation_testing },
        },
    });

    test_step.dependOn(xml_expression_step);

    const text_step = b.step("test-rx-text", "Validate real RX text parsing and module diagnostics");

    const rx_text_mod = consolidate.addDirectoryTestModule(
        b,
        "tests/rx/text",
        &.{ "parser", "modules", "resources", "flow", "gateway_values", "gateway_invalid", "gateway_structure", "store/invalid", "store/values" },
        target,
        optimize,
        &.{
            .{ .name = "rx", .module = rx.module("rx") },
            .{ .name = "allocation_testing", .module = allocation_testing },
        },
    );

    rx_inference_step.dependOn(consolidate.addTestRun(b, "rx-inference-tests", optimize, rx_inference_mod));
    xml_expression_step.dependOn(consolidate.addTestRun(b, "xml-expression-tests", optimize, xml_expression_mod));
    text_step.dependOn(consolidate.addTestRun(b, "rx-text-tests", optimize, rx_text_mod));
    test_step.dependOn(text_step);
    test_step.dependOn(@import("build/rx_attributes.zig").add(b, compiler, cli_dependency, target, optimize));

    const cli_step = b.step("test-rx-cli", "Validate RX command line file loading and diagnostics");
    const cli = b.addSystemCommand(&.{"node"});

    cli.addFileArg(b.path("tests/rx/cli/check_test.ts"));
    cli.addFileArg(cli_dependency.namedLazyPath("zxc"));
    cli_step.dependOn(&cli.step);
    test_step.dependOn(cli_step);

    const store_paths_step = b.step("test-rx-store-paths", "Validate Store physical paths through the CLI");
    const store_paths = b.addSystemCommand(&.{"node"});

    store_paths.addFileArg(b.path("tests/rx/cli/store_paths_test.ts"));
    store_paths.addFileArg(cli_dependency.namedLazyPath("zxc"));
    store_paths_step.dependOn(&store_paths.step);
    cli_step.dependOn(store_paths_step);

    const state_app_step = b.step("test-rx-state-app", "Execute generated application lifetime Store state without persistence");
    const state_app = b.addSystemCommand(&.{"node"});

    state_app.addFileArg(b.path("tests/rx/cli/state_app_test.ts"));

    for ([_][]const u8{ "main.rx", "write_left.rx", "write_right.rx", "left.state.zx", "right.state.zx", "advance.zx", "advance_right.zx", "snapshot.zx" }) |name| {
        state_app.addFileInput(b.path(b.fmt("tests/rx/runtime/store/dual/fixtures/{s}", .{name})));
    }

    state_app.addFileArg(cli_dependency.namedLazyPath("zxc"));
    state_app_step.dependOn(&state_app.step);
    cli_step.dependOn(state_app_step);

    const ref_host_gen = b.addExecutable(.{
        .name = "ref-host-gen",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/state/ref_host_gen.zig"),
            .target = target,
            .optimize = optimize,
            .strip = if (optimize == .safe or optimize == .fast) true else null,
            .imports = &.{
                .{ .name = "compiler", .module = compiler_mod },
                .{ .name = "rx", .module = compiler.module("rx") },
                .{ .name = "rx_analysis", .module = compiler.module("rx_analysis") },
            },
        }),
    });

    const state_runtime_step = b.step("test-state-runtime", "Execute compiled State & Hooks native apps, failure rollback, and watch tracking");
    const state_runtime = b.addSystemCommand(&.{"node"});

    state_runtime.addFileArg(b.path("tests/state/runtime_e2e_test.ts"));
    state_runtime.addFileArg(cli_dependency.namedLazyPath("zxc"));
    state_runtime.addArg(b.graph.zig_exe);
    state_runtime.addArtifactArg(ref_host_gen);
    state_runtime_step.dependOn(&state_runtime.step);
    cli_step.dependOn(state_runtime_step);

    const rx_project_cli_step = b.step("test-rx-project-cli", "Build and validate real RX disk projects");
    const rx_project_cli = b.addSystemCommand(&.{"node"});

    rx_project_cli.addFileArg(b.path("tests/rx/cli/project_test.ts"));
    rx_project_cli.addFileInput(b.path("tests/rx/cli/project_cases.ts"));
    rx_project_cli.addFileArg(cli_dependency.namedLazyPath("zxc"));
    rx_project_cli_step.dependOn(&rx_project_cli.step);
    cli_step.dependOn(rx_project_cli_step);

    const rx_watch_step = b.step("test-rx-watch", "Validate RX watch dependency tracking and recovery");
    const rx_watch = b.addSystemCommand(&.{"node"});

    rx_watch.addFileArg(b.path("tests/rx/cli/watch_test.ts"));
    rx_watch.addFileInput(b.path("tests/rx/cli/project_cases.ts"));
    rx_watch.addFileArg(cli_dependency.namedLazyPath("zxc"));
    rx_watch_step.dependOn(&rx_watch.step);
    cli_step.dependOn(rx_watch_step);

    const manifest_step = b.step("test-package-manifest", "Validate package manifests and workspace discovery through public commands");
    const manifest = b.addSystemCommand(&.{"node"});

    manifest.addFileArg(b.path("scripts/batch_node_runner.mjs"));
    manifest.addArg("--suites");
    manifest.addArg("--stamp");

    _ = manifest.addOutputFileArg("package_manifest.ok");

    manifest.addArg("--shared-arg");
    manifest.addFileArg(cli_dependency.namedLazyPath("zxc"));

    for ([_][]const u8{ "inspect", "workspace", "graph", "import", "init" }) |name| {
        manifest.addArg("--suite");
        manifest.addFileArg(b.path(b.fmt("tests/package_manifest/{s}_test.ts", .{name})));
        manifest.addFileInput(b.path(b.fmt("tests/package_manifest/{s}_cases.ts", .{name})));
    }

    manifest.addFileInput(b.path("tests/package_manifest/range_cases.ts"));
    manifest.addFileInput(b.path("tests/package_manifest/native_cases.ts"));
    manifest.addFileInput(b.path("tests/package_manifest/native_flags_cases.ts"));
    manifest.addFileInput(b.path("tests/package_manifest/module_scope_cases.ts"));
    manifest.addFileInput(b.path("tests/package_manifest/export_cases.ts"));
    manifest.addFileInput(b.path("tests/package_manifest/export_import_cases.ts"));
    manifest_step.dependOn(&manifest.step);
    test_step.dependOn(manifest_step);
    test_step.dependOn(@import("build/library_publish.zig").add(b, cli_dependency));
    test_step.dependOn(@import("build/semantic_lint.zig").add(b, cli_dependency));
    test_step.dependOn(@import("build/rx_formatting.zig").add(b, cli_dependency, compiler, target, optimize));
    test_step.dependOn(@import("build/configuration_formatting.zig").add(b, cli_dependency, compiler, target, optimize));
    test_step.dependOn(@import("build/compiled_packages.zig").add(b, cli_dependency, compiler, target, optimize));
    test_step.dependOn(@import("build/std_bundle.zig").add(b, cli_dependency, compiler, target, optimize));
    test_step.dependOn(@import("build/manifest_resources.zig").add(b, cli_dependency, compiler, pkgs.module("pkgs"), target, optimize));

    const archive_step = b.step("test-package-archive", "Validate package archive integrity paths extraction and resources");
    const store_module = cli_dependency.module("package_store");

    const archive_mod = consolidate.addDirectoryTestModule(b, "tests/package_archive", &.{ "content", "structure", "paths" }, target, optimize, &.{
        .{ .name = "package_store", .module = store_module },
        .{ .name = "allocation_testing", .module = allocation_testing },
    });

    const archive_check = consolidate.addBatchCheck(b, "package_archives_check.ok", &.{"src/generate_package_archives.ts"}, &.{"src/shared/tar.ts"});

    archive_step.dependOn(&archive_check.step);
    test_step.dependOn(archive_step);

    const install_step = b.step("test-package-install", "Validate installed transitive versions real applications offline recovery and failure preservation");
    const install_tests = b.addSystemCommand(&.{"node"});

    install_tests.addFileArg(b.path("scripts/batch_node_runner.mjs"));
    install_tests.addArg("--suites");
    install_tests.addArg("--stamp");

    _ = install_tests.addOutputFileArg("package_install.ok");

    install_tests.addArg("--shared-arg");
    install_tests.addFileArg(cli_dependency.namedLazyPath("zxc"));
    install_tests.addFileInput(b.path("tests/package_install/fixture.ts"));
    install_tests.addFileInput(b.path("tests/package_install/firewall_fixture.ts"));
    install_tests.addFileInput(b.path("tests/package_install/app_entry.ts"));
    install_tests.addFileInput(b.path("tests/package_native/archive.ts"));
    install_tests.addFileInput(b.path("tests/package_install/registry.ts"));
    install_tests.addFileInput(b.path("src/shared/tar.ts"));

    for ([_][]const u8{ "runtime", "failure", "boundaries", "integrity", "capability_firewall" }) |name| {
        install_tests.addArg("--suite");
        install_tests.addFileArg(b.path(b.fmt("tests/package_install/{s}_test.ts", .{name})));
    }

    install_step.dependOn(&install_tests.step);
    test_step.dependOn(install_step);

    const install_watch_step = b.step("test-package-install-watch", "Validate live watch recovery across install lock and mapping changes");
    const install_watch = b.addSystemCommand(&.{"node"});

    install_watch.addFileArg(b.path("tests/package_install/watch_test.ts"));
    install_watch.addFileInput(b.path("tests/package_install/fixture.ts"));
    install_watch.addFileInput(b.path("tests/package_install/registry.ts"));
    install_watch.addFileInput(b.path("src/shared/tar.ts"));
    install_watch.addFileArg(cli_dependency.namedLazyPath("zxc"));
    install_watch_step.dependOn(&install_watch.step);
    test_step.dependOn(install_watch_step);

    const native_packages_step = b.step("test-native-packages", "Validate installed native module isolation object ABI and republished libraries");
    const native_packages = b.addSystemCommand(&.{"node"});

    native_packages.addFileArg(b.path("tests/package_native/runtime_test.ts"));
    native_packages.addFileInput(b.path("tests/package_native/fixture.ts"));
    native_packages.addFileInput(b.path("tests/package_native/archive.ts"));
    native_packages.addFileInput(b.path("src/shared/tar.ts"));
    native_packages.addFileArg(cli_dependency.namedLazyPath("zxc"));
    native_packages_step.dependOn(&native_packages.step);
    test_step.dependOn(native_packages_step);

    const native_aliases_step = b.step("test-native-aliases", "Validate native ABI alias resolution canonical identity and rejection");
    const native_aliases = b.addSystemCommand(&.{"node"});

    native_aliases.addFileArg(b.path("tests/package_native/alias_test.ts"));
    native_aliases.addFileInput(b.path("tests/package_native/alias_fixture.ts"));
    native_aliases.addFileArg(cli_dependency.namedLazyPath("zxc"));
    native_aliases_step.dependOn(&native_aliases.step);
    test_step.dependOn(native_aliases_step);

    const index_step = b.step("test-package-index", "Validate package indexes and release selection through public commands");
    const index_tests = b.addSystemCommand(&.{"node"});

    index_tests.addFileArg(b.path("tests/package_index/index_test.ts"));
    index_tests.addFileInput(b.path("tests/package_index/cases.ts"));
    index_tests.addFileArg(cli_dependency.namedLazyPath("zxc"));
    index_step.dependOn(&index_tests.step);
    test_step.dependOn(index_step);

    const store_step = b.step("test-package-store", "Validate package store publication offline cache integrity and resources");

    const archive_data = b.createModule(.{
        .root_source_file = b.path("tests/package_archive/data.zig"),
        .target = target,
        .optimize = optimize,
    });

    const package_store_mod = consolidate.addDirectoryTestModule(b, "tests/package_store", &.{ "lifecycle", "integrity", "resources" }, target, optimize, &.{
        .{ .name = "package_store", .module = store_module },
        .{ .name = "pkgs", .module = pkgs.module("pkgs") },
        .{ .name = "archive_data", .module = archive_data },
        .{ .name = "allocation_testing", .module = allocation_testing },
    });

    store_step.dependOn(&archive_check.step);
    test_step.dependOn(store_step);

    const package_http_step = b.step("test-package-http", "Validate real HTTP package downloads and concurrent cache publication");

    const package_driver = b.addExecutable(.{
        .name = "package-store-driver",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/package_store/http/driver.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "package_store", .module = store_module }},
        }),
    });

    const package_http = b.addSystemCommand(&.{"node"});

    package_http.addFileArg(b.path("scripts/batch_node_runner.mjs"));
    package_http.addArg("--suites");
    package_http.addArg("--stamp");

    _ = package_http.addOutputFileArg("package_http.ok");

    package_http.addArg("--shared-arg");
    package_http.addArtifactArg(package_driver);
    package_http.addFileInput(b.path("tests/package_store/http/run_driver.ts"));
    package_http.addFileInput(b.path("tests/package_store/http/server.ts"));
    package_http.addFileInput(b.path("tests/package_archive/fixtures/valid.tgz"));

    for ([_][]const u8{ "download", "cache", "rejection" }) |name| {
        package_http.addArg("--suite");
        package_http.addFileArg(b.path(b.fmt("tests/package_store/http/{s}_test.ts", .{name})));
    }

    package_http_step.dependOn(&package_http.step);
    package_http_step.dependOn(&archive_check.step);
    test_step.dependOn(package_http_step);

    const lock_graph_step = b.step("test-package-lock-graphs", "Validate locked dependency graph cycles depth order and resources");
    const lock_parse_step = b.step("test-package-lock-parsing", "Validate strict lock parsing source ownership and allocation failures");

    const lock_imports = [_]std.Build.Module.Import{
        .{ .name = "pkgs", .module = pkgs.module("pkgs") },
        .{ .name = "allocation_testing", .module = allocation_testing },
    };

    const graphs = consolidate.addDirectoryTestModule(b, "tests/package_lock", &.{ "graphs", "resources", "workspace/target" }, target, optimize, &lock_imports);
    const parsing = consolidate.addDirectoryTestModule(b, "tests/package_lock", &.{ "parsing/invalid", "parsing/ownership" }, target, optimize, &lock_imports);
    const index_resources_step = b.step("test-package-index-resources", "Validate package index allocation failures and owned data");

    const index_resources_mod = b.createModule(.{
        .root_source_file = b.path("tests/package_index/resources_test.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "pkgs", .module = pkgs.module("pkgs") },
            .{ .name = "allocation_testing", .module = allocation_testing },
        },
    });

    archive_step.dependOn(consolidate.addTestRun(b, "package-archive", optimize, archive_mod));
    store_step.dependOn(consolidate.addTestRun(b, "package-store", optimize, package_store_mod));
    lock_graph_step.dependOn(consolidate.addTestRun(b, "package-lock-graphs", optimize, graphs));
    lock_parse_step.dependOn(consolidate.addTestRun(b, "package-lock-parsing", optimize, parsing));
    index_resources_step.dependOn(consolidate.addTestRun(b, "package-index-resources", optimize, index_resources_mod));
    test_step.dependOn(lock_graph_step);
    test_step.dependOn(lock_parse_step);
    test_step.dependOn(index_resources_step);

    const json_enum_step = b.step("test-json-enum", "Validate generated application enum JSON input and output");
    const json_integer_step = b.step("test-json-integer", "Validate exact integer JSON precision and range in applications");
    const protocol_step = b.step("test-app-protocol", "Validate generated application arguments output and failure protocol");

    for ([_][]const u8{ "enum", "integer", "protocol" }, [_]*std.Build.Step{ json_enum_step, json_integer_step, protocol_step }) |name, owner| {
        const run = b.addSystemCommand(&.{"node"});

        run.addFileInput(b.path(b.fmt("tests/runtime/json/{s}_cases.ts", .{name})));
        run.addFileArg(b.path(b.fmt("tests/runtime/json/{s}_test.ts", .{name})));
        run.addFileArg(cli_dependency.namedLazyPath("zxc"));
        run.expectExitCode(0);
        owner.dependOn(&run.step);
    }

    test_step.dependOn(json_enum_step);
    test_step.dependOn(json_integer_step);
    test_step.dependOn(protocol_step);

    const toolchain_step = b.step("test-toolchain", "Build and run with only the relocated embedded compiler");
    const toolchain_tests = b.addSystemCommand(&.{"node"});

    toolchain_tests.addFileArg(b.path("tests/toolchain/standalone_test.ts"));
    toolchain_tests.addFileArg(cli_dependency.namedLazyPath("zxc"));
    toolchain_step.dependOn(&toolchain_tests.step);
    test_step.dependOn(toolchain_step);

    const toolchain_concurrency_step = b.step("test-toolchain-concurrency", "Validate concurrent embedded toolchain extraction");
    const persistent_step = b.step("test-persistent-cache", "Validate cross process semantic cache persistence and recovery");
    const persistent = b.addSystemCommand(&.{"node"});

    persistent.addFileArg(b.path("tests/incremental/persistent_cache/cache_test.ts"));
    persistent.addFileArg(cli_dependency.namedLazyPath("zxc"));
    persistent.addArg(b.graph.zig_exe);
    persistent_step.dependOn(&persistent.step);
    test_step.dependOn(persistent_step);

    const generation_runtime_step = b.step("test-generation-runtime", "Execute split apps with persistent generation cache and recovery");
    const generation_runtime = b.addSystemCommand(&.{"node"});

    generation_runtime.addFileArg(b.path("tests/incremental/generation_runtime/runtime_test.ts"));
    generation_runtime.addFileArg(cli_dependency.namedLazyPath("zxc"));
    generation_runtime_step.dependOn(&generation_runtime.step);
    test_step.dependOn(generation_runtime_step);

    const native_generation_step = b.step("test-native-generation", "Execute native object ABI across generation cache reuse and type reordering");
    const native_generation = b.addSystemCommand(&.{"node"});

    native_generation.addFileArg(b.path("tests/incremental/generation_runtime/native_test.ts"));
    native_generation.addFileArg(cli_dependency.namedLazyPath("zxc"));
    native_generation_step.dependOn(&native_generation.step);
    test_step.dependOn(native_generation_step);

    const toolchain_concurrency = b.addSystemCommand(&.{"node"});

    toolchain_concurrency.addFileArg(b.path("tests/toolchain/concurrent_test.ts"));
    toolchain_concurrency.addFileArg(cli_dependency.namedLazyPath("zxc"));
    toolchain_concurrency_step.dependOn(&toolchain_concurrency.step);
    test_step.dependOn(toolchain_concurrency_step);

    const standard_step = b.step("test-standard-resources", "Validate standard library errors and allocation cleanup");
    const path_zx = @import("build/path_zx_impl.zig").create(b, compiler, target, optimize);
    const math_zx = @import("build/math_zx_impl.zig").create(b, compiler, target, optimize);
    const crypto_zx = @import("build/crypto_zx_impl.zig").create(b, compiler, target, optimize);
    const encoding_zx = @import("build/encoding_zx_impl.zig").create(b, compiler, target, optimize);
    const bytes_zx = @import("build/bytes_zx_impl.zig").create(b, compiler, target, optimize);
    const string_zx = @import("build/string_zx_impl.zig").create(b, compiler, target, optimize);

    const standard_resources_mod = consolidate.addDirectoryTestModule(
        b,
        "tests/standard/resources",
        &.{ "bytes", "crypto", "math", "string", "time" },
        target,
        optimize,
        &.{
            .{ .name = "standard", .module = compiler.module("standard") },
            .{ .name = "math_zx", .module = math_zx },
            .{ .name = "crypto_zx", .module = crypto_zx },
            .{ .name = "bytes_zx", .module = bytes_zx },
            .{ .name = "string_zx", .module = string_zx },
            .{ .name = "allocation_testing", .module = allocation_testing },
        },
    );

    const encoding_crypto_zx = @import("build/crypto_zx_impl.zig").createWithStandard(b, compiler, target, optimize, encoding_zx.standard);

    const encoding_resources_mod = consolidate.addDirectoryTestModule(
        b,
        "tests/standard/resources",
        &.{"allocation"},
        target,
        optimize,
        &.{
            .{ .name = "crypto_zx", .module = encoding_crypto_zx },
            .{ .name = "encoding_zx", .module = encoding_zx.module },
            .{ .name = "allocation_testing", .module = allocation_testing },
        },
    );

    const zlib_zx = @import("build/zlib_zx_impl.zig").create(b, compiler, target, optimize);

    const zlib_resources_mod = consolidate.addDirectoryTestModule(
        b,
        "tests/standard/resources",
        &.{ "zlib/compress", "zlib/decompress" },
        target,
        optimize,
        &.{
            .{ .name = "zlib_zx", .module = zlib_zx },
            .{ .name = "allocation_testing", .module = allocation_testing },
        },
    );

    const path_resources_tests = b.addTest(.{
        .name = "standard-path-resources",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tests/standard/resources/path_resolve_test.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "path_zx", .module = path_zx },
                .{ .name = "allocation_testing", .module = allocation_testing },
            },
        }),
    });

    const path_resources_step = b.step("test-standard-path", "Validate dual-platform internal std:path algorithms and OOM cleanup");
    const core_resources_run = consolidate.addTestRun(b, "standard-resources", optimize, standard_resources_mod);

    path_resources_step.dependOn(&b.addRunArtifact(path_resources_tests).step);
    standard_step.dependOn(path_resources_step);
    standard_step.dependOn(core_resources_run);
    b.step("test-standard-core-resources", "Validate core standard library resource tests").dependOn(core_resources_run);
    standard_step.dependOn(consolidate.addTestRun(b, "encoding-resources", optimize, encoding_resources_mod));
    standard_step.dependOn(consolidate.addTestRun(b, "zlib-resources", optimize, zlib_resources_mod));

    const url_zx = @import("build/url_zx_impl.zig").create(b, compiler, target, optimize);

    standard_step.dependOn(@import("build/url_file.zig").add(b, url_zx, target, optimize));
    standard_step.dependOn(@import("build/url_api_resources.zig").add(b, url_zx, target, optimize));
    standard_step.dependOn(@import("build/url_parser.zig").add(b, url_zx, target, optimize));
    standard_step.dependOn(@import("build/url_host.zig").add(b, url_zx, target, optimize));
    standard_step.dependOn(@import("build/url_idna.zig").add(b, url_zx, target, optimize));
    standard_step.dependOn(@import("build/url_punycode.zig").add(b, url_zx, target, optimize));
    standard_step.dependOn(@import("build/url_nfc.zig").add(b, url_zx, target, optimize));
    standard_step.dependOn(@import("build/url_primitives.zig").add(b, url_zx, target, optimize));
    standard_step.dependOn(@import("build/standard_fs.zig").add(b, compiler, target, optimize));
    standard_step.dependOn(@import("build/standard_json.zig").add(b, compiler, cli_dependency, target, optimize));
    standard_step.dependOn(@import("build/standard_utf.zig").add(b, compiler, cli_dependency, target, optimize));
    standard_step.dependOn(@import("build/standard_bytes_scan.zig").add(b, compiler, cli_dependency, target, optimize));
    standard_step.dependOn(@import("build/standard_hash.zig").add(b, compiler, cli_dependency, target, optimize));
    standard_step.dependOn(@import("build/standard_float.zig").add(b, compiler, cli_dependency, target, optimize));
    standard_step.dependOn(@import("build/standard_rand.zig").add(b, compiler, cli_dependency, target, optimize));
    standard_step.dependOn(@import("build/standard_csv.zig").add(b, compiler, cli_dependency, target, optimize));
    standard_step.dependOn(@import("build/standard_bitset.zig").add(b, compiler, cli_dependency, target, optimize));
    standard_step.dependOn(@import("build/standard_compress.zig").add(b, compiler, cli_dependency, target, optimize));
    standard_step.dependOn(@import("build/standard_regex.zig").add(b, compiler, cli_dependency, target, optimize));
    standard_step.dependOn(@import("build/standard_cli.zig").add(b, compiler, target, optimize));
    standard_step.dependOn(@import("build/standard_url_querystring.zig").add(b, compiler, target, optimize));
    standard_step.dependOn(@import("build/child_input.zig").add(b, compiler, target, optimize));
    standard_step.dependOn(@import("build/child_process.zig").add(b, compiler, cli_dependency, target, optimize));
    standard_step.dependOn(@import("build/process_context.zig").add(b, compiler, target, optimize));
    standard_step.dependOn(@import("build/process_stdio.zig").add(b, compiler, cli_dependency, target, optimize));
    standard_step.dependOn(@import("build/http.zig").add(b, compiler, cli_dependency, target, optimize));
    test_step.dependOn(standard_step);
    test_step.dependOn(@import("build/test_doubles.zig").add(b, cli_dependency));
    test_step.dependOn(@import("build/bt8_security.zig").add(b, cli_dependency));
    test_step.dependOn(@import("build/bt9_test_tier.zig").add(b, cli_dependency));

    const verify_step = @import("build/verify.zig").add(b, cli_dependency);

    test_step.dependOn(verify_step);
    test_step.dependOn(@import("build/module_graphs.zig").add(b, rx, target, optimize, suites.module_graphs));

    const catalog_check_scripts = [_][]const u8{
        "src/generate_module_graphs.ts",
        "src/generate_arrow_bodies.ts",
        "src/generate_arrow_returns.ts",
        "src/generate_regexp_comments.ts",
        "src/generate_primitive_literals.ts",
        "src/generate_string_source.ts",
        "src/generate_exponent_names.ts",
        "src/generate_decimal_literals.ts",
        "src/generate_identifier_digits.ts",
        "src/generate_ascii_identifiers.ts",
        "src/generate_keyword_bindings.ts",
        "src/generate_comment_characters.ts",
        "src/generate_comment_terminators.ts",
        "src/generate_comment_exposure.ts",
        "src/generate_whitespace_positions.ts",
        "src/generate_whitespace_rejections.ts",
        "src/generate_string_terminators.ts",
        "src/generate_call_remaining.ts",
        "src/generate_call_spread_protocols.ts",
        "src/generate_call_object_spread.ts",
        "src/generate_call_arguments.ts",
        "src/generate_optional_chain_remaining.ts",
        "src/generate_optional_chain_boundary.ts",
        "src/generate_member_base.ts",
        "src/generate_call_basics.ts",
        "src/generate_property_remaining.ts",
        "src/generate_property_lookup.ts",
        "src/generate_property_primitives.ts",
        "src/generate_coalesce_mixing.ts",
        "src/generate_grouping_values.ts",
        "src/generate_template_remaining.ts",
        "src/generate_concatenation_remaining.ts",
        "src/generate_template_segments.ts",
        "src/generate_template_escapes.ts",
        "src/generate_template_calls.ts",
        "src/generate_template_newlines.ts",
        "src/generate_template_members.ts",
        "src/generate_template_order.ts",
        "src/generate_template_primitives.ts",
        "src/generate_template_delimiters.ts",
        "src/generate_template_characters.ts",
        "src/generate_template_nested.ts",
        "src/generate_nested_collections.ts",
        "src/generate_bare_blocks.ts",
        "src/generate_block_syntax.ts",
        "src/generate_switch_redeclarations.ts",
        "src/generate_switch_declarations.ts",
        "src/generate_switch_environment.ts",
        "src/generate_switch_nested.ts",
        "src/generate_switch_scope.ts",
        "src/generate_switch_scalars.ts",
        "src/generate_switch_statement.ts",
        "src/generate_return_top_level.ts",
        "src/generate_return_statement.ts",
        "src/generate_if_remaining.ts",
        "src/generate_for_updates.ts",
        "src/generate_if_declarations.ts",
        "src/generate_if_truthiness.ts",
        "src/generate_if_nested.ts",
        "src/generate_if_statement.ts",
        "src/generate_object_computed.ts",
        "src/generate_object_shorthand.ts",
        "src/generate_object_fields.ts",
        "src/generate_array_spread_protocols.ts",
        "src/generate_array_spread_errors.ts",
        "src/generate_array_spread.ts",
        "src/generate_object_duplicate.ts",
        "src/generate_object_construction.ts",
        "src/generate_array_order.ts",
        "src/generate_array_callbacks.ts",
        "src/generate_callback_arguments.ts",
        "src/generate_callback_contexts.ts",
        "src/generate_callback_array_observations.ts",
        "src/generate_array_pop.ts",
        "src/generate_tuple_bindings.ts",
        "src/generate_const_initializers.ts",
        "src/generate_array_literal.ts",
        "src/generate_unary_plus_boundary.ts",
        "src/generate_match_ownership.ts",
        "src/generate_match_modules.ts",
        "src/generate_relational_names.ts",
        "src/generate_relational_whitespace.ts",
        "src/generate_less_than_conversion.ts",
        "src/generate_relational_conversion.ts",
        "src/generate_relational_string_conversion.ts",
        "src/generate_relational_assignment.ts",
        "src/generate_relational_string_order.ts",
        "src/generate_subtraction_names.ts",
        "src/generate_subtraction_order.ts",
        "src/generate_subtraction_conversion.ts",
        "src/generate_subtraction_whitespace.ts",
        "src/generate_multiplication_conversion.ts",
        "src/generate_multiplication_whitespace.ts",
        "src/generate_multiplication_order.ts",
        "src/generate_division_conversion.ts",
        "src/generate_division_whitespace.ts",
        "src/generate_division_order.ts",
        "src/generate_division_names.ts",
        "src/generate_modulus_conversion.ts",
        "src/generate_modulus_whitespace.ts",
        "src/generate_modulus_order.ts",
        "src/generate_modulus_names.ts",
        "src/generate_addition_names.ts",
        "src/generate_addition_whitespace.ts",
        "src/generate_addition_order.ts",
        "src/generate_addition_strings.ts",
        "src/generate_addition_conversion.ts",
        "src/generate_equality_names.ts",
        "src/generate_equality_assignment.ts",
        "src/generate_equality_whitespace.ts",
        "src/generate_aggregate_equality.ts",
        "src/generate_optional_equality.ts",
        "src/generate_null_inequality.ts",
        "src/generate_reverse_projections.ts",
        "src/generate_json_lexical.ts",
        "src/generate_string_storage.ts",
        "src/generate_optional_floating.ts",
        "src/generate_equality_conversion.ts",
        "src/generate_boolean_inequality.ts",
        "src/generate_boolean_null.ts",
        "src/generate_optional_enum.ts",
        "src/generate_relational_strings.ts",
        "src/generate_relational_source.ts",
        "src/generate_comparison_trace.ts",
        "src/generate_match_default.ts",
        "src/generate_match_scalars.ts",
        "src/generate_match_floating.ts",
        "src/generate_match_frontend.ts",
        "src/generate_match_trace.ts",
        "src/generate_selection_identity.ts",
        "src/generate_coalesce_values.ts",
        "src/generate_coalesce_logical.ts",
        "src/generate_coalesce_trace.ts",
        "src/generate_conditional.ts",
        "src/generate_logical_assignment.ts",
        "src/generate_logical_trace.ts",
        "src/generate_logical_binary.ts",
        "src/generate_zlib.ts",
        "src/generate_url_api.ts",
        "src/generate_url_search_params.ts",
        "src/generate_querystring.ts",
        "src/generate_crypto_kdf.ts",
        "src/generate_crypto_aead.ts",
        "src/generate_primitive_equality.ts",
        "src/generate_remainder.ts",
        "src/generate_path_resolution.ts",
        "src/generate_paths.ts",
        "src/generate_addition_grouping.ts",
        "src/generate_subtraction.ts",
        "src/generate_addition.ts",
        "src/generate_operand_errors.ts",
        "src/generate_multiplication_names.ts",
        "src/generate_multiplication_grouping.ts",
        "src/generate_multiplication.ts",
        "src/generate_standard_errors.ts",
        "src/generate_standard.ts",
        "src/generate_division.ts",
        "src/generate_comments.ts",
        "src/generate_store.ts",
        "src/generate_logical_not.ts",
        "src/generate_block_comments.ts",
        "src/generate_unary_minus.ts",
        "src/generate_module_paths.ts",
        "src/generate_float_comparisons.ts",
        "src/generate_division_grouping.ts",
        "src/generate_lexical.ts",
        "src/generate_numeric_boundaries.ts",
        "src/generate_rounding_steps.ts",
        "src/generate_string_lexical.ts",
        "src/generate_control.ts",
        "src/generate_operator_types.ts",
        "src/generate_integer_safety.ts",
        "src/generate_compound_integer.ts",
        "src/generate_numeric_literals.ts",
        "src/generate_ownership.ts",
        "src/generate_collections.ts",
        "src/generate_strings.ts",
        "src/generate_state_updates.ts",
        "src/generate_compound_whitespace.ts",
        "src/generate_compound_references.ts",
        "src/generate_assignment_boundaries.ts",
        "src/generate_filter_selection.ts",
        "src/generate_map_projection.ts",
        "src/generate_every_observers.ts",
        "src/generate_for_each_reviews.ts",
        "src/generate_list_predicates.ts",
        "src/generate_predicate_reviews.ts",
        "src/generate_reduce_fold.ts",
        "src/generate_reduce_observers.ts",
        "src/generate_reduce_trace.ts",
        "src/generate_reduce_without_initial.ts",
        "src/generate_void_originals.ts",
        "src/audit_matrix.ts",
    };

    const catalog_checks = consolidate.addBatchCheckWithZxc(
        b,
        "catalog_checks.ok",
        &catalog_check_scripts,
        &.{"suites.json"},
        cli_dependency.namedLazyPath("zxc"),
    );

    for ([_][]const u8{ "src", "tests", "upstream" }) |dir| {
        consolidate.trackDirectory(b, catalog_checks, dir) catch @panic("cannot enumerate catalog inputs");
    }

    b.step("check-catalogs", "Check generated conformance catalogs").dependOn(&catalog_checks.step);
}
