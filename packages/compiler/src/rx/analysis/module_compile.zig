const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
const zx = @import("zx");
const Module = @import("module.zig");
const expression = @import("expression.zig");
const target = @import("call/target.zig");
const Lowering = @import("program.zig");

pub const Metadata = struct {
    const Self = @This();
    const ir = zx.ir;

    calls: []Module.Call,
    result: ?ir.Program,
    functions: usize,
    natives: usize,
    initializers: usize,
    /// Detaches the entry observations from the growable project columns before linking.
    fn capture(flow: *@import("flow_compile.zig")) rx.HostError!?*Self {
        const calls = flow.calls.items;

        if (calls.len == 0 and flow.root_return == null) return null;

        const options = flow.inputs;
        const types = (try flow.takeTypeStorage()).view();
        const functions = options.shared_functions.count();

        {
            const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxCaptureMixedObservations", "rx_capture_mixed_observations");
            const lists = functionRows(calls);
            var input: rule.ValueInput = .{ .functions = zx.columns.pointer(@FieldType(rule.ValueInput, "functions"), &lists), .first = 0, .count = calls.len, .shared_functions = functions };
            var buffer: [2048]u8 = undefined;
            var scratch = std.heap.FixedBufferAllocator.init(&buffer);

            while (input.first < input.count) {
                scratch.reset();

                const plan = rule.executeCanonical(scratch.allocator(), input) catch unreachable;

                for (calls[@intCast(input.first)..@intCast(plan.end)]) |*call| detach(call, types, plan.shared);

                input.first = plan.end;
            }
        }

        const retained = try flow.allocator.create(Self);

        retained.* = .{
            .calls = calls,
            .result = if (flow.root_return) |value| value.* else null,
            .functions = functions,
            .natives = options.native_modules.count(),
            .initializers = options.store_initializers.len,
        };

        if (retained.result) |*result| {
            result.types = types;
            result.native_modules = .{};
        }

        return retained;
    }
    pub fn functionRows(calls: []const Module.Call) zx.memory.ListColumn {
        return zx.memory.borrowSliceColumn(&.{ "callee", "functions", "files" }, calls);
    }
    fn detach(call: *Module.Call, types: ir.TypeTable, shared: bool) void {
        if (shared) call.callee.functions = .{};

        call.callee.types = types;
        call.callee.native_modules = .{};
        call.argument.types = types;
        call.argument.native_modules = .{};
        call.store_initializers = &.{};
    }
};

pub const DefaultContextBinding = struct {
    identity: []const u8,
    value_type: zx.ir.TypeId,
    fn_id: zx.ir.FunctionId,
};

pub const Body = struct {
    lowered: Lowering.Result,
    base_types: usize,
    type_suffix: ?zx.ir.TypeTable = null,
    nominal_types: @FieldType(frontend.AnalysisResult, "nominal_types"),
    metadata: ?*Metadata,
};

pub const Value = union(enum) { body: Body, diagnostic: target.Diagnostic };

pub const PctxProvider = struct {
    call_idx: usize,
    identity: []const u8,
    value_type: zx.ir.TypeId,
};

pub const Options = struct {
    entry: bool,
    aliases: frontend.expressions.BindingColumns = .{},
    module: rx.ModuleSource,
    calls: @import("project/prepare.zig").Calls.Slice,
    ids: []const zx.ir.FunctionId,
    arguments: @import("project/prepare.zig").CallInputs.Module,
    plan: @import("project/flow.zig").Plan,
    bindings: Module.Bindings,
    tasks: []const zx.ir.TypeId = &.{},
    types: zx.ir.TypeTable,
    nominal_types: @FieldType(frontend.AnalysisResult, "nominal_types"),
    native_modules: zx.ir.NativeModuleTable = .{},
    shared_functions: zx.ir.FunctionTable,
    verified_functions: zx.ir.FunctionTable = .{},
    store_initializers: []const frontend.project.compiled.StoreInitializer = &.{},
    input_type: zx.ir.TypeId,
    orig_input_type: ?zx.ir.TypeId = null,
    output_type: zx.ir.TypeId,
    fn_contexts: ?*const zx.simd.SimdMap(u32, []const @import("project/mixed/state.zig").ContextReq, zx.simd.U32Context) = null,
    fn_context_meta: ?*const zx.simd.SimdMap(u32, @import("project/mixed/state.zig").ContextMeta, zx.simd.U32Context) = null,
    required_contexts: []const @import("project/mixed/state.zig").ContextReq = &.{},
    default_contexts: []const DefaultContextBinding = &.{},
    pctx_providers: []const PctxProvider = &.{},
    has_context_or_provider: bool = false,
};

pub threadlocal var retain_entry_metadata: bool = true;

