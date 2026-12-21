const std = @import("std");
const zx = @import("zx");
const ir = @import("zx").ir;
const node = @import("../node.zig");
const payloads = @import("../node/import_payloads.zig");
const view = @import("../node/view.zig");
const Storage = @import("../node/storage.zig");
const Lower = @import("lower.zig");
/// A type expression not built yet: a file that imports the shared type bundle builds each one when first used.
const unset = TypeScratch.unset;

pub fn lower(self: *Lower, output: ?*@import("../node/blocks.zig").DeclarationSequence.Batch, exported: bool) Lower.Error!void {
    return TypeDefinitions.build(self, output, exported);
}

/// The expression `table` holds for `id`, built first when the file imports the shared type bundle.
pub fn get(self: *Lower, table: []const node.ExpressionId, id: ir.TypeId) Lower.Error!node.ExpressionId {
    const index = @backingInt(id);

    if (table[index] != unset) return table[index];

    const is_view = table.ptr == self.view_types.ptr;
    const is_state = table.ptr == self.state_types.ptr or table.ptr == self.state_layouts.ptr;

    try SharedTypes.fill(self, id, if (is_view) .View else if (is_state) .State else .Abi);

    return table[index];
}

const SharedTypes = struct {
    const borrow = @import("../node/view.zig").slice;
    const entry = zx.facade.OperationWith(@import("generated_execution_genz_facade"), "SharedState", "shared_state", .{ .wrap_out = true });
    const Input = zx.facade.DerefOne(entry.Input);
    const Shared = zx.facade.DerefOptionalField(Input, "shared");
    const Abi = zx.facade.DerefField(Shared, "abi");
    const Request = zx.facade.DerefField(Shared, "request");
    const publication = @import("construction/publication.zig");

    fn iteration(context: *@import("iteration_value/root.zig"), id: ir.TypeId) Lower.Error!node.ExpressionId {
        if (context.types.get(id)) |value| return value;

        const lowering = context.lowering;
        const Iter = zx.facade.DerefOptionalField(Input, "iteration");
        const PlanInput = zx.facade.DerefField(Iter, "source");
        const types = ir.TypeTable.borrow(zx.facade.DerefField(PlanInput, "types"), lowering.program.types);
        const cached = context.types.view(zx.facade.DerefField(PlanInput, "cached"));
        const req: PlanInput = .{ .types = zx.facade.ref(@FieldType(PlanInput, "types"), &types), .cached = zx.facade.ref(@FieldType(PlanInput, "cached"), &cached), .root = @backingInt(id), .inline_lists = context.inline_lists };
        var scratch = std.heap.ArenaAllocator.init(lowering.workspace);
        var buffer: [std.heap.page_size_min]u8 = undefined;
        var buffered = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

        defer scratch.deinit();

        const ast_writer = publication.Writer.init(lowering);
        const writer = ast_writer.bind();
        const iter_call: Iter = .{ .frame = @ptrCast(lowering), .writer = zx.columns.pointer(@FieldType(Iter, "writer"), &writer), .source = zx.facade.ref(@FieldType(Iter, "source"), &req) };
        const res = entry.executeCanonical(buffered.allocator(), .{ .shared = null, .iteration = zx.facade.ref(@FieldType(Input, "iteration"), &iter_call) }) catch |err| return publication.failure(err);
        const published = res.iteration.?;

        if (published.types.len != 0) {
            try context.types.reserveKeys(lowering.allocator, published.types);
            for (published.types, published.values) |type_id, value| try context.types.put(lowering.allocator, @fromBackingInt(type_id), @fromBackingInt(value));
        }

        try context.declarations.append(publication.unpackSpan(published.span));

        return @fromBackingInt(published.root);
    }
    fn fill(self: *Lower, id: ir.TypeId, mode: @FieldType(Request, "mode")) Lower.Error!void {
        var arena = std.heap.ArenaAllocator.init(self.workspace);
        var stack: [std.heap.page_size_min]u8 = undefined;
        var temporary = std.heap.BufferFirstAllocator.init(&stack, arena.allocator());

        defer arena.deinit();

        const types = ir.TypeTable.borrow(zx.facade.DerefField(Abi, "types"), self.program.types);
        const expressions = &self.builder.nodes.expressions;

        const abi_val: Abi = .{
            .types = zx.facade.ref(@FieldType(Abi, "types"), &types),
            .names = self.type_names,
            .cached = borrow(@FieldType(Abi, "cached"), self.abi_types),
            .root = @backingInt(id),
            .base = @intCast(expressions.tags.items.len),
        };

        const req_val: Request = .{ .id = @backingInt(id), .mode = mode };

        const shared_val: Shared = .{
            .abi = zx.facade.ref(@FieldType(Shared, "abi"), &abi_val),
            .selected = self.state_plan.selected,
            .borrowed = self.state_plan.borrowed,
            .keys = std.mem.sliceAsBytes(self.state_plan.keys),
            .states = borrow(@FieldType(Shared, "states"), self.state_types),
            .state_layouts = borrow(@FieldType(Shared, "state_layouts"), self.state_layouts),
            .views = borrow(@FieldType(Shared, "views"), self.view_types),
            .abi_layouts = borrow(@FieldType(Shared, "abi_layouts"), self.abi_layouts),
            .request = zx.facade.ref(@FieldType(Shared, "request"), &req_val),
            .track_touched = if (self.type_scratch) |scratch| scratch.columns.touched.len != 0 else false,
        };

        const out = entry.executeCanonical(temporary.allocator(), .{ .shared = zx.facade.ref(@FieldType(Input, "shared"), &shared_val), .iteration = null }) catch |err| return publication.failure(err);
        const update = out.shared orelse return error.OutOfMemory;

        try publication.appendRows(self, expressions, &update.expressions, if (update.borrow_text) .BorrowingText else .Owned);

        const Mode = @FieldType(Request, "mode");
        const values = std.enums.EnumArray(Mode, []node.ExpressionId).init(.{ .Abi = self.abi_types, .State = self.state_types, .View = self.view_types });
        const layouts = std.enums.EnumArray(Mode, ?[]node.ExpressionId).init(.{ .Abi = self.abi_layouts, .State = self.state_layouts, .View = null });

        for (update.entries) |edit| {
            values.get(edit.request.mode)[edit.request.id] = @fromBackingInt(edit.value);

            if (layouts.get(edit.request.mode)) |table| table[edit.request.id] = @fromBackingInt(edit.layout);
        }

        if (self.type_scratch) |scratch| {
            const start = scratch.dirty;

            @memcpy(scratch.columns.touched[start..][0..update.touched.len], update.touched);

            scratch.dirty += @intCast(update.touched.len);
        }
    }
};

