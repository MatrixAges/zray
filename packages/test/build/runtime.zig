const std = @import("std");
const Suite = @import("catalog.zig").RuntimeSuite;
const application_json = @import("application_json.zig");
const consolidate = @import("consolidate.zig");

const Group = enum(u3) {
    standard = 0,
    floating = 1,
    control_a = 2,
    control_b = 3,
    collections_a = 4,
    collections_b = 5,
};

const group_count = std.enums.values(Group).len;

const group_names = [group_count][]const u8{
    "runtime-standard",
    "runtime-floating",
    "runtime-control-a",
    "runtime-control-b",
    "runtime-collections-a",
    "runtime-collections-b",
};

fn suiteUsesBits(suite: Suite) bool {
    return suite.kind == .state_update or suite.kind == .state_update_whitespace or suite.kind == .floating or suite.kind == .floating_comparison or suite.kind == .floating_unary or suite.kind == .floating_ternary;
}

fn dependGroup(target_step: *std.Build.Step, mask: *u8, group_index: usize, run_step: *std.Build.Step) void {
    const bit = @as(u8, 1) << @intCast(group_index);

    if ((mask.* & bit) == 0) {
        mask.* |= bit;

        target_step.dependOn(run_step);
    }
}

pub fn add(b: *std.Build, compiler: *std.Build.Dependency, cli: *std.Build.Dependency, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, suites: []const Suite) *std.Build.Step {
    const step = b.step("test-runtime", "Run conformance cases through generated Zig");
    const for_updates_step = b.step("test-for-updates", "Execute original numeric for updates through explicit loop state");
    const assignment_boundaries_step = b.step("test-assignment-boundaries", "Execute original assignment targets and ASCII whitespace statements");
    const compound_whitespace_step = b.step("test-compound-whitespace", "Check actual compound update whitespace and signed-zero writes");
    const references_step = b.step("test-compound-references", "Check compound reference resolution and actual original writebacks");
    const updates_step = b.step("test-state-updates", "Execute upstream numeric state updates and floating writeback boundaries");
    const owned_step = b.step("test-owned-collections", "Run collection cases with locally constructed owners");
    const floating_step = b.step("test-floating", "Run exact floating bit-pattern conformance cases");
    const rounding_steps_step = b.step("test-number-rounding", "Execute original binary64 rounding after each arithmetic step");
    const number_special_step = b.step("test-number-special-values", "Execute original NaN signed zero and infinity comparisons");
    const number_power_step = b.step("test-number-power-boundaries", "Execute original power of two products and signed overflow boundaries");
    const boolean_null_step = b.step("test-boolean-null", "Execute original boolean negation and typed null binding");
    const boolean_assignment_step = b.step("test-boolean-assignment-controls", "Execute assignable state field controls for boolean literal targets");
    const standard_step = b.step("test-standard-runtime", "Run standard interfaces through their shared ABI");
    const logical_step = b.step("test-logical-binary", "Run logical AND and OR source and short circuit cases");
    const zlib_step = b.step("test-zlib", "Run independent compressed input and decompression boundary cases");
    const url_search_params_step = b.step("test-url-search-params", "Execute immutable URL query list operations and encoding boundaries");
    const url_api_step = b.step("test-url-api", "Execute all public URL APIs through ZX and shared native ABI");
    const querystring_step = b.step("test-querystring", "Run querystring semantic cases through the shared ABI");
    const match_modules_step = b.step("test-match-modules", "Execute cross module match enum identity and lazy patterns");
    const relational_whitespace_step = b.step("test-relational-whitespace", "Run original relational whitespace expressions and numeric boundaries");
    const null_inequality_step = b.step("test-null-inequality", "Execute typed null inequality observations and existing boolean numeric controls");
    const call_object_spread_step = b.step("test-call-object-spread", "Execute object spread arguments across imported functions");
    const call_arguments_step = b.step("test-call-arguments", "Execute imported single-input calls with trailing commas");
    const call_whitespace_step = b.step("test-call-whitespace", "Execute imported calls separated from arguments by whitespace");
    const property_whitespace_step = b.step("test-property-whitespace", "Execute static member access with whitespace");
    const property_lookup_step = b.step("test-property-lookup", "Execute own property lookup assertions");
    const property_step = b.step("test-property-primitives", "Execute supported primitive property access assertions");
    const arrow_bodies_step = b.step("test-arrow-bodies", "Execute inline arrow expression bodies and post-arrow line endings");
    const grouping_step = b.step("test-grouping-values", "Execute grouping values and whitespace cases");
    const template_segments_step = b.step("test-template-segments", "Execute empty and nonempty template text segments");
    const template_calls_step = b.step("test-template-calls", "Execute function results in template interpolation positions");
    const template_newlines_step = b.step("test-template-newlines", "Execute raw template newline normalization and escape controls");
    const template_members_step = b.step("test-template-members", "Execute member values inside template interpolation");
    const template_primitives_step = b.step("test-template-primitives", "Execute primitive template interpolation values");
    const template_delimiters_step = b.step("test-template-delimiters", "Execute quoted and commented interpolation boundaries");
    const template_characters_step = b.step("test-template-characters", "Execute template escapes and literal interpolation markers");
    const template_step = b.step("test-template-nesting", "Execute original and dynamic nested template literals");
    const tuple_bindings_step = b.step("test-tuple-bindings", "Execute static tuple binding order mixed types and discarded slots");
    const application_json_step = b.step("test-application-json", "Execute raw JSON lexical cases through generated native Wasm and WASI applications");
    const application_json_output_step = b.step("test-application-json-output", "Execute finite and non-finite JSON output boundaries in native Wasm and WASI applications");
    const application_json_gateway_step = @import("application_json_gateway.zig").add(b, cli, optimize, suites);
    const list_reverse_step = b.step("test-list-reverse", "Execute owned reverse cases and original dense value projections");
    const array_pop_step = b.step("test-array-pop", "Execute empty pop after explicit list removal");
    const array_callbacks_step = b.step("test-array-callbacks", "Execute upstream dense array callback values seed and ordering");
    const reduce_observers_step = b.step("test-reduce-observers", "Execute reduce invocation counts and accumulator argument traces");
    const every_observers_step = b.step("test-every-observers", "Execute universal predicate results stopping counts and input preservation");
    const predicate_values_step = b.step("test-list-predicate-values", "Execute direct every some constants nested calls and lazy bounds");
    const nested_collections_step = b.step("test-nested-collections", "Execute nested collection callbacks and restored scopes");
    const nested_step = b.step("test-switch-nested", "Execute nested switch selection");
    const scope_step = b.step("test-switch-scope", "Execute switch branch-local bindings");
    const switch_step = b.step("test-switch-scalars", "Execute switch scalar and enum matching");
    const return_step = b.step("test-return-statements", "Execute return line terminator semantics");
    const object_step = b.step("test-object-construction", "Execute object spread merge and override values");
    const array_literal_step = b.step("test-array-literal", "Execute original dense and nested array literal checks");
    const whitespace_positions_step = b.step("test-whitespace-positions", "Execute raw whitespace in code and strings");
    const comment_terminators_step = b.step("test-comment-terminators", "Execute code immediately following comment line terminators");
    const comment_characters_step = b.step("test-comment-characters", "Execute original comment control and Unicode characters");
    const regexp_comments_step = b.step("test-regexp-comments", "Execute comment boundaries found in regular expression cases");
    const string_source_step = b.step("test-string-source", "Execute original Unicode string source characters");
    const identifier_digits_step = b.step("test-identifier-digits", "Execute digit positions and distinct identifier bindings");
    const identifiers_step = b.step("test-ascii-identifiers", "Execute original ASCII identifier bindings");
    const decimal_step = b.step("test-decimal-original", "Execute original decimal and exponent literal values");
    const strings_step = b.step("test-strings", "Run string values and owned string collection cases");
    const list_range_step = b.step("test-list-range", "Execute strict dynamic list ranges and preserve caller values");
    const string_index_step = b.step("test-string-index", "Execute UTF-8 string byte indexing bounds decoding and lazy reads");

    const number_special_check = consolidate.addBatchCheck(
        b,
        "number_special_check.ok",
        &.{"src/generate_number_signed_zero.ts"},
        &.{ "src/models/ieee.ts", "src/models/rational.ts" },
    );

    number_special_step.dependOn(&number_special_check.step);
    step.dependOn(&number_special_check.step);

    const number_power_check = consolidate.addBatchCheck(
        b,
        "number_power_check.ok",
        &.{"src/generate_number_power_boundaries.ts"},
        &.{ "src/models/number_power_boundaries.ts", "src/models/ieee.ts", "src/models/rational.ts", "src/models/multiply.ts", "src/models/subtract.ts", "src/models/add.ts" },
    );

    number_power_step.dependOn(&number_power_check.step);
    step.dependOn(&number_power_check.step);

    const boolean_assignment_check = consolidate.addBatchCheck(
        b,
        "boolean_assignment_runtime_check.ok",
        &.{"src/generate_boolean_assignment.ts"},
        &.{},
    );

    boolean_assignment_step.dependOn(&boolean_assignment_check.step);
    step.dependOn(&boolean_assignment_check.step);
    step.dependOn(@import("immutable_list.zig").add(b, compiler, target, optimize, suites));
    step.dependOn(@import("rx_parallel_floating.zig").add(b, compiler, target, optimize, suites));
    step.dependOn(@import("rx_floating.zig").add(b, compiler, target, optimize, suites));
    step.dependOn(@import("reduce_floating.zig").add(b, compiler, target, optimize, suites));
    step.dependOn(@import("predicate_reviews.zig").add(b, compiler, target, optimize, suites));
    step.dependOn(@import("reduce_traces.zig").add(b, compiler, target, optimize, suites));
    step.dependOn(@import("filter_traces.zig").add(b, compiler, target, optimize, suites));
    step.dependOn(@import("map_traces.zig").add(b, compiler, target, optimize, suites));
    step.dependOn(@import("predicate_arguments.zig").add(b, compiler, target, optimize, suites));
    step.dependOn(@import("predicate_order.zig").add(b, compiler, target, optimize, suites));
    step.dependOn(@import("primitive_libraries.zig").add(b, cli, optimize));
    step.dependOn(application_json_gateway_step);
    application_json_output_step.dependOn(application_json_gateway_step);

    var grouped_suites: [group_count]std.ArrayList(Suite) = @splat(.empty);
    var control_toggle: usize = 0;
    var collections_toggle: usize = 0;

    for (suites) |suite| {
        if (suite.kind == .immutable_list or suite.kind == .rx_parallel_floating or suite.kind == .rx_floating or suite.kind == .floating_reduce or suite.kind == .predicate_trace or suite.kind == .reduce_trace or suite.kind == .filter_trace or suite.kind == .map_trace or suite.kind == .predicate_arguments or suite.kind == .predicate_order) continue;

        if (suite.platform) |required_platform| {
            const is_windows = target.result.os.tag == .windows;

            if ((required_platform == .windows) != is_windows) continue;
        }

        if (suite.kind == .application_json) {
            const run = application_json.add(b, cli, optimize, suite);

            step.dependOn(run);
            application_json_step.dependOn(run);

            if (std.mem.startsWith(u8, suite.name, "application-json-output-")) application_json_output_step.dependOn(run);

            continue;
        }

        const group: Group = if (suite.shared_abi)
            .standard

        else if (suiteUsesBits(suite) or suite.kind == .floating_optional)
            .floating
        else if (suite.kind == .collections) blk: {
            const g: Group = if ((collections_toggle & 1) == 0) .collections_a else .collections_b;

            collections_toggle += 1;

            break :blk g;
        } else blk: {
            const g: Group = if ((control_toggle & 1) == 0) .control_a else .control_b;

            control_toggle += 1;

            break :blk g;
        };

        grouped_suites[@backingInt(group)].append(b.allocator, suite) catch @panic("out of memory");
    }

    const zxc_std_pkg = b.dependency("zxc_std", .{});
    const zxc_std_target = b.dependency("zxc_std", .{ .target = target, .optimize = optimize });
    const sha256_backend = zxc_std_target.module("sha256_backend");
    const bytes_backend = zxc_std_target.module("bytes_backend");

    const string_mod = b.createModule(.{
        .root_source_file = zxc_std_pkg.path("src/string.zig"),
        .target = target,
        .optimize = optimize,
    });

    const Kind = @TypeOf(suites[0].kind);
    const kind_count = std.enums.values(Kind).len;
    var support_modules: [kind_count]?*std.Build.Module = @splat(null);
    var for_updates_mask: u8 = 0;
    var assignment_boundaries_mask: u8 = 0;
    var compound_whitespace_mask: u8 = 0;
    var references_mask: u8 = 0;
    var updates_mask: u8 = 0;
    var owned_mask: u8 = 0;
    var floating_mask: u8 = 0;
    var rounding_steps_mask: u8 = 0;
    var number_special_mask: u8 = 0;
    var number_power_mask: u8 = 0;
    var boolean_null_mask: u8 = 0;
    var boolean_assignment_mask: u8 = 0;
    var standard_mask: u8 = 0;
    var logical_mask: u8 = 0;
    var zlib_mask: u8 = 0;
    var url_search_params_mask: u8 = 0;
    var url_api_mask: u8 = 0;
    var querystring_mask: u8 = 0;
    var match_modules_mask: u8 = 0;
    var relational_whitespace_mask: u8 = 0;
    var null_inequality_mask: u8 = 0;
    var call_object_spread_mask: u8 = 0;
    var call_arguments_mask: u8 = 0;
    var call_whitespace_mask: u8 = 0;
    var property_whitespace_mask: u8 = 0;
    var property_lookup_mask: u8 = 0;
    var property_mask: u8 = 0;
    var arrow_bodies_mask: u8 = 0;
    var grouping_mask: u8 = 0;
    var template_segments_mask: u8 = 0;
    var template_calls_mask: u8 = 0;
    var template_newlines_mask: u8 = 0;
    var template_members_mask: u8 = 0;
    var template_primitives_mask: u8 = 0;
    var template_delimiters_mask: u8 = 0;
    var template_characters_mask: u8 = 0;
    var template_mask: u8 = 0;
    var tuple_bindings_mask: u8 = 0;
    var list_reverse_mask: u8 = 0;
    var array_pop_mask: u8 = 0;
    var array_callbacks_mask: u8 = 0;
    var reduce_observers_mask: u8 = 0;
    var every_observers_mask: u8 = 0;
    var predicate_values_mask: u8 = 0;
    var nested_collections_mask: u8 = 0;
    var nested_mask: u8 = 0;
    var scope_mask: u8 = 0;
    var switch_mask: u8 = 0;
    var return_mask: u8 = 0;
    var object_mask: u8 = 0;
    var array_literal_mask: u8 = 0;
    var whitespace_positions_mask: u8 = 0;
    var comment_terminators_mask: u8 = 0;
    var comment_characters_mask: u8 = 0;
    var regexp_comments_mask: u8 = 0;
    var string_source_mask: u8 = 0;
    var identifier_digits_mask: u8 = 0;
    var identifiers_mask: u8 = 0;
    var decimal_mask: u8 = 0;
    var strings_mask: u8 = 0;
    var list_range_mask: u8 = 0;
    var string_index_mask: u8 = 0;

    for (grouped_suites, 0..) |group_list, group_index| {
        if (group_list.items.len == 0) continue;

        var manifest_json: std.ArrayList(u8) = .empty;

        manifest_json.append(b.allocator, '[') catch @panic("out of memory");

        const batch_compile = b.addSystemCommand(&.{"node"});

        batch_compile.addFileArg(b.path("scripts/batch_compile_suites.mjs"));
        batch_compile.addFileInput(b.path("src/zig_string.ts"));
        batch_compile.addFileInput(b.path("src/shared/json.ts"));
        batch_compile.addFileInput(b.path("src/shared/zig_literal.ts"));
        batch_compile.addArg("--zxc");
        batch_compile.addFileArg(cli.namedLazyPath("zxc"));
        batch_compile.addArg("--out-dir");

        const compiled_dir = batch_compile.addOutputDirectoryArg(b.fmt("{s}-compiled", .{group_names[group_index]}));

        for (group_list.items, 0..) |suite, local_idx| {
            const base = b.fmt("tests/{s}", .{suite.path});
            const zx_path = b.fmt("{s}.zx", .{base});
            const jsonl_path = b.fmt("{s}.jsonl", .{base});
            const emitter = if (suiteUsesBits(suite)) "floating" else "control";

            if (local_idx > 0) manifest_json.append(b.allocator, ',') catch @panic("out of memory");

            const kind = @tagName(suite.kind);
            const program_name = if (suite.shared_abi) b.fmt("program_{d}", .{local_idx}) else "program.zig";

            manifest_json.print(
                b.allocator,
                "{{\"id\":\"{d}\",\"name\":\"{s}\",\"kind\":\"{s}\",\"support\":\"support_{s}\"," ++
                    "\"program\":\"{s}\",\"zx\":\"{s}\",\"jsonl\":\"{s}\",\"emitter\":\"{s}\"}}",
                .{ local_idx, suite.name, kind, kind, program_name, zx_path, jsonl_path, emitter },
            ) catch @panic("out of memory");

            batch_compile.addFileInput(b.path(zx_path));
            batch_compile.addFileInput(b.path(jsonl_path));
            for (suite.sources) |source| batch_compile.addFileInput(b.path(b.fmt("tests/{s}", .{source})));
        }

        manifest_json.append(b.allocator, ']') catch @panic("out of memory");

        const manifest_files = b.addWriteFiles();
        const manifest_file = manifest_files.add(b.fmt("{s}.json", .{group_names[group_index]}), manifest_json.items);

        batch_compile.addArg("--manifest");
        batch_compile.addFileArg(manifest_file);

        const group_mod = b.createModule(.{
            .root_source_file = compiled_dir.path(b, "group_root.zig"),
            .target = target,
            .optimize = optimize,
        });

        var added_support: [kind_count]bool = @splat(false);
        const std_copies = if (group_index == @backingInt(Group.standard)) b.addWriteFiles() else null;

        for (group_list.items, 0..) |suite, local_idx| {
            const kind_index = @backingInt(suite.kind);

            const support = support_modules[kind_index] orelse blk: {
                const mod = b.createModule(.{
                    .root_source_file = b.path(b.fmt("tests/support/{s}.zig", .{@tagName(suite.kind)})),
                    .target = target,
                    .optimize = optimize,
                });

                support_modules[kind_index] = mod;

                break :blk mod;
            };

            if (!added_support[kind_index]) {
                added_support[kind_index] = true;

                group_mod.addImport(b.fmt("support_{s}", .{@tagName(suite.kind)}), support);
            }

            if (suite.shared_abi) {
                const program = b.createModule(.{
                    .root_source_file = compiled_dir.path(b, b.fmt("{d}/program.zig", .{local_idx})),
                    .target = target,
                    .optimize = optimize,
                });

                const abi = b.createModule(.{
                    .root_source_file = compiled_dir.path(b, b.fmt("{d}/program.zig.abi.zig", .{local_idx})),
                    .target = target,
                    .optimize = optimize,
                });

                const std_dir = std_copies.?.addCopyDirectory(zxc_std_pkg.path("src"), b.fmt("std_{d}", .{local_idx}), .{});

                const standard = b.createModule(.{
                    .root_source_file = std_dir.path(b, "root.zig"),
                    .target = target,
                    .optimize = optimize,
                    .imports = &.{.{ .name = "zxc_abi", .module = abi }},
                });

                standard.addImport("sha256_backend", sha256_backend);
                standard.addImport("bytes_backend", bytes_backend);
                program.addImport("zxc_abi", abi);
                program.addImport("zxc_standard", standard);
                program.addImport("zxc_string", string_mod);
                group_mod.addImport(b.fmt("program_{d}", .{local_idx}), program);
            }
        }

        const run_step = consolidate.addTestRun(b, group_names[group_index], optimize, group_mod);

        const group_step = b.step(
            b.fmt("test-{s}", .{group_names[group_index]}),
            b.fmt("Run {s} conformance suite group", .{group_names[group_index]}),
        );

        group_step.dependOn(run_step);
        step.dependOn(run_step);

        for (group_list.items) |suite| {
            const uses_bits = suiteUsesBits(suite);

            if (std.mem.startsWith(u8, suite.name, "for-updates-")) dependGroup(for_updates_step, &for_updates_mask, group_index, run_step);
            if (std.mem.startsWith(u8, suite.name, "assignment-boundaries-")) dependGroup(assignment_boundaries_step, &assignment_boundaries_mask, group_index, run_step);
            if (std.mem.startsWith(u8, suite.name, "state-update-whitespace-")) dependGroup(compound_whitespace_step, &compound_whitespace_mask, group_index, run_step);
            if (std.mem.startsWith(u8, suite.name, "state-update-reference-")) dependGroup(references_step, &references_mask, group_index, run_step);
            if (std.mem.startsWith(u8, suite.name, "state-update-")) dependGroup(updates_step, &updates_mask, group_index, run_step);
            if (std.mem.startsWith(u8, suite.name, "arrow-bodies-")) dependGroup(arrow_bodies_step, &arrow_bodies_mask, group_index, run_step);
            if (std.mem.startsWith(u8, suite.name, "call-object-spread-")) dependGroup(call_object_spread_step, &call_object_spread_mask, group_index, run_step);
            if (std.mem.startsWith(u8, suite.name, "call-arguments-")) dependGroup(call_arguments_step, &call_arguments_mask, group_index, run_step);
            if (std.mem.startsWith(u8, suite.name, "regexp-comment-")) dependGroup(regexp_comments_step, &regexp_comments_mask, group_index, run_step);
            if (std.mem.eql(u8, suite.name, "string-source")) dependGroup(string_source_step, &string_source_mask, group_index, run_step);
            if (std.mem.startsWith(u8, suite.name, "whitespace-positions-")) dependGroup(whitespace_positions_step, &whitespace_positions_mask, group_index, run_step);
            if (std.mem.startsWith(u8, suite.name, "comment-terminators-")) dependGroup(comment_terminators_step, &comment_terminators_mask, group_index, run_step);
            if (std.mem.startsWith(u8, suite.name, "comment-characters-")) dependGroup(comment_characters_step, &comment_characters_mask, group_index, run_step);
            if (std.mem.startsWith(u8, suite.name, "identifier-digits-")) dependGroup(identifier_digits_step, &identifier_digits_mask, group_index, run_step);
            if (std.mem.eql(u8, suite.name, "ascii-identifiers")) dependGroup(identifiers_step, &identifiers_mask, group_index, run_step);
            if (std.mem.eql(u8, suite.name, "decimal-original")) dependGroup(decimal_step, &decimal_mask, group_index, run_step);
            if (std.mem.startsWith(u8, suite.name, "call-whitespace-")) dependGroup(call_whitespace_step, &call_whitespace_mask, group_index, run_step);
            if (std.mem.startsWith(u8, suite.name, "property-whitespace-")) dependGroup(property_whitespace_step, &property_whitespace_mask, group_index, run_step);
            if (std.mem.startsWith(u8, suite.name, "property-lookup-")) dependGroup(property_lookup_step, &property_lookup_mask, group_index, run_step);
            if (std.mem.startsWith(u8, suite.name, "property-primitives-")) dependGroup(property_step, &property_mask, group_index, run_step);
            if (std.mem.startsWith(u8, suite.name, "grouping-values-")) dependGroup(grouping_step, &grouping_mask, group_index, run_step);
            if (std.mem.startsWith(u8, suite.name, "template-segments-")) dependGroup(template_segments_step, &template_segments_mask, group_index, run_step);
            if (std.mem.startsWith(u8, suite.name, "template-calls-")) dependGroup(template_calls_step, &template_calls_mask, group_index, run_step);
            if (std.mem.startsWith(u8, suite.name, "template-newlines-")) dependGroup(template_newlines_step, &template_newlines_mask, group_index, run_step);
            if (std.mem.startsWith(u8, suite.name, "template-members-")) dependGroup(template_members_step, &template_members_mask, group_index, run_step);
            if (std.mem.startsWith(u8, suite.name, "template-primitives-")) dependGroup(template_primitives_step, &template_primitives_mask, group_index, run_step);
            if (std.mem.startsWith(u8, suite.name, "template-delimiters-")) dependGroup(template_delimiters_step, &template_delimiters_mask, group_index, run_step);
            if (std.mem.startsWith(u8, suite.name, "template-characters-")) dependGroup(template_characters_step, &template_characters_mask, group_index, run_step);
            if (std.mem.startsWith(u8, suite.name, "template-nested-")) dependGroup(template_step, &template_mask, group_index, run_step);
            if (std.mem.startsWith(u8, suite.name, "array-callbacks-")) dependGroup(array_callbacks_step, &array_callbacks_mask, group_index, run_step);
            if (std.mem.eql(u8, suite.name, "array-callbacks-reduce-observers")) dependGroup(reduce_observers_step, &reduce_observers_mask, group_index, run_step);
            if (std.mem.startsWith(u8, suite.name, "every-observers-")) dependGroup(every_observers_step, &every_observers_mask, group_index, run_step);
            if (std.mem.startsWith(u8, suite.name, "list-predicate-")) dependGroup(predicate_values_step, &predicate_values_mask, group_index, run_step);
            if (std.mem.startsWith(u8, suite.name, "tuple-bindings-")) dependGroup(tuple_bindings_step, &tuple_bindings_mask, group_index, run_step);
            if (std.mem.eql(u8, suite.name, "array-pop-after-removal")) dependGroup(array_pop_step, &array_pop_mask, group_index, run_step);
            if (std.mem.startsWith(u8, suite.name, "nested-collections-")) dependGroup(nested_collections_step, &nested_collections_mask, group_index, run_step);
            if (std.mem.startsWith(u8, suite.name, "switch-nested-")) dependGroup(nested_step, &nested_mask, group_index, run_step);
            if (std.mem.startsWith(u8, suite.name, "switch-scope-")) dependGroup(scope_step, &scope_mask, group_index, run_step);
            if (std.mem.startsWith(u8, suite.name, "switch-scalars-")) dependGroup(switch_step, &switch_mask, group_index, run_step);
            if (std.mem.startsWith(u8, suite.name, "return-statement-")) dependGroup(return_step, &return_mask, group_index, run_step);
            if (std.mem.startsWith(u8, suite.name, "object-construction-")) dependGroup(object_step, &object_mask, group_index, run_step);
            if (std.mem.startsWith(u8, suite.name, "array-literal-")) dependGroup(array_literal_step, &array_literal_mask, group_index, run_step);
            if (std.mem.eql(u8, suite.name, "comparison-whitespace")) dependGroup(relational_whitespace_step, &relational_whitespace_mask, group_index, run_step);
            if (std.mem.startsWith(u8, suite.path, "language/expressions/comparison/null_inequality/") or std.mem.eql(u8, suite.path, "language/expressions/comparison/optional/bool") or std.mem.eql(u8, suite.path, "language/expressions/comparison/optional/f64")) dependGroup(null_inequality_step, &null_inequality_mask, group_index, run_step);
            if (std.mem.startsWith(u8, suite.path, "built_ins/list/reverse/")) dependGroup(list_reverse_step, &list_reverse_mask, group_index, run_step);
            if (std.mem.indexOf(u8, suite.path, "/owned/") != null) dependGroup(owned_step, &owned_mask, group_index, run_step);
            if (std.mem.startsWith(u8, suite.path, "standard/url/search_params/")) dependGroup(url_search_params_step, &url_search_params_mask, group_index, run_step);
            if (std.mem.startsWith(u8, suite.path, "standard/url/api/")) dependGroup(url_api_step, &url_api_mask, group_index, run_step);
            if (std.mem.startsWith(u8, suite.path, "standard/querystring/")) dependGroup(querystring_step, &querystring_mask, group_index, run_step);
            if (std.mem.startsWith(u8, suite.path, "language/expressions/match/modules/")) dependGroup(match_modules_step, &match_modules_mask, group_index, run_step);
            if (std.mem.startsWith(u8, suite.path, "standard/zlib/")) dependGroup(zlib_step, &zlib_mask, group_index, run_step);
            if (std.mem.startsWith(u8, suite.path, "language/expressions/logical_and/") or std.mem.startsWith(u8, suite.path, "language/expressions/logical_or/")) dependGroup(logical_step, &logical_mask, group_index, run_step);
            if (uses_bits or suite.kind == .floating_optional) dependGroup(floating_step, &floating_mask, group_index, run_step);
            if (std.mem.startsWith(u8, suite.path, "language/types/number/rounding/")) dependGroup(rounding_steps_step, &rounding_steps_mask, group_index, run_step);
            if (std.mem.startsWith(u8, suite.path, "language/types/number/power_boundaries/")) dependGroup(number_power_step, &number_power_mask, group_index, run_step);
            if (std.mem.eql(u8, suite.path, "language/expressions/comparison/f64") or std.mem.eql(u8, suite.path, "language/expressions/comparison/f64_negated") or std.mem.eql(u8, suite.path, "language/types/number/signed_zero/division")) dependGroup(number_special_step, &number_special_mask, group_index, run_step);
            if (std.mem.eql(u8, suite.path, "language/types/boolean/negation") or std.mem.eql(u8, suite.path, "language/types/null/binding")) dependGroup(boolean_null_step, &boolean_null_mask, group_index, run_step);
            if (std.mem.startsWith(u8, suite.path, "language/types/boolean/assignment/")) dependGroup(boolean_assignment_step, &boolean_assignment_mask, group_index, run_step);
            if (suite.shared_abi) dependGroup(standard_step, &standard_mask, group_index, run_step);
            if (std.mem.startsWith(u8, suite.path, "built_ins/string/")) dependGroup(strings_step, &strings_mask, group_index, run_step);
            if (std.mem.startsWith(u8, suite.path, "built_ins/list/range_extract/")) dependGroup(list_range_step, &list_range_mask, group_index, run_step);
            if (std.mem.startsWith(u8, suite.path, "built_ins/string/index/")) dependGroup(string_index_step, &string_index_mask, group_index, run_step);
        }
    }

    return step;
}