pub fn compile(allocator: std.mem.Allocator, scratch: std.mem.Allocator, options: Options) rx.HostError!Value {
    var scope = std.heap.ArenaAllocator.init(scratch);

    defer scope.deinit();

    const retain_metadata = options.entry and retain_entry_metadata;

    var flow = @import("flow_compile.zig"){
        .allocator = allocator,
        .scratch = scratch,
        .binding_allocator = scope.allocator(),
        .type_allocator = if (retain_metadata or frontend.checks_internal_ir) allocator else scope.allocator(),
        .retain_metadata = retain_metadata,
        .owner = options.module.path,
        .aliases = options.aliases,
        .types = options.types,
        .native_modules = options.native_modules,
        .shared_functions = options.shared_functions,
        .verified_functions = options.verified_functions,
        .output_type = options.output_type,
        .inputs = &options,
        .results = options.bindings,
        .tasks = options.tasks,
        .plan = &options.plan,
        .unit_input = options.input_type == @as(zx.ir.TypeId, @fromBackingInt(@intCast(@backingInt(zx.ir.Scalar.void)))),
    };

    const void_type = @as(zx.ir.TypeId, @fromBackingInt(@intCast(@backingInt(zx.ir.Scalar.void))));
    const orig_input = options.orig_input_type orelse options.input_type;
    const orig_void = orig_input == void_type;
    var captures_buf: ?Lowering.CaptureParameters = null;

    if (options.required_contexts.len > 0 or options.default_contexts.len > 0) {
        const flow_compile = @import("flow_compile.zig");
        const PlanIn = @FieldType(flow_compile.wrap_arg_rule.ValueInput, "PlanEntry");
        const ReqSpec = std.meta.Elem(@FieldType(PlanIn, "required_contexts"));
        const DefSpec = std.meta.Elem(@FieldType(PlanIn, "default_contexts"));
        const reqs = try scope.allocator().alloc(ReqSpec, options.required_contexts.len);
        const defs = try scope.allocator().alloc(DefSpec, options.default_contexts.len);

        for (options.required_contexts, reqs) |r, *dst| dst.* = .{ .identity = r.identity, .value_type = @backingInt(r.value_type) };
        for (options.default_contexts, defs) |d, *dst| dst.* = .{ .identity = d.identity, .value_type = @backingInt(d.value_type), .fn_id = @backingInt(d.fn_id) };

        const plan = (try flow_compile.execWrapArgOp(scope.allocator(), "PlanEntry", .{
            .input_type = @backingInt(options.input_type),
            .orig_input_type = @backingInt(orig_input),
            .orig_void = orig_void,
            .unit_input = flow.unit_input,
            .required_contexts = reqs,
            .default_contexts = defs,
        })).PlanEntry;

        flow.unit_input = plan.unit_input;

        if (plan.captures) |cap| {
            captures_buf = .{
                .names = cap.names,
                .positions = cap.positions,
                .types = std.mem.bytesAsSlice(zx.ir.TypeId, std.mem.sliceAsBytes(cap.types)),
            };
        }

        for (plan.bindings) |b| try flow.bindings.append(flow.binding_allocator, .{ .name = b.name, .type_id = @fromBackingInt(b.type_id) });
        for (plan.contexts) |c| try flow.pushContext(c.identity, c.name, 0);

        if (plan.default_calls.len > 0) {
            const alloc_ctx = flow.binding_allocator;
            const steps_base = try flow.compiled.reserveSteps(alloc_ctx, @intCast(plan.default_calls.len));

            std.debug.assert(steps_base == 0);

            for (plan.default_calls, 0..) |dc, k| {
                const fn_id: zx.ir.FunctionId = @fromBackingInt(dc.fn_id);
                const base = options.shared_functions;
                const callee = try @import("project/mixed/state.zig").programView(flow.metadataAllocator(), base.at(dc.fn_id), fn_id, base, flow.types, options.native_modules);

                if (callee.mut_mask != 0) {
                    return invalid(allocator, options, .{
                        .code = .contract,
                        .span = .{ .start = options.module.node.location.offset, .end = options.module.node.location.offset },
                        .message = try target.mutMessage(allocator, dc.out_name),
                    });
                }

                const arg = try @import("call.zig").unit(flow.metadataAllocator(), flow.owner, flow.types, options.module.node.location);

                const cid = try flow.appendCall(.{
                    .function_id = fn_id,
                    .callee = callee,
                    .argument = arg,
                    .out = dc.out_name,
                    .input_omitted = false,
                    .store_initializers = options.store_initializers,
                });

                flow.compiled.steps.set(steps_base + @as(u32, @intCast(k)), .{
                    .kind = .Call,
                    .first = cid,
                    .count = 0,
                    .exhaustive = false,
                    .output = .None,
                    .skipped = false,
                });
            }

            flow.prepended_steps = plan.prepended_steps;
        }
    } else if (!flow.unit_input) {
        try flow.bindings.append(flow.binding_allocator, .{ .name = "$in", .type_id = options.input_type });
    }

    _ = flow.root(options.plan.root) catch |err| {
        if (err == error.OutOfMemory or err == error.InternalOverflow) return @errorCast(err);

        return diagnostic(allocator, options.module.path, flow.issue.?);
    };

    const types = flow.types;
    const calls = flow.calls;
    const native_modules = options.native_modules;

    for (calls.items) |*call| {
        call.callee.types = types;
        call.argument.types = types;
        call.argument.native_modules = native_modules;

        if (frontend.checks_internal_ir) if (try frontend.validateIrExtending(allocator, call.callee, options.verified_functions)) |issue| return invalid(allocator, options, issue);
    }

    var lowered = Lowering.lower(allocator, .{
        .owner = options.module.path,
        .types = types,
        .input_type = options.input_type,
        .output_type = options.output_type,
        .captures = captures_buf,
        .calls = calls.items,
        .native_modules = native_modules,
        .shared_functions = options.shared_functions,
        .store_initializers = options.store_initializers,
        .flow = &flow.compiled,
        .retain_metadata = flow.retain_metadata,
        .split_functions = !frontend.checks_internal_ir,
    }) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        if (err == error.UnreachableFlow or err == error.IncompleteFlow) return invalid(allocator, options, .{ .code = .return_path, .span = .{ .start = 0, .end = 0 }, .message = if (err == error.UnreachableFlow) "steps after a terminating Return or Switch are unreachable" else "every RX path must return Output" });

        return invalid(allocator, options, .{ .code = .contract, .span = .{ .start = 0, .end = 0 }, .message = "RX expression environment cannot be linked to the module program" });
    };

    const program = &lowered.program;
    var reporter: zx.Reporter = .{};

    program.output_ownership = frontend.analyzeOwnershipWithSuffix(allocator, program.*, lowered.function_suffix, &reporter) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;

        return invalid(allocator, options, reporter.diagnostic.?);
    };

    if (frontend.checks_internal_ir) if (try frontend.validateIrExtending(allocator, program.*, options.verified_functions)) |issue| return invalid(allocator, options, issue);

    var type_suffix: ?zx.ir.TypeTable = null;

    if (!retain_metadata and !frontend.checks_internal_ir) {
        type_suffix = if (flow.types.count() != options.types.count()) try extractTypeSuffix(allocator, options.types, flow.types) else .{};
        program.types = .{};
    }

    return .{ .body = .{
        .lowered = lowered,
        .base_types = options.types.count(),
        .type_suffix = type_suffix,
        .nominal_types = if (type_suffix != null) .{} else options.nominal_types,
        .metadata = if (retain_metadata) try Metadata.capture(&flow) else null,
    } };
}