const TypeDefinitions = struct {
    const generated = zx.facade.OperationWith(@import("generated_genz_analysis_facade"), "AbiDefinitions", "abi_definitions", .{ .wrap_out = true });

    pub fn build(self: *Lower, declarations: ?*@import("../node/blocks.zig").DeclarationSequence.Batch, exported: bool) Lower.Error!void {
        const Input = zx.facade.DerefOne(generated.Input);
        const types = ir.TypeTable.borrow(zx.facade.DerefField(Input, "types"), self.program.types);
        const origin = @import("construction/publication.zig").snapshot(zx.facade.DerefField(Input, "origin"), self);
        var abi_scratch = std.heap.ArenaAllocator.init(self.workspace);

        defer abi_scratch.deinit();

        const GrowthScan = zx.facade.DerefOptionalField(Input, "growth_scan");
        const scan = !self.shared_types and declarations != null;
        var scan_ext: zx.facade.DerefOne(@FieldType(@FieldType(GrowthScan, "functions"), "external")) = undefined;
        var growth_scan: GrowthScan = undefined;

        if (scan) {
            const program: *const ir.Program = &self.program;
            growth_scan.types = ir.TypeTable.borrow(@FieldType(GrowthScan, "types"), program.types);
            growth_scan.body_symbols = zx.columns.borrow(@FieldType(GrowthScan, "body_symbols"), &program.symbols);
            growth_scan.body_expressions = zx.columns.borrow(@FieldType(GrowthScan, "body_expressions"), &program.expressions);

            ir.FunctionTable.bind(@FieldType(GrowthScan, "functions"), &growth_scan.functions, &scan_ext, &program.functions);

            const fn_syms = try abi_scratch.allocator().alloc(std.meta.Elem(@FieldType(GrowthScan, "function_symbols")), program.functions.symbols.len);

            for (program.functions.symbols, 0..) |*sym, i| fn_syms[i] = zx.columns.borrow(@TypeOf(fn_syms[i]), @as(*const ir.SymbolTable, sym));

            growth_scan.function_symbols = fn_syms;
        }

        const input: Input = .{
            .types = zx.facade.ref(@FieldType(Input, "types"), &types),
            .selected = self.state_plan.selected,
            .element_storage = self.state_plan.element_storage,
            .borrowed = self.state_plan.borrowed,
            .unboxed = self.state_plan.unboxed,
            .keys = std.mem.sliceAsBytes(self.state_plan.keys),
            .names = self.type_names,
            .origin = zx.facade.ref(@FieldType(Input, "origin"), &origin),
            .exported = exported,
            .declaration_base = @intCast(self.builder.nodes.declaration_rows.tags.items.len),
            .shared_types = self.shared_types,
            .reuse_workspace = self.type_scratch != null,
            .force_growth = false,
            .growth_scan = if (scan) zx.facade.ref(@FieldType(Input, "growth_scan"), &growth_scan) else null,
            .has_stores = self.program.stores.count() != 0,
        };

        const result = (@import("zx").columns.invoke(generated.executeValue, abi_scratch.allocator(), &input) catch |err|
            return @import("construction/publication.zig").failure(err)) orelse return error.OutOfMemory;

        if (result.imports) |rows| try appendTypeRows(self, declarations, rows);
        if (result.abi) |rows| try appendTypeRows(self, declarations, rows);
        if (result.state) |rows| try appendTypeRows(self, declarations, rows);

        if (result.workspace) |columns| {
            self.types = try dupIds(self.allocator, columns.abi_types);
            self.layouts = try dupIds(self.allocator, columns.abi_layouts);
            self.state_types = try dupIds(self.allocator, columns.values);
            self.state_layouts = try dupIds(self.allocator, columns.layouts);
            self.view_types = try dupIds(self.allocator, columns.views);
        }

        self.abi_types = self.types;
        self.abi_layouts = self.layouts;

        if (result.growth != null or result.maps != null or result.arena != null or result.vectors != null or result.mem != null or result.page_region != null or result.parallel_map != null) {
            var zx_spans = @import("../node/blocks.zig").DeclarationSpans{ .storage = self.builder.nodes, .scratch = abi_scratch.allocator() };

            defer zx_spans.deinit();

            if (result.growth) |growth| try appendRuntimeRows(self, &zx_spans, growth);
            if (result.maps) |maps| try appendRuntimeRows(self, &zx_spans, maps);
            if (result.arena) |arena| try appendRuntimeRows(self, &zx_spans, arena);
            if (result.vectors) |vectors| try appendRuntimeRows(self, &zx_spans, vectors);
            if (result.mem) |mem| try appendRuntimeRows(self, &zx_spans, mem);
            if (result.page_region) |page_region| try appendRuntimeRows(self, &zx_spans, page_region);
            if (result.parallel_map) |parallel_map| try appendRuntimeRows(self, &zx_spans, parallel_map);
            try publishZxNamespace(self, declarations, &zx_spans, exported);
        }

        self.uses_allocator = self.uses_allocator or result.uses_allocator;
    }
};

