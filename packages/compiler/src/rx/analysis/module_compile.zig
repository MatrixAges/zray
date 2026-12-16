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
    nominal_types: @FieldType(frontend.AnalysisResult, "nominal_types"),
    metadata: ?*Metadata,
};

pub const Value = union(enum) { body: Body, diagnostic: target.Diagnostic };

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

    if (options.required_contexts.len > 0) {
        if (orig_void and options.required_contexts.len == 1) {
            flow.unit_input = false;

            try flow.bindings.append(flow.binding_allocator, .{ .name = "$in", .type_id = options.input_type });
            try flow.pushContext(options.required_contexts[0].identity, "$in", 0);
        } else {
            flow.unit_input = orig_void;

            const n_extra: usize = if (orig_void) 0 else 1;
            const total = n_extra + options.required_contexts.len;
            const cap_names = try scope.allocator().alloc([]const u8, total);
            const cap_positions = try scope.allocator().alloc(u32, total);
            const cap_types = try scope.allocator().alloc(zx.ir.TypeId, total);
            var pos: usize = 0;

            if (!orig_void) {
                cap_names[0] = "$in";
                cap_positions[0] = 0;
                cap_types[0] = orig_input;

                try flow.bindings.append(flow.binding_allocator, .{ .name = "$in", .type_id = orig_input });

                pos = 1;
            }

            for (options.required_contexts, 0..) |req, k| {
                const cname = try std.fmt.allocPrint(scope.allocator(), "$__ctx_in_{d}", .{k});
                cap_names[pos] = cname;
                cap_positions[pos] = @intCast(pos);
                cap_types[pos] = req.value_type;

                try flow.bindings.append(flow.binding_allocator, .{ .name = cname, .type_id = req.value_type });
                try flow.pushContext(req.identity, cname, 0);

                pos += 1;
            }

            captures_buf = .{ .names = cap_names, .positions = cap_positions, .types = cap_types };
        }
    } else if (!flow.unit_input) {
        try flow.bindings.append(flow.binding_allocator, .{ .name = "$in", .type_id = options.input_type });
    }

    if (options.default_contexts.len > 0) {
        const alloc_ctx = flow.binding_allocator;
        const steps_base = try flow.compiled.reserveSteps(alloc_ctx, @intCast(options.default_contexts.len));

        std.debug.assert(steps_base == 0);

        for (options.default_contexts, 0..) |dctx, k| {
            const base = options.shared_functions;
            const callee = try @import("project/mixed/state.zig").programView(flow.metadataAllocator(), base.at(@backingInt(dctx.fn_id)), dctx.fn_id, base, flow.types, options.native_modules);
            const arg = try @import("call.zig").unit(flow.metadataAllocator(), flow.owner, flow.types, options.module.node.location);
            const out_name = try std.fmt.allocPrint(alloc_ctx, "$__ctx_def_{d}", .{k});

            const inv: Module.Call = .{
                .function_id = dctx.fn_id,
                .callee = callee,
                .argument = arg,
                .out = out_name,
                .input_omitted = false,
                .store_initializers = options.store_initializers,
            };

            const cid = try flow.appendCall(inv);

            try flow.bindings.append(alloc_ctx, .{ .name = out_name, .type_id = dctx.value_type });
            try flow.pushContext(dctx.identity, out_name, 0);

            flow.compiled.steps.set(steps_base + @as(u32, @intCast(k)), .{
                .kind = .Call,
                .first = cid,
                .count = 0,
                .exhaustive = false,
                .output = .None,
            });
        }

        flow.prepended_steps = @intCast(options.default_contexts.len);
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

    return .{ .body = .{
        .lowered = lowered,
        .nominal_types = options.nominal_types,
        .metadata = if (retain_metadata) try Metadata.capture(&flow) else null,
    } };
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