fn extractTypeSuffix(allocator: std.mem.Allocator, base: zx.ir.TypeTable, full: zx.ir.TypeTable) std.mem.Allocator.Error!zx.ir.TypeTable {
    const base_rows = base.count();
    const base_children: u32 = @intCast(base.children.len);
    const base_fields: u32 = @intCast(base.field_types.len);
    const base_names: u32 = @intCast(base.names.len);
    const kinds = try allocator.dupe(u8, full.kinds[base_rows..]);
    const first = try allocator.alloc(u32, kinds.len);

    for (kinds, full.first[base_rows..], full.second[base_rows..], first) |code, raw_first, count, *dst| {
        const kind: zx.ir.TypeTable.Rows.Kind = @fromBackingInt(@intCast(code));

        dst.* = switch (kind) {
            .object, .tagged_union => if (count == 0) 0 else raw_first - base_fields,
            .tuple => if (count == 0) 0 else raw_first - base_children,
            .error_set, .enumeration => if (count == 0) 0 else raw_first - base_names,
            else => raw_first,
        };
    }

    return .{
        .kinds = kinds, .first = first, .second = try allocator.dupe(u32, full.second[base_rows..]),
        .labels = try dupeNonEmpty(allocator, full.labels[base_rows..]),
        .children = try allocator.dupe(u32, full.children[base_children..]),
        .field_types = try allocator.dupe(u32, full.field_types[base_fields..]),
        .field_names = try dupeNonEmpty(allocator, full.field_names[base_fields..]),
        .names = try dupeNonEmpty(allocator, full.names[base_names..]),
    };
}

fn dupeNonEmpty(allocator: std.mem.Allocator, strings: []const []const u8) std.mem.Allocator.Error![]const []const u8 {
    const result = try allocator.alloc([]const u8, strings.len);

    for (strings, result) |s, *dst| dst.* = if (s.len == 0) "" else try allocator.dupe(u8, s);

    return result;
}

fn diagnostic(allocator: std.mem.Allocator, owner: []const u8, issue: expression.Diagnostic) std.mem.Allocator.Error!Value {
    const failed = try target.failure(allocator, .{ .path = owner, .location = issue.location, .code = @tagName(issue.issue.code), .message = issue.issue.message });

    return .{ .diagnostic = failed.diagnostic };
}

fn invalid(allocator: std.mem.Allocator, options: Options, issue: zx.Diagnostic) std.mem.Allocator.Error!Value {
    const location = @import("module.zig").SourceMap.locateSource(options.module, issue.span.start);
    const failed = try target.failure(allocator, .{ .path = options.module.path, .location = location, .code = @tagName(issue.code), .message = issue.message });

    return .{ .diagnostic = failed.diagnostic };
}