pub const ExportNames = struct {
    const Analysis = @import("state_value/analysis.zig");

    pub fn build(owned: std.mem.Allocator, _: std.mem.Allocator, program: ir.Program, base_names: []const []const u8, state_plan: Analysis) @import("lower.zig").Error![]const []const u8 {
        const generated = zx.facade.Operation(@import("generated_genz_analysis_facade"), "AbiTypeNames", "abi_type_names");
        const Input = zx.facade.DerefOne(generated.Input);

        const input: Input = .{
            .kinds = program.types.kinds,
            .names = base_names,
            .selected = state_plan.selected,
            .keys = std.mem.sliceAsBytes(state_plan.keys),
        };

        return generated.executeCanonical(owned, input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory => return error.OutOfMemory,
            error.IntegerOverflow, error.Overflow, error.TableFull => return error.InternalOverflow,
            else => unreachable,
        };
    }
};

pub const TypeScratch = struct {
    const Id = @import("../node.zig").ExpressionId;
    const Self = @This();
    pub const unset: Id = @fromBackingInt(std.math.maxInt(u32));

    pub const Columns = struct {
        abi_types: []Id = &.{},
        abi_layouts: []Id = &.{},
        state_types: []Id = &.{},
        state_layouts: []Id = &.{},
        views: []Id = &.{},
        touched: []u32 = &.{},
    };
    allocator: std.mem.Allocator,
    expr_scratch: zx.Arena,
    items: []u32 = &.{},
    columns: Columns = .{},
    dirty: u32 = 0,
    pub fn init(allocator: std.mem.Allocator) Self {
        return .{ .allocator = allocator, .expr_scratch = .init(allocator) };
    }
    pub fn prepare(self: *Self, count: usize) @import("lower.zig").Error!Columns {
        std.debug.assert(self.dirty == 0);

        var storage: [1024]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&storage);
        const plan_fn = @import("generated_genz_exports").type_scratch_plan;
        const PlanParam = @typeInfo(@TypeOf(plan_fn)).@"fn".param_types[1].?;

        const plan_req: zx.facade.DerefOne(PlanParam) = .{
            .length = self.items.len,
            .count = count,
        };

        const plan = (plan_fn(scratch.allocator(), zx.facade.ref(PlanParam, &plan_req)) catch |err| return @import("construction/publication.zig").failure(err)) orelse return error.OutOfMemory;

        if (plan.cells != 0) {
            const cells = std.math.cast(usize, plan.cells) orelse return error.OutOfMemory;
            const next = try self.allocator.alloc(u32, cells);

            @memset(next[0..@intCast(plan.fill)], @backingInt(TypeScratch.unset));
            self.allocator.free(self.items);

            self.items = next;
        }

        const words = self.items;
        const ids: []Id = @ptrCast(words);

        self.columns = .{
            .abi_types = ids[@intCast(plan.abi_types)..][0..count],
            .abi_layouts = ids[@intCast(plan.abi_layouts)..][0..count],
            .state_types = ids[@intCast(plan.state_types)..][0..count],
            .state_layouts = ids[@intCast(plan.state_layouts)..][0..count],
            .views = ids[@intCast(plan.views)..][0..count],
            .touched = words[@intCast(plan.touched)..][0..count],
        };

        return self.columns;
    }
    pub fn reset(self: *Self) void {
        self.expr_scratch.reset(64 << 10);

        if (self.dirty == 0) return;

        var storage: [1024]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&storage);
        const reset_fn = @import("generated_genz_exports").type_scratch_reset;
        const ResetParam = @typeInfo(@TypeOf(reset_fn)).@"fn".param_types[1].?;

        const reset_req: zx.facade.DerefOne(ResetParam) = .{
            .touched = self.columns.touched,
            .dirty = self.dirty,
        };

        const result = reset_fn(scratch.allocator(), zx.facade.ref(ResetParam, &reset_req)) catch unreachable;
        const fill: Id = @fromBackingInt(result.sentinel);

        for (self.columns.touched[0..@intCast(result.count)]) |row| {
            self.columns.abi_types[row] = fill;
            self.columns.abi_layouts[row] = fill;
            self.columns.state_types[row] = fill;
            self.columns.state_layouts[row] = fill;
            self.columns.views[row] = fill;
        }

        self.dirty = 0;
    }

    pub fn deinit(self: *Self) void {
        self.expr_scratch.deinit();
        self.allocator.free(self.items);
    }
};

