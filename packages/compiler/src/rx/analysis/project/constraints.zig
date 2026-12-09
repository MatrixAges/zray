const std = @import("std");
const frontend = @import("frontend");
const rx = @import("rx");
const zx = @import("zx");
const Expr = @import("../expression.zig");
const Flow = @import("flow.zig");
const SourceMap = @import("../module.zig").SourceMap;
const Prepared = @import("prepare.zig");
const Inputs = @import("prepare.zig").CallInputs;
const names = @import("../call.zig").result_name;
const Contracts = @import("contracts.zig");
const Signatures = @import("signatures.zig");

pub const Solver = struct {
    const Derivation = @import("../project.zig").Derivation;
    const Error = zx.Error;
    pub const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxExecuteInference", "rx_execute_inference");
    pub const RuleInput = rule.ValueInput;
    pub const InferInput = zx.facade.DerefOne(@FieldType(RuleInput, "Infer"));
    pub const SignaturesInput = zx.facade.DerefOne(@FieldType(RuleInput, "Signatures"));
    pub const GraphStateType = zx.facade.DerefOne(@FieldType(SignaturesInput, "graph"));
    pub const BaseIndexType = zx.facade.DerefOptional(@FieldType(GraphStateType, "base_index"));

    pub fn empty(comptime T: type) T {
        var out: T = undefined;

        inline for (@typeInfo(T).@"struct".field_names) |name| {
            if (@typeInfo(@FieldType(T, name)) == .optional) @field(out, name) = null;
        }

        return out;
    }

    pub fn callBorrowed(allocator: std.mem.Allocator, request: *const RuleInput) Error!rule.ValueOutput {
        return rule.executeCanonical(allocator, request.*) catch |err| switch (@as(anyerror, err)) {
            error.Overflow, error.IntegerOverflow => error.OutOfMemory,
            else => frontend.project.executionError(err),
        };
    }
    pub fn run(derivation: *Derivation, backing: std.mem.Allocator) Error!void {
        var arena = std.heap.ArenaAllocator.init(backing);

        defer arena.deinit();

        const source_map = SourceMap.init(backing, derivation.sources) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;

            return derivation.fail(.{
                .path = derivation.entry,
                .location = if (derivation.entry_index) |row| derivation.sources[row].node.location else .{ .offset = 0, .line = 1, .column = 1 },
                .code = "unsupported",
                .message = "RX source positions exceed the supported address range",
            });
        };

        defer source_map.deinit(backing);

        var reporter: zx.Reporter = .{};

        runImpl(derivation, &arena, backing, source_map, &reporter) catch |err| {
            if (reporter.diagnostic != null) {
                const value = @import("../project.zig").report(derivation.allocator, source_map, reporter, err) catch return error.OutOfMemory;

                derivation.issue.* = value.diagnostic;

                return error.InvalidSource;
            }

            return err;
        };
    }
    fn runImpl(
        derivation: *Derivation,
        arena: *std.heap.ArenaAllocator,
        backing: std.mem.Allocator,
        source_map: SourceMap,
        reporter: *zx.Reporter,
    ) Error!void {
        const temp = arena.allocator();
        const loaded = &derivation.prepared.?;
        const res_alloc = derivation.allocator;

        if (loaded.project.context.types.count() != 0 and !frontend.validateTypes(loaded.project.context.types)) {
            return reporter.fail(.contract, .{ .start = 0, .end = 0 }, "invalid inference type table");
        }

        var types: frontend.types = .{
            .allocator = res_alloc,
            .scratch = backing,
            .reporter = reporter,
            .declarations = &.{},
            .index_allocator = backing,
        };

        types.items = try frontend.type_table.storage(res_alloc, loaded.project.context.types);

        try types.initialize();

        const declared = try Contracts.resolve(temp, &types, reporter, res_alloc, loaded.modules, source_map);
        const port_locations = zx.memory.borrowNestedColumn(usize, &.{ "source", "node", "location", "offset" }, loaded.modules);
        const PortsReqType = @FieldType(InferInput, "ports_request");
        const OriginsType = @FieldType(PortsReqType, "origins");
        const base_view = types.items.view();
        const TableType = @FieldType(@FieldType(InferInput, "tables"), "base");
        const base_table = @TypeOf(base_view).borrow(TableType, base_view);
        const BaseIndex = types.construction_index.view(BaseIndexType);
        const ScalarsType = @FieldType(InferInput, "scalars");
        const ModuleInputType = std.meta.Elem(@FieldType(InferInput, "modules"));
        const modules_in = try temp.alloc(ModuleInputType, loaded.modules.len);
        const empty_labels = try Flow.declareLabels(temp, &.{});

        for (loaded.modules, modules_in, 0..) |*mod, *dst, row| {
            dst.* = try packModule(temp, backing, mod, derivation.inputs.module(row), source_map.base(row), empty_labels, ModuleInputType);
        }

        const infer_req: InferInput = .{
            .tables = .{ .base = base_table, .delta = emptyStruct(TableType) },
            .base_index = BaseIndex,
            .scalars = @as(ScalarsType, .{
                .void_type = @backingInt(frontend.types.scalarId(.void)),
                .bool_type = @backingInt(frontend.types.scalarId(.bool)),
                .string_type = @backingInt(frontend.types.scalarId(.string)),
                .u64_type = @backingInt(frontend.types.scalarId(.u64)),
            }),
            .void_type = @backingInt(frontend.types.scalarId(.void)),
            .ports_request = .{
                .owners = declared.owners,
                .types = @ptrCast(declared.types),
                .modules = loaded.modules.len,
                .origins = .{
                    .ends = source_map.ends,
                    .locations = zx.columns.pointer(@FieldType(OriginsType, "locations"), &port_locations),
                },
            },
            .shortcuts = zx.columns.pointer(@FieldType(InferInput, "shortcuts"), &derivation.shortcuts),
            .modules = modules_in,
        };

        const infer_out = switch (try callBorrowed(temp, &.{ .Infer = zx.facade.ref(@FieldType(RuleInput, "Infer"), &infer_req) })) {
            .Infer => |value| value,
            else => unreachable,
        };

        if (infer_out.reject) |rej| {
            if (rej.type_construction) return frontend.reportTypeConstruction(&types, .{ .start = 0, .end = 0 }, rej.code, try res_alloc.dupe(u8, rej.message));

            const code = std.meta.stringToEnum(@FieldType(zx.Diagnostic, "code"), rej.code) orelse .type_mismatch;

            return reporter.fail(code, .{ .start = @intCast(rej.start), .end = @intCast(rej.end) }, try res_alloc.dupe(u8, rej.message));
        }

        for (loaded.modules, infer_out.case_truths) |*mod, truths| {
            var pos: usize = 0;

            for (mod.plan.selections) |*sel| {
                for (sel.cases) |*c| {
                    c.truth = truths[pos];
                    pos += 1;
                }
            }
        }

        if (infer_out.publication) |plan| {
            var writer: frontend.type_publication_view = undefined;

            writer.init(.{ .allocator = res_alloc, .payload = res_alloc, .types = &types.items, .origins = null, .text_mode = .Own });

            try writer.commit(plan);
        }

        if (infer_out.base_index) |base_index| {
            const index_allocator = types.index_allocator orelse types.allocator;
            const refreshed: ?@TypeOf(base_index) = base_index;

            try types.construction_index.apply(index_allocator, refreshed, &[_]struct { hash: u64, slot: u64 }{});
        }

        const sig_base_view = types.items.view();
        const sig_base_index = types.construction_index.view(BaseIndexType);
        const SigTableType = @FieldType(@FieldType(GraphStateType, "tables"), "base");

        const sig_input: SignaturesInput = .{
            .graph = .{
                .nodes = infer_out.nodes,
                .tables = .{ .base = @TypeOf(sig_base_view).borrow(SigTableType, sig_base_view), .delta = emptyStruct(SigTableType) },
                .known = emptyStruct(@FieldType(GraphStateType, "known")),
                .assignment_keys = &.{},
                .assignment_buckets = &.{},
                .base_index = sig_base_index,
            },
            .columns = .{ .ports = infer_out.ports },
        };

        const sig_out = switch (try callBorrowed(temp, &.{ .Signatures = zx.facade.ref(@FieldType(RuleInput, "Signatures"), &sig_input) })) {
            .Signatures => |value| value,
            else => unreachable,
        };

        if (sig_out.reject) |rej| {
            const sp = infer_out.node_spans[rej.node];

            if (rej.type_error) return frontend.reportTypeConstruction(&types, .{ .start = 0, .end = 0 }, rej.code, try res_alloc.dupe(u8, rej.message));

            const code = std.meta.stringToEnum(@FieldType(zx.Diagnostic, "code"), rej.code) orelse unreachable;

            return reporter.fail(code, .{ .start = @intCast(sp.start), .end = @intCast(sp.end) }, try res_alloc.dupe(u8, rej.message));
        }

        if (sig_out.publication) |plan| {
            var writer: frontend.type_publication_view = undefined;

            writer.init(.{ .allocator = res_alloc, .payload = res_alloc, .types = &types.items, .origins = null, .text_mode = .Own });

            try writer.commit(plan);
        }

        const sig_table = sig_out.table.?;
        const owned_names = try res_alloc.alloc([]const u8, infer_out.binding_names.len);

        for (infer_out.binding_names, owned_names) |name, *slot| slot.* = try res_alloc.dupe(u8, name);

        derivation.frame.resolved = .{
            .inputs = try res_alloc.dupe(u32, sig_table.inputs),
            .outputs = try res_alloc.dupe(u32, sig_table.outputs),
            .binding_ends = try res_alloc.dupe(u64, infer_out.ports.binding_ends),
            .task_ends = try res_alloc.dupe(u64, infer_out.ports.task_ends),
            .names = owned_names,
            .binding_types = try res_alloc.dupe(u32, sig_table.bindings),
            .task_types = try res_alloc.dupe(u32, sig_table.tasks),
        };

        derivation.frame.types = types.items.view();
    }

    fn emptyStruct(comptime T: type) T {
        var out: T = undefined;

        inline for (@typeInfo(T).@"struct".field_names) |name| {
            const F = @FieldType(T, name);

            if (@typeInfo(F) == .pointer) {
                @field(out, name) = &.{};
            } else if (@typeInfo(F) == .int) {
                @field(out, name) = 0;
            } else if (@typeInfo(F) == .optional) {
                @field(out, name) = null;
            }
        }

        return out;
    }
    fn packModule(
        temp: std.mem.Allocator,
        backing: std.mem.Allocator,
        mod: *const Prepared.Module,
        arguments: Inputs.Module,
        span_offset: u64,
        empty_labels: @FieldType(Flow.Opened, "labels"),
        comptime ModuleInputType: type,
    ) Error!ModuleInputType {
        const ParsedAttrType = std.meta.Elem(@FieldType(ModuleInputType, "attrs"));
        const GroupType = std.meta.Elem(@FieldType(ModuleInputType, "groups"));
        const SelectionType = std.meta.Elem(@FieldType(ModuleInputType, "selections"));
        const CaseType = std.meta.Elem(@FieldType(ModuleInputType, "cases"));
        const CallType = std.meta.Elem(@FieldType(ModuleInputType, "calls"));
        const TaskType = std.meta.Elem(@FieldType(ModuleInputType, "tasks"));
        var attrs: std.ArrayList(ParsedAttrType) = .empty;
        const plan = &mod.plan;
        const owner = mod.source.path;
        const return_attrs = try temp.alloc(u64, plan.results.len);

        for (plan.results, return_attrs) |attr, *slot| {
            slot.* = try pushParsedAttr(temp, backing, ParsedAttrType, &attrs, owner, attr, null);
        }

        const groups = try temp.alloc(GroupType, plan.groups.len);

        for (plan.groups, groups) |g, *slot| {
            slot.* = .{ .first = g.first, .count = g.count };
        }

        var total_cases: usize = 0;

        for (plan.selections) |sel| total_cases += sel.cases.len;

        const selections = try temp.alloc(SelectionType, plan.selections.len);
        const cases = try temp.alloc(CaseType, total_cases);
        var case_pos: usize = 0;

        for (plan.selections, selections) |sel, *sel_slot| {
            const kinds = try temp.alloc(u8, sel.cases.len);
            const first = case_pos;

            for (sel.cases, kinds) |c, *kind_slot| {
                kind_slot.* = @backingInt(c.label.kind);

                const attr_idx: ?u64 = if (c.label.attribute()) |attr|
                    try pushParsedAttr(temp, backing, ParsedAttrType, &attrs, owner, attr, null)
                else
                    null;

                cases[case_pos] = .{ .attr = attr_idx, .body_first = c.body.first, .body_count = c.body.count };
                case_pos += 1;
            }

            sel_slot.* = .{
                .subject_attr = try pushParsedAttr(temp, backing, ParsedAttrType, &attrs, owner, sel.subject.*, null),
                .case_first = first,
                .case_count = @intCast(sel.cases.len),
                .label_kinds = kinds,
            };
        }

        const calls = try temp.alloc(CallType, mod.calls.len);

        for (0..mod.calls.len) |row| {
            const inv = mod.calls.get(row);
            const offset = if (inv.input) |val| val.value_location.offset else inv.node.location.offset;

            const input_attr: ?u64 = if (inv.input) |val|
                try pushParsedAttr(temp, backing, ParsedAttrType, &attrs, owner, val.*, Inputs.input(arguments, row))
            else
                null;

            const getter_names = try temp.alloc([]const u8, inv.getters.len);
            const getter_types = try temp.alloc(u32, inv.getters.len);

            for (inv.getters, getter_names, getter_types) |g, *gn, *gt| {
                gn.* = g.name;
                gt.* = @backingInt(g.type_id);
            }

            const res_name = names.resolveCall(inv.name_source.*);
            const r_start = span_offset + res_name.attribute.value_location.offset;

            calls[row] = .{
                .input_attr = input_attr,
                .span_start = span_offset + offset,
                .callee_module = switch (inv.callee) {
                    .module => |m| m,
                    .signature => null,
                },
                .sig_input = switch (inv.callee) {
                    .module => 0,
                    .signature => |s| @backingInt(s.input_type),
                },
                .sig_output = switch (inv.callee) {
                    .module => 0,
                    .signature => |s| @backingInt(s.output_type),
                },
                .getters = .{ .names = getter_names, .types = getter_types },
                .result_name = res_name.name,
                .result_span = .{ .start = r_start, .end = r_start + res_name.attribute.value.len },
            };
        }

        const task_has_output = try temp.alloc(bool, plan.tasks.len);
        const tasks = try temp.alloc(TaskType, plan.tasks.len);

        for (plan.tasks, task_has_output, tasks) |task, *has_out, *t_slot| {
            has_out.* = task.output != null;

            const out_attr: ?u64 = if (task.output) |attr|
                try pushParsedAttr(temp, backing, ParsedAttrType, &attrs, owner, attr.*, null)
            else
                null;

            const res_name = names.resolve(task.node.*);
            const r_start = span_offset + res_name.attribute.value_location.offset;

            t_slot.* = .{
                .output_attr = out_attr,
                .span_start = span_offset + task.node.location.offset,
                .task_id = task.id orelse 0,
                .has_id = task.id != null,
                .body_first = task.body.first,
                .body_count = task.body.count,
                .result_name = res_name.name,
                .result_span = .{ .start = r_start, .end = r_start + res_name.attribute.value.len },
            };
        }

        var opened = Flow.begin(plan.root, 0);
        opened.labels = empty_labels;
        var shortcut_target: u64 = 0;
        var shortcut_name: []const u8 = "";
        var shortcut_span: @FieldType(ModuleInputType, "shortcut_span") = .{ .start = 0, .end = 0 };

        if (mod.deferred_shortcut) {
            const sc = mod.calls.get(Flow.Shorthand.call_index);
            const r = names.resolveCall(sc.name_source.*);
            const rs = span_offset + r.attribute.value_location.offset;
            shortcut_target = sc.callee.module;
            shortcut_name = r.name;
            shortcut_span = .{ .start = rs, .end = rs + r.attribute.value.len };
        }

        return .{
            .plan = .{ .kinds = plan.kinds, .items = plan.items },
            .opened = opened,
            .task_has_output = task_has_output,
            .case_count = total_cases,
            .span_offset = span_offset,
            .aliases = .{ .names = mod.value_imports.names, .ids = @ptrCast(mod.value_imports.types) },
            .attrs = try attrs.toOwnedSlice(temp),
            .return_attrs = return_attrs,
            .groups = groups,
            .selections = selections,
            .cases = cases,
            .calls = calls,
            .tasks = tasks,
            .deferred_shortcut = mod.deferred_shortcut,
            .shortcut_target = shortcut_target,
            .shortcut_name = shortcut_name,
            .shortcut_span = shortcut_span,
        };
    }
    fn cloneTree(allocator: std.mem.Allocator, comptime T: type, src: T) std.mem.Allocator.Error!T {
        var out: T = undefined;

        inline for (@typeInfo(T).@"struct".field_names) |name| {
            const val = @field(src, name);

            @field(out, name) = if (@typeInfo(@TypeOf(val)) == .pointer)
                if (val.len == 0) &.{} else try allocator.dupe(std.meta.Elem(@TypeOf(val)), val)
            else
                val;
        }

        return out;
    }
    fn pushParsedAttr(
        temp: std.mem.Allocator,
        backing: std.mem.Allocator,
        comptime ParsedAttrType: type,
        attrs: *std.ArrayList(ParsedAttrType),
        owner: []const u8,
        attr: rx.ast.Attribute,
        cached: ?*const frontend.ExpressionInput.Result,
    ) std.mem.Allocator.Error!u64 {
        const TreeOptType = @FieldType(ParsedAttrType, "tree");
        const TreeType = zx.facade.DerefOptional(TreeOptType);
        const KindType = @FieldType(ParsedAttrType, "kind");

        var owned_opt: ?frontend.ExpressionInput.Result = if (cached == null)
            try Expr.Attribute.parseBorrowed(backing, attr, owner)
        else
            null;

        defer if (owned_opt) |*o| o.deinit();

        const parsed: *const frontend.ExpressionInput.Result = if (cached) |p| p else &owned_opt.?;
        const raw_val: ?[]const u8 = attr.raw_value;
        const decoded_val: []const u8 = if (raw_val != null) attr.value else "";

        const packed_attr: ParsedAttrType = if (parsed.diagnostic()) |issue| .{
            .kind = @as(KindType, .Diagnostic),
            .raw_value = raw_val,
            .decoded_value = decoded_val,
            .value_offset = attr.value_location.offset,
            .is_expression = attr.kind == .expression,
            .diag_code = @tagName(issue.code),
            .diag_message = try temp.dupe(u8, issue.message),
            .span_start = issue.span.start,
            .span_end = issue.span.end,
            .source = "",
            .root = 0,
            .tree = null,
        } else switch (parsed.*) {
            .native => |result| .{
                .kind = @as(KindType, .String),
                .raw_value = raw_val,
                .decoded_value = decoded_val,
                .value_offset = attr.value_location.offset,
                .is_expression = attr.kind == .expression,
                .diag_code = null,
                .diag_message = null,
                .span_start = result.value.parsed.expression.span.start,
                .span_end = result.value.parsed.expression.span.end,
                .source = "",
                .root = 0,
                .tree = null,
            },
            .indexed => |result| block: {
                const raw_view: TreeType = if (@hasField(@TypeOf(result.output), "tree"))
                    zx.columns.view(TreeType, result.output.tree)

                else if (@hasField(@TypeOf(result.output), "expressions"))
                    zx.columns.view(TreeType, result.output.expressions)
                else
                    zx.columns.view(TreeType, result.output);

                const tree_view: TreeType = if (cached == null)
                    try cloneTree(temp, TreeType, raw_view)
                else
                    raw_view;

                break :block .{
                    .kind = @as(KindType, .Indexed),
                    .raw_value = raw_val,
                    .decoded_value = decoded_val,
                    .value_offset = attr.value_location.offset,
                    .is_expression = attr.kind == .expression,
                    .diag_code = null,
                    .diag_message = null,
                    .span_start = 0,
                    .span_end = 0,
                    .source = result.source,
                    .root = result.output.result,
                    .tree = tree_view,
                };
            },
        };

        const idx: u64 = attrs.items.len;

        try attrs.append(temp, packed_attr);

        return idx;
    }
};
