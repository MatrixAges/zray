const std = @import("std");
const builtin = @import("builtin");
const frontend = @import("frontend");
const rx = @import("rx");
const zx = @import("zx");
const Flow = @import("flow.zig");
const SourceMap = @import("../module.zig").SourceMap;
const Prepared = @import("prepare.zig");

pub const Solver = struct {
    const Derivation = @import("../project.zig").Derivation;
    const Error = zx.Error || error{InternalOverflow};
    pub const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxExecuteInference", "rx_execute_inference");
    pub const RuleInput = rule.ValueInput;
    pub const InferInput = zx.facade.DerefOne(@FieldType(RuleInput, "Infer"));
    pub const BaseIndexType = zx.facade.DerefOptional(@FieldType(InferInput, "base_index"));

    pub fn callBorrowed(allocator: std.mem.Allocator, request: *const RuleInput) Error!rule.ValueOutput {
        return rule.executeCanonical(allocator, request.*) catch |err| switch (@as(anyerror, err)) {
            error.Overflow, error.IntegerOverflow, error.TableFull => error.InternalOverflow,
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
            if (err == error.InternalOverflow) return error.InternalOverflow;

            if (reporter.diagnostic != null) {
                const value = @import("../project.zig").report(derivation.allocator, source_map, reporter, @errorCast(err)) catch return error.OutOfMemory;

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

        defer types.construction_index.deinit(backing);

        types.items = try frontend.type_table.storage(res_alloc, loaded.project.context.types);

        try types.initialize();

        const contracts_rule = zx.facade.Operation(@import("generated_rx_analysis_facade"), "RxResolveContracts", "rx_resolve_contracts");
        const ContractsReq = contracts_rule.ValueInput;
        comptime _ = zx.memory.borrowNamedRows("type_id", @as([]const zx.ir.Export, &.{}));
        const module_children = zx.memory.borrowSliceColumn(&.{ "source", "node", "children" }, loaded.modules);
        const module_imports = zx.memory.borrowReadColumn([]const zx.ir.Export, "type_imports", loaded.modules);

        const contracts_req: ContractsReq = .{
            .children = zx.columns.pointer(@FieldType(ContractsReq, "children"), &module_children),
            .layout = comptime rx.astLayout(@FieldType(ContractsReq, "layout")),
            .base = @TypeOf(types.items.view()).borrow(@FieldType(ContractsReq, "base"), types.items.view()),
            .resolved = types.resolved.view(@FieldType(ContractsReq, "resolved")),
            .imports = zx.columns.pointer(@FieldType(ContractsReq, "imports"), &module_imports),
            .name_offset = @offsetOf(zx.ir.Export, "name"),
            .id_offset = @offsetOf(zx.ir.Export, "type_id"),
            .stride = @sizeOf(zx.ir.Export),
        };

        const declared = contracts_rule.executeCanonical(temp, contracts_req) catch |err| switch (@as(anyerror, err)) {
            error.Overflow, error.IntegerOverflow, error.TableFull => return error.InternalOverflow,
            else => return frontend.project.executionError(err),
        };

        if (declared.diagnostic) |issue| {
            const attr = Flow.borrow(rx.ast.Attribute, issue.origin.attribute);

            const loc = if (issue.relative) |rel|
                rx.attributeLocation(attr.*, @intCast(rel)) orelse attr.value_location
            else
                Flow.borrow(rx.ast.Location, issue.origin.location).*;

            const start = source_map.base(@intCast(issue.owner)) + loc.offset;
            const code = std.meta.stringToEnum(@FieldType(zx.Diagnostic, "code"), issue.code) orelse .syntax;

            return reporter.fail(code, .{ .start = start, .end = start }, try res_alloc.dupe(u8, issue.message));
        }

        try commitPublication(res_alloc, &types.items, declared.publication);

        const port_locations = zx.memory.borrowNestedColumn(usize, &.{ "source", "node", "location", "offset" }, loaded.modules);
        const BaseTable = @FieldType(@FieldType(InferInput, "tables"), "base");
        const ModuleInputType = std.meta.Elem(@FieldType(InferInput, "modules"));
        const modules_in = try temp.alloc(ModuleInputType, loaded.modules.len);

        for (loaded.modules, modules_in, 0..) |*mod, *dst, row| {
            dst.* = try packModule(temp, mod, source_map.base(row), ModuleInputType);
        }

        const infer_req: InferInput = .{
            .tables = .{ .base = @TypeOf(types.items.view()).borrow(BaseTable, types.items.view()), .delta = emptyStruct(BaseTable) },
            .base_index = types.construction_index.view(BaseIndexType),
            .scalars = .{
                .void_type = @backingInt(frontend.types.scalarId(.void)),
                .bool_type = @backingInt(frontend.types.scalarId(.bool)),
                .string_type = @backingInt(frontend.types.scalarId(.string)),
                .u64_type = @backingInt(frontend.types.scalarId(.u64)),
            },
            .void_type = @backingInt(frontend.types.scalarId(.void)),
            .ports_request = .{
                .owners = declared.owners,
                .types = declared.types,
                .modules = loaded.modules.len,
                .origins = .{
                    .ends = source_map.ends,
                    .locations = zx.columns.pointer(@FieldType(@FieldType(@FieldType(InferInput, "ports_request"), "origins"), "locations"), &port_locations),
                },
            },
            .shortcuts = zx.columns.pointer(@FieldType(InferInput, "shortcuts"), &derivation.shortcuts),
            .ast_layout = comptime rx.astLayout(@FieldType(InferInput, "ast_layout")),
            .little_endian = comptime builtin.cpu.arch.endian() == .little,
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

        try commitPublication(res_alloc, &types.items, infer_out.publication);

        if (infer_out.base_index) |base_index| {
            const index_allocator = types.index_allocator orelse types.allocator;
            const refreshed: ?@TypeOf(base_index) = base_index;

            try types.construction_index.apply(index_allocator, refreshed, &[_]struct { hash: u64, slot: u64 }{});
        }

        const sig_table = infer_out.signatures.?;
        const owned_names = try res_alloc.alloc([]const u8, infer_out.binding_names.len);

        for (infer_out.binding_names, owned_names) |name, *slot| slot.* = try res_alloc.dupe(u8, name);

        derivation.frame.resolved = .{
            .inputs = try res_alloc.dupe(u32, sig_table.inputs),
            .outputs = try res_alloc.dupe(u32, sig_table.outputs),
            .binding_ends = try res_alloc.dupe(u64, infer_out.binding_ends),
            .task_ends = try res_alloc.dupe(u64, infer_out.task_ends),
            .names = owned_names,
            .binding_types = try res_alloc.dupe(u32, sig_table.bindings),
            .task_types = try res_alloc.dupe(u32, sig_table.tasks),
        };

        derivation.frame.types = types.items.view();
    }
    fn commitPublication(allocator: std.mem.Allocator, table: *zx.ir.TypeStorage, publication: anytype) std.mem.Allocator.Error!void {
        const plan = publication orelse return;
        var writer: frontend.type_publication_view = undefined;

        writer.init(.{ .allocator = allocator, .payload = allocator, .types = table, .origins = null, .text_mode = .Own });

        try writer.commit(plan);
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
        mod: *const Prepared.Module,
        span_offset: u64,
        comptime ModuleInputType: type,
    ) Error!ModuleInputType {
        comptime std.debug.assert(@offsetOf(rx.ast.Location, "offset") == 0);

        const RawAttrType = std.meta.Elem(@FieldType(ModuleInputType, "raw_attrs"));
        var raw_attrs: std.ArrayList(RawAttrType) = .empty;
        const plan = &mod.plan;
        const return_attrs = try temp.alloc(u64, plan.results.len);

        for (plan.results, return_attrs) |attr, *slot| {
            slot.* = try pushAttr(temp, RawAttrType, &raw_attrs, attr);
        }

        const groups = try temp.alloc(std.meta.Elem(@FieldType(ModuleInputType, "groups")), plan.groups.len);

        for (plan.groups, groups) |g, *slot| slot.* = .{ .first = g.first, .count = g.count };

        var total_cases: usize = 0;

        for (plan.selections) |sel| total_cases += sel.cases.len;

        const selections = try temp.alloc(std.meta.Elem(@FieldType(ModuleInputType, "selections")), plan.selections.len);
        const cases = try temp.alloc(std.meta.Elem(@FieldType(ModuleInputType, "cases")), total_cases);
        var case_pos: usize = 0;

        for (plan.selections, selections) |sel, *sel_slot| {
            const kinds = try temp.alloc(u8, sel.cases.len);
            const first = case_pos;

            for (sel.cases, kinds) |c, *kind_slot| {
                kind_slot.* = @backingInt(c.label.kind);

                cases[case_pos] = .{
                    .attr = if (c.label.attribute()) |attr| try pushAttr(temp, RawAttrType, &raw_attrs, attr) else null,
                    .body_first = c.body.first,
                    .body_count = c.body.count,
                };

                case_pos += 1;
            }

            sel_slot.* = .{ .subject_attr = try pushAttr(temp, RawAttrType, &raw_attrs, sel.subject.*), .case_first = first, .case_count = @intCast(sel.cases.len), .label_kinds = kinds };
        }

        const calls = try temp.alloc(std.meta.Elem(@FieldType(ModuleInputType, "calls")), mod.calls.len);

        for (0..mod.calls.len) |row| {
            const inv = mod.calls.get(row);
            const offset = if (inv.input) |val| val.value_location.offset else inv.node.location.offset;
            const getter_names = try temp.alloc([]const u8, inv.getters.len);
            const getter_types = try temp.alloc(u32, inv.getters.len);

            for (inv.getters, getter_names, getter_types) |g, *gn, *gt| {
                gn.*, gt.* = .{ g.name, @backingInt(g.type_id) };
            }

            const name_attr = inv.name_source.*;

            calls[row] = .{
                .input_attr = if (inv.input) |val| try pushAttr(temp, RawAttrType, &raw_attrs, val.*) else null,
                .span_start = span_offset + offset,
                .callee_module = if (inv.callee == .module) inv.callee.module else null,
                .sig_input = if (inv.callee == .signature) @backingInt(inv.callee.signature.input_type) else 0,
                .sig_output = if (inv.callee == .signature) @backingInt(inv.callee.signature.output_type) else 0,
                .getters = .{ .names = getter_names, .types = getter_types },
                .name_attr = .{ .name = name_attr.name, .value = name_attr.value, .offset = name_attr.value_location.offset },
            };
        }

        const task_has_output = try temp.alloc(bool, plan.tasks.len);
        const tasks = try temp.alloc(std.meta.Elem(@FieldType(ModuleInputType, "tasks")), plan.tasks.len);

        for (plan.tasks, task_has_output, tasks) |task, *has_out, *t_slot| {
            has_out.* = task.output != null;

            t_slot.* = .{
                .output_attr = if (task.output) |attr| try pushAttr(temp, RawAttrType, &raw_attrs, attr.*) else null,
                .span_start = span_offset + task.node.location.offset,
                .task_id = task.id orelse 0,
                .has_id = task.id != null,
                .body_first = task.body.first,
                .body_count = task.body.count,
                .node = std.mem.asBytes(task.node),
            };
        }

        const sc_attr = if (mod.deferred_shortcut) mod.calls.get(Flow.Shorthand.call_index).name_source else null;

        return .{
            .plan = .{ .kinds = plan.kinds, .items = plan.items },
            .opened = Flow.begin(plan.root, 0),
            .task_has_output = task_has_output,
            .case_count = total_cases,
            .span_offset = span_offset,
            .aliases = .{ .names = mod.value_imports.names, .ids = @ptrCast(mod.value_imports.types) },
            .raw_attrs = try raw_attrs.toOwnedSlice(temp),
            .return_attrs = return_attrs,
            .groups = groups,
            .selections = selections,
            .cases = cases,
            .calls = calls,
            .tasks = tasks,
            .deferred_shortcut = mod.deferred_shortcut,
            .shortcut_target = if (mod.deferred_shortcut) mod.calls.get(Flow.Shorthand.call_index).callee.module else 0,
            .shortcut_attr = if (sc_attr) |a| .{ .name = a.name, .value = a.value, .offset = a.value_location.offset } else null,
        };
    }

    fn pushAttr(temp: std.mem.Allocator, comptime RawAttrType: type, raw_attrs: *std.ArrayList(RawAttrType), attr: rx.ast.Attribute) std.mem.Allocator.Error!u64 {
        const idx: u64 = raw_attrs.items.len;

        try raw_attrs.append(temp, .{ .raw_value = attr.raw_value, .value = attr.value, .value_offset = attr.value_location.offset, .is_expression = attr.kind == .expression });

        return idx;
    }
};