pub fn materializeType(frame: *anyopaque, id: u32, representation: @import("expressions/evaluate.zig").Api.StoredType) std.mem.Allocator.Error!u32 {
    return materializeTypeImpl(frame, id, representation) catch |err| return @import("construction/publication.zig").onlyOom("materializeType", err);
}

fn materializeTypeImpl(frame: *anyopaque, id: u32, representation: @import("expressions/evaluate.zig").Api.StoredType) Lower.Error!u32 {
    const self = Lower.borrowFrame(frame);
    const type_id: ir.TypeId = @fromBackingInt(id);

    return @backingInt(switch (representation) {
        .None => @as(node.ExpressionId, @fromBackingInt(0)),
        .AbiType => try get(self, self.abi_types, type_id),
        .AbiLayout => try get(self, self.abi_layouts, type_id),
        .StateType => try get(self, self.state_types, type_id),
        .StateLayout => try get(self, self.state_layouts, type_id),
        .ViewType => try get(self, self.view_types, type_id),
        .IterationType => try SharedTypes.iteration(self.iteration_resources.?.context, type_id),
        .IterationItem => try SharedTypes.iteration(self.iteration_resources.?.context, self.program.typeOf(type_id).list),
        .Layout => try self.layoutExpr(type_id),
        .Type => try self.typeExpr(type_id),
        .ActiveIterationType => try SharedTypes.iteration(self.iteration_value.?, type_id),
    });
}

