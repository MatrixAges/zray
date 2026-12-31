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

const Selections = std.AutoArrayHashMapUnmanaged(*std.Build.Step, std.ArrayList(Suite));

fn select(b: *std.Build, selections: *Selections, owner: *std.Build.Step, suite: Suite) void {
    const entry = selections.getOrPut(b.allocator, owner) catch @panic("out of memory");

    if (!entry.found_existing) entry.value_ptr.* = .empty;

    entry.value_ptr.append(b.allocator, suite) catch @panic("out of memory");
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

    consolidate.trackDirectory(b, number_special_check, "tests/language/types/number/signed_zero") catch @panic("cannot enumerate runtime inputs");
    number_special_step.dependOn(&number_special_check.step);
    step.dependOn(&number_special_check.step);

    const number_power_check = consolidate.addBatchCheck(
        b,
        "number_power_check.ok",
        &.{"src/generate_number_power_boundaries.ts"},
        &.{ "src/models/number_power_boundaries.ts", "src/models/ieee.ts", "src/models/rational.ts", "src/models/multiply.ts", "src/models/subtract.ts", "src/models/add.ts" },
    );

    consolidate.trackDirectory(b, number_power_check, "tests/language/types/number/power_boundaries") catch @panic("cannot enumerate runtime inputs");
    number_power_step.dependOn(&number_power_check.step);
    step.dependOn(&number_power_check.step);

    const boolean_assignment_check = consolidate.addBatchCheck(
        b,
        "boolean_assignment_runtime_check.ok",
        &.{"src/generate_boolean_assignment.ts"},
        &.{},
    );

    consolidate.trackDirectory(b, boolean_assignment_check, "tests/language/types/boolean/assignment") catch @panic("cannot enumerate runtime inputs");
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
    const Kind = @TypeOf(suites[0].kind);
    const kind_count = std.enums.values(Kind).len;
    var support_modules: [kind_count]?*std.Build.Module = @splat(null);

    for (grouped_suites, 0..) |group_list, group_index| {
        if (group_list.items.len == 0) continue;

        const group_step = b.step(
            b.fmt("test-{s}", .{group_names[group_index]}),
            b.fmt("Run {s} conformance suite group", .{group_names[group_index]}),
        );

        // Only the full group belongs to the default run. Named steps get
        // their own manifests so unrelated programs are never compiled.
        step.dependOn(group_step);

        var selections: Selections = .empty;

        selections.put(b.allocator, group_step, group_list) catch @panic("out of memory");

        for (group_list.items) |suite| {
            const uses_bits = suiteUsesBits(suite);

            if (std.mem.startsWith(u8, suite.name, "for-updates-")) select(b, &selections, for_updates_step, suite);
            if (std.mem.startsWith(u8, suite.name, "assignment-boundaries-")) select(b, &selections, assignment_boundaries_step, suite);
            if (std.mem.startsWith(u8, suite.name, "state-update-whitespace-")) select(b, &selections, compound_whitespace_step, suite);
            if (std.mem.startsWith(u8, suite.name, "state-update-reference-")) select(b, &selections, references_step, suite);
            if (std.mem.startsWith(u8, suite.name, "state-update-")) select(b, &selections, updates_step, suite);
            if (std.mem.startsWith(u8, suite.name, "arrow-bodies-")) select(b, &selections, arrow_bodies_step, suite);
            if (std.mem.startsWith(u8, suite.name, "call-object-spread-")) select(b, &selections, call_object_spread_step, suite);
            if (std.mem.startsWith(u8, suite.name, "call-arguments-")) select(b, &selections, call_arguments_step, suite);
            if (std.mem.startsWith(u8, suite.name, "regexp-comment-")) select(b, &selections, regexp_comments_step, suite);
            if (std.mem.eql(u8, suite.name, "string-source")) select(b, &selections, string_source_step, suite);
            if (std.mem.startsWith(u8, suite.name, "whitespace-positions-")) select(b, &selections, whitespace_positions_step, suite);
            if (std.mem.startsWith(u8, suite.name, "comment-terminators-")) select(b, &selections, comment_terminators_step, suite);
            if (std.mem.startsWith(u8, suite.name, "comment-characters-")) select(b, &selections, comment_characters_step, suite);
            if (std.mem.startsWith(u8, suite.name, "identifier-digits-")) select(b, &selections, identifier_digits_step, suite);
            if (std.mem.eql(u8, suite.name, "ascii-identifiers")) select(b, &selections, identifiers_step, suite);
            if (std.mem.eql(u8, suite.name, "decimal-original")) select(b, &selections, decimal_step, suite);
            if (std.mem.startsWith(u8, suite.name, "call-whitespace-")) select(b, &selections, call_whitespace_step, suite);
            if (std.mem.startsWith(u8, suite.name, "property-whitespace-")) select(b, &selections, property_whitespace_step, suite);
            if (std.mem.startsWith(u8, suite.name, "property-lookup-")) select(b, &selections, property_lookup_step, suite);
            if (std.mem.startsWith(u8, suite.name, "property-primitives-")) select(b, &selections, property_step, suite);
            if (std.mem.startsWith(u8, suite.name, "grouping-values-")) select(b, &selections, grouping_step, suite);
            if (std.mem.startsWith(u8, suite.name, "template-segments-")) select(b, &selections, template_segments_step, suite);
            if (std.mem.startsWith(u8, suite.name, "template-calls-")) select(b, &selections, template_calls_step, suite);
            if (std.mem.startsWith(u8, suite.name, "template-newlines-")) select(b, &selections, template_newlines_step, suite);
            if (std.mem.startsWith(u8, suite.name, "template-members-")) select(b, &selections, template_members_step, suite);
            if (std.mem.startsWith(u8, suite.name, "template-primitives-")) select(b, &selections, template_primitives_step, suite);
            if (std.mem.startsWith(u8, suite.name, "template-delimiters-")) select(b, &selections, template_delimiters_step, suite);
            if (std.mem.startsWith(u8, suite.name, "template-characters-")) select(b, &selections, template_characters_step, suite);
            if (std.mem.startsWith(u8, suite.name, "template-nested-")) select(b, &selections, template_step, suite);
            if (std.mem.startsWith(u8, suite.name, "array-callbacks-")) select(b, &selections, array_callbacks_step, suite);
            if (std.mem.eql(u8, suite.name, "array-callbacks-reduce-observers")) select(b, &selections, reduce_observers_step, suite);
            if (std.mem.startsWith(u8, suite.name, "every-observers-")) select(b, &selections, every_observers_step, suite);
            if (std.mem.startsWith(u8, suite.name, "list-predicate-")) select(b, &selections, predicate_values_step, suite);
            if (std.mem.startsWith(u8, suite.name, "tuple-bindings-")) select(b, &selections, tuple_bindings_step, suite);
            if (std.mem.eql(u8, suite.name, "array-pop-after-removal")) select(b, &selections, array_pop_step, suite);
            if (std.mem.startsWith(u8, suite.name, "nested-collections-")) select(b, &selections, nested_collections_step, suite);
            if (std.mem.startsWith(u8, suite.name, "switch-nested-")) select(b, &selections, nested_step, suite);
            if (std.mem.startsWith(u8, suite.name, "switch-scope-")) select(b, &selections, scope_step, suite);
            if (std.mem.startsWith(u8, suite.name, "switch-scalars-")) select(b, &selections, switch_step, suite);
            if (std.mem.startsWith(u8, suite.name, "return-statement-")) select(b, &selections, return_step, suite);
            if (std.mem.startsWith(u8, suite.name, "object-construction-")) select(b, &selections, object_step, suite);
            if (std.mem.startsWith(u8, suite.name, "array-literal-")) select(b, &selections, array_literal_step, suite);
            if (std.mem.eql(u8, suite.name, "comparison-whitespace")) select(b, &selections, relational_whitespace_step, suite);
            if (std.mem.startsWith(u8, suite.path, "language/expressions/comparison/null_inequality/") or std.mem.eql(u8, suite.path, "language/expressions/comparison/optional/bool") or std.mem.eql(u8, suite.path, "language/expressions/comparison/optional/f64")) select(b, &selections, null_inequality_step, suite);
            if (std.mem.startsWith(u8, suite.path, "built_ins/list/reverse/")) select(b, &selections, list_reverse_step, suite);
            if (std.mem.indexOf(u8, suite.path, "/owned/") != null) select(b, &selections, owned_step, suite);
            if (std.mem.startsWith(u8, suite.path, "standard/url/search_params/")) select(b, &selections, url_search_params_step, suite);
            if (std.mem.startsWith(u8, suite.path, "standard/url/api/")) select(b, &selections, url_api_step, suite);
            if (std.mem.startsWith(u8, suite.path, "standard/querystring/")) select(b, &selections, querystring_step, suite);
            if (std.mem.startsWith(u8, suite.path, "language/expressions/match/modules/")) select(b, &selections, match_modules_step, suite);
            if (std.mem.startsWith(u8, suite.path, "standard/zlib/")) select(b, &selections, zlib_step, suite);
            if (std.mem.startsWith(u8, suite.path, "language/expressions/logical_and/") or std.mem.startsWith(u8, suite.path, "language/expressions/logical_or/")) select(b, &selections, logical_step, suite);
            if (uses_bits or suite.kind == .floating_optional) select(b, &selections, floating_step, suite);
            if (std.mem.startsWith(u8, suite.path, "language/types/number/rounding/")) select(b, &selections, rounding_steps_step, suite);
            if (std.mem.startsWith(u8, suite.path, "language/types/number/power_boundaries/")) select(b, &selections, number_power_step, suite);
            if (std.mem.eql(u8, suite.path, "language/expressions/comparison/f64") or std.mem.eql(u8, suite.path, "language/expressions/comparison/f64_negated") or std.mem.eql(u8, suite.path, "language/types/number/signed_zero/division")) select(b, &selections, number_special_step, suite);
            if (std.mem.eql(u8, suite.path, "language/types/boolean/negation") or std.mem.eql(u8, suite.path, "language/types/null/binding")) select(b, &selections, boolean_null_step, suite);
            if (std.mem.startsWith(u8, suite.path, "language/types/boolean/assignment/")) select(b, &selections, boolean_assignment_step, suite);
            if (suite.shared_abi) select(b, &selections, standard_step, suite);
            if (std.mem.startsWith(u8, suite.path, "built_ins/string/")) select(b, &selections, strings_step, suite);
            if (std.mem.startsWith(u8, suite.path, "built_ins/list/range_extract/")) select(b, &selections, list_range_step, suite);
            if (std.mem.startsWith(u8, suite.path, "built_ins/string/index/")) select(b, &selections, string_index_step, suite);
        }

        for (selections.keys(), selections.values()) |owner, selected| {
            const name = if (owner == group_step) group_names[group_index] else b.fmt("{s}-{s}", .{ group_names[group_index], owner.name });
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

            const compiled_dir = batch_compile.addOutputDirectoryArg(b.fmt("{s}-compiled", .{name}));

            for (selected.items, 0..) |suite, local_idx| {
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
            const manifest_file = manifest_files.add(b.fmt("{s}.json", .{name}), manifest_json.items);

            batch_compile.addArg("--manifest");
            batch_compile.addFileArg(manifest_file);

            const group_mod = b.createModule(.{
                .root_source_file = compiled_dir.path(b, "group_root.zig"),
                .target = target,
                .optimize = optimize,
            });

            var added_support: [kind_count]bool = @splat(false);
            const std_copies = if (group_index == @backingInt(Group.standard)) b.addWriteFiles() else null;

            for (selected.items, 0..) |suite, local_idx| {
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
                    group_mod.addImport(b.fmt("program_{d}", .{local_idx}), program);
                }
            }

            owner.dependOn(consolidate.addTestRun(b, name, optimize, group_mod));
        }
    }

    return step;
}
