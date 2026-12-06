const std = @import("std");
const zx = @import("zx");
const ir = @import("zx").ir;
const node = @import("../node.zig");
const module = @import("../node/import_module.zig");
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
    const Abi = zx.facade.DerefField(Input, "abi");
    const Request = zx.facade.DerefField(Input, "request");
    const publication = @import("construction/publication.zig");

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

        const update = (entry.executeCanonical(temporary.allocator(), .{
            .abi = zx.facade.ref(@FieldType(Input, "abi"), &abi_val),
            .selected = self.state_plan.selected,
            .borrowed = self.state_plan.borrowed,
            .keys = std.mem.sliceAsBytes(self.state_plan.keys),
            .states = borrow(@FieldType(Input, "states"), self.state_types),
            .state_layouts = borrow(@FieldType(Input, "state_layouts"), self.state_layouts),
            .views = borrow(@FieldType(Input, "views"), self.view_types),
            .abi_layouts = borrow(@FieldType(Input, "abi_layouts"), self.abi_layouts),
            .request = zx.facade.ref(@FieldType(Input, "request"), &req_val),
            .track_touched = if (self.type_scratch) |scratch| scratch.columns.touched.len != 0 else false,
        }) catch |err| return publication.failure(err)) orelse return error.OutOfMemory;

        const exprs_ptr = if (@typeInfo(@TypeOf(update.expressions)) == .pointer) update.expressions else &update.expressions;

        try publication.appendRows(self, expressions, exprs_ptr, if (update.borrow_text) .BorrowingText else .Owned);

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
        };

        const result = (@import("zx").columns.invoke(generated.executeValue, self.allocator, &input) catch |err|
            return @import("construction/publication.zig").failure(err)) orelse return error.OutOfMemory;

        if (result.imports) |rows| try appendTypeRows(self, declarations, rows);
        if (result.abi) |rows| try appendTypeRows(self, declarations, rows);
        if (result.state) |rows| try appendTypeRows(self, declarations, rows);

        if (result.workspace) |columns| {
            self.types = adoptIds(columns.abi_types);
            self.layouts = adoptIds(columns.abi_layouts);
            self.state_types = adoptIds(columns.values);
            self.state_layouts = adoptIds(columns.layouts);
            self.view_types = adoptIds(columns.views);
        }

        self.abi_types = self.types;
        self.abi_layouts = self.layouts;

        if (result.growth) |growth| try appendTypeRows(self, declarations, growth);

        self.uses_allocator = self.uses_allocator or result.uses_allocator;
    }
};

pub const ExportNames = struct {
    const Analysis = @import("state_value/analysis.zig");

    pub fn build(owned: std.mem.Allocator, _: std.mem.Allocator, program: ir.Program, base_names: []const []const u8, state_plan: Analysis) std.mem.Allocator.Error![]const []const u8 {
        const generated = zx.facade.Operation(@import("generated_genz_analysis_facade"), "AbiTypeNames", "abi_type_names");
        const Input = zx.facade.DerefOne(generated.Input);

        const input: Input = .{
            .kinds = program.types.kinds,
            .names = base_names,
            .selected = state_plan.selected,
            .keys = std.mem.sliceAsBytes(state_plan.keys),
        };

        return generated.executeCanonical(owned, input) catch |err| switch (err) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => unreachable,
        };
    }
};

pub const Scalar = struct {
    pub fn check(types: ir.TypeTable, type_id: ir.TypeId) bool {
        const scalar_fn = @import("generated_genz_exports").scalar_type;
        const ScalarParam = @typeInfo(@TypeOf(scalar_fn)).@"fn".param_types[1].?;
        const req: zx.facade.DerefOne(ScalarParam) = .{ .kinds = types.kinds, .first = types.first, .type_id = @backingInt(type_id) };
        var storage: [1024]u8 = undefined;
        var memory = std.heap.FixedBufferAllocator.init(&storage);

        return scalar_fn(memory.allocator(), zx.facade.ref(ScalarParam, &req)) catch |err| std.debug.panic("scalar type query failed: {s}", .{@errorName(err)});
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
    pub fn prepare(self: *Self, count: usize) std.mem.Allocator.Error!Columns {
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
        self.expr_scratch.reset(256 << 10);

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

pub fn materializeType(frame: *anyopaque, id: u32, representation: @import("expressions/evaluate.zig").Api.StoredType) Lower.Error!u32 {
    const self = Lower.borrowFrame(frame);
    const type_id: ir.TypeId = @fromBackingInt(id);

    return @backingInt(switch (representation) {
        .None => @as(node.ExpressionId, @fromBackingInt(0)),
        .AbiType => try get(self, self.abi_types, type_id),
        .AbiLayout => try get(self, self.abi_layouts, type_id),
        .StateType => try get(self, self.state_types, type_id),
        .StateLayout => try get(self, self.state_layouts, type_id),
        .ViewType => try get(self, self.view_types, type_id),
        .IterationType => try @import("iteration_value/types.zig").get(self.iteration_resources.?.context, type_id),
        .IterationItem => try @import("iteration_value/types.zig").get(self.iteration_resources.?.context, self.program.typeOf(type_id).list),
        .Layout => try self.layoutExpr(type_id),
        .Type => try self.typeExpr(type_id),
        .ActiveIterationType => try @import("iteration_value/types.zig").get(self.iteration_value.?, type_id),
    });
}

fn appendTypeRows(self: *Lower, declarations: ?*@import("../node/blocks.zig").DeclarationSequence.Batch, rows: anytype) Lower.Error!void {
    const nodes = self.builder.nodes;
    const start = nodes.declaration_rows.tags.items.len;

    module.appendBorrowed(self.allocator, nodes, @TypeOf(rows), rows) catch |err| return @import("construction/publication.zig").failure(err);

    const Rows = if (@typeInfo(@TypeOf(rows)) == .pointer) std.meta.Child(@TypeOf(rows)) else @TypeOf(rows);
    const first = if (@hasField(Rows, "declaration_start")) rows.declaration_start else 0;

    if (declarations) |roots| try roots.spans.append(.{ .start = @intCast(start + first), .len = @intCast(rows.declarations.tags.len - first) });
}

/// Takes a table allocated by the generated type builder.
fn adoptIds(source: []const u32) []node.ExpressionId {
    return @ptrCast(@constCast(source));
}