fn appendRuntimeRows(self: *Lower, zx_spans: *@import("../node/blocks.zig").DeclarationSpans, rows: anytype) Lower.Error!void {
    const start = self.builder.nodes.declaration_rows.tags.items.len;

    appendOwned(self.allocator, self.builder.nodes, @TypeOf(rows), rows) catch |err| return @import("construction/publication.zig").failure(err);

    const first = if (@hasField(@TypeOf(rows), "declaration_start")) rows.declaration_start else 0;

    try zx_spans.append(.{ .start = @intCast(start + first), .len = @intCast(rows.declarations.tags.len - first) });
}

fn publishZxNamespace(self: *Lower, declarations: ?*@import("../node/blocks.zig").DeclarationSequence.Batch, zx_spans: *@import("../node/blocks.zig").DeclarationSpans, exported: bool) Lower.Error!void {
    const decls_span = try zx_spans.finish(self.allocator);
    const exprs = &self.builder.nodes.expressions;
    const expr_id: u32 = @intCast(exprs.tags.items.len);
    const ns_off: u32 = @intCast(exprs.payloads.namespace_type.fields.start.values.items.len);

    try exprs.tags.append(self.allocator, .NamespaceType);
    try exprs.offsets.append(self.allocator, ns_off);
    try exprs.payloads.namespace_type.fields.start.values.append(self.allocator, decls_span.start);
    try exprs.payloads.namespace_type.fields.len.values.append(self.allocator, decls_span.len);

    const decls = &self.builder.nodes.declaration_rows;
    const decl_id: u32 = @intCast(decls.tags.items.len);
    const c_off: u32 = @intCast(decls.payloads.constant.fields.name.values.items.len);

    try decls.tags.append(self.allocator, .Constant);
    try decls.offsets.append(self.allocator, c_off);
    try decls.payloads.constant.fields.name.values.append(self.allocator, "zx");
    try decls.payloads.constant.fields.type_expr.values.append(self.allocator, null);
    try decls.payloads.constant.fields.value.values.append(self.allocator, expr_id);
    try decls.payloads.constant.fields.exported.values.append(self.allocator, exported);
    if (declarations) |roots| try roots.spans.append(.{ .start = decl_id, .len = 1 });
}

fn appendTypeRows(self: *Lower, declarations: ?*@import("../node/blocks.zig").DeclarationSequence.Batch, rows: anytype) Lower.Error!void {
    const nodes = self.builder.nodes;
    const start = nodes.declaration_rows.tags.items.len;

    appendOwned(self.allocator, nodes, @TypeOf(rows), rows) catch |err| return @import("construction/publication.zig").failure(err);

    const Rows = @TypeOf(rows);
    const first = if (@hasField(Rows, "declaration_start")) rows.declaration_start else 0;

    if (declarations) |roots| try roots.spans.append(.{ .start = @intCast(start + first), .len = @intCast(rows.declarations.tags.len - first) });
}

fn appendOwned(allocator: std.mem.Allocator, target: *Storage, comptime Source: type, source: anytype) payloads.Error!void {
    const Module = Descriptor(Source);

    if (@hasField(Module, "context")) {
        const Context = Descriptor(@FieldType(Module, "context"));
        const context = source.context;

        const base = view.join(
            zx.columns.view(Descriptor(@FieldType(Context, "expressions")), context.expressions),
            zx.columns.view(Descriptor(@FieldType(Context, "forms")), context.forms),
        );

        if (@hasField(Module, "extra")) {
            const exprs = view.join(base, zx.columns.view(Descriptor(@FieldType(Module, "extra")), source.extra));

            try payloads.Dense.append(allocator, &target.expressions, &exprs);
        } else {
            try payloads.Dense.append(allocator, &target.expressions, &base);
        }
    } else {
        const exprs = zx.columns.view(Descriptor(@FieldType(Module, "expressions")), source.expressions);

        try payloads.Dense.append(allocator, &target.expressions, &exprs);
    }

    if (@hasField(Module, "statements")) {
        const base = zx.columns.view(Descriptor(@FieldType(Module, "statements")), source.statements);
        const commands = if (@hasField(Module, "variables")) view.join(base, zx.columns.view(Descriptor(@FieldType(Module, "variables")), source.variables)) else base;

        if (@hasField(Module, "statement_forms") or @hasField(Module, "loops")) {
            const name = if (@hasField(Module, "statement_forms")) "statement_forms" else "loops";
            const stmts = view.join(commands, zx.columns.view(Descriptor(@FieldType(Module, name)), @field(source, name)));

            try payloads.Dense.append(allocator, &target.statements, &stmts);
        } else {
            try payloads.Dense.append(allocator, &target.statements, &commands);
        }
    }

    if (@hasField(Module, "declarations") or @hasField(Module, "functions")) {
        const name = if (@hasField(Module, "declarations")) "declarations" else "functions";
        const decls = zx.columns.view(Descriptor(@FieldType(Module, name)), @field(source, name));

        try payloads.Dense.append(allocator, &target.declaration_rows, &decls);
    }

    if (@hasField(Module, "fields")) _ = try payloads.Plain.appendFields(allocator, &target.field_columns, source.fields, false);
}

fn Descriptor(comptime Value: type) type {
    if (@typeInfo(Value) == .pointer) return std.meta.Child(Value);
    if (@hasField(Value, "zx_origin")) return std.meta.Child(std.meta.Child(@FieldType(Value, "zx_origin")));

    return Value;
}

/// Copies a table allocated by the generated type builder into long-lived storage.
fn dupIds(allocator: std.mem.Allocator, source: []const u32) std.mem.Allocator.Error![]node.ExpressionId {
    const copy = try allocator.alloc(node.ExpressionId, source.len);

    @memcpy(@as([]u32, @ptrCast(copy)), source);

    return copy;
}
