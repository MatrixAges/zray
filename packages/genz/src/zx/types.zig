const std = @import("std");
const ir = @import("zx").ir;
const node = @import("../node.zig");
const module = @import("../node/import_module.zig");
const Lower = @import("lower.zig");
const uses_generated = @import("genz_options").generated_analysis;
/// A type expression not built yet: a file that imports the shared type bundle builds each one when first used.
const unset = TypeScratch.unset;

pub fn lower(self: *Lower, output: ?*@import("../node/blocks.zig").DeclarationSequence.Output, exported: bool) Lower.Error!void {
    if (@import("genz_options").generated_analysis) return TypeDefinitions.build(self, output, exported);
    if (self.shared_types) return shared(self, output.?);

    const has_lists = try seedDefinitions(self, output.?, exported);

    self.abi_types = self.types;
    self.abi_layouts = self.layouts;

    try @import("type_bundle/seed.zig").stateTypes(self, output, exported);

    if (has_lists) {
        try output.?.appendSlice(self.allocator, &try @import("growth/declarations_seed.zig").declarations(self, exported));
    }
}

fn seedDefinitions(self: *Lower, output: *std.ArrayList(node.Declaration), exported: bool) Lower.Error!bool {
    var declared: std.StringHashMapUnmanaged(void) = .empty;
    var has_lists = false;

    for (0..self.program.types.count()) |index| {
        const value = self.program.types.at(index);

        if (value == .list) has_lists = true;

        self.types[index] = switch (value) {
            .object, .tuple, .enumeration, .tagged_union, .native_reference => blk: {
                const name = try typeName(self, index);

                const definition = switch (value) {
                    .native_reference => try self.builder.expression(.opaque_type),
                    .enumeration => |enumeration| try self.builder.expression(.{ .enum_type = .{ .members = enumeration.members } }),
                    .tuple => |children| tuple: {
                        const items = try self.allocator.alloc(node.ExpressionId, children.len);

                        for (0..children.len, 0..) |view_index, child_index| {
                            const child = children.at(view_index);
                            items[child_index] = self.types[@backingInt(child)];
                        }

                        break :tuple try self.builder.expression(.{ .tuple_type = items });
                    },
                    .object => |fields| object: {
                        const items = try self.allocator.alloc(node.Field, fields.len);

                        for (0..fields.len, 0..) |item_index, field_index| {
                            const item = fields.at(item_index);

                            items[field_index] = .{ .name = item.name, .value = self.types[@backingInt(item.type_id)] };
                        }

                        break :object try self.builder.expression(.{ .struct_type = items });
                    },
                    .tagged_union => |tagged| tagged: {
                        const items = try self.allocator.alloc(node.Field, tagged.variants.len);

                        for (0..tagged.variants.len, 0..) |item_index, field_index| {
                            const item = tagged.variants.at(item_index);
                            items[field_index] = .{ .name = item.name, .value = self.types[@backingInt(item.type_id)] };
                        }

                        break :tagged try self.builder.expression(.{ .union_type = items });
                    },
                    else => unreachable,
                };

                const entry = try declared.getOrPut(self.allocator, name);

                if (!entry.found_existing) try output.append(self.allocator, .{ .constant = .{ .name = name, .value = definition, .exported = exported } });

                self.layouts[index] = try self.builder.identifier(name);

                break :blk if (value == .enumeration)
                    self.layouts[index]

                else if (value == .native_reference and self.program.types.first[index] != 0)
                    try self.builder.expression(.{ .pointer = self.layouts[index] })
                else
                    try self.builder.expression(.{ .const_pointer = self.layouts[index] });
            },
            else => try plain(self, value, self.types),
        };

        if (value != .object and value != .tuple and value != .tagged_union and value != .native_reference) self.layouts[index] = self.types[index];
    }

    return has_lists;
}

/// The expression `table` holds for `id`, built first when the file imports the shared type bundle.
pub fn get(self: *Lower, table: []const node.ExpressionId, id: ir.TypeId) Lower.Error!node.ExpressionId {
    const index = @backingInt(id);

    if (table[index] != unset) return table[index];

    const is_view = table.ptr == self.view_types.ptr;
    const is_state = table.ptr == self.state_types.ptr or table.ptr == self.state_layouts.ptr;

    if (uses_generated)
        try SharedTypes.fill(self, id, if (is_view) .View else if (is_state) .State else .Abi)
    else if (is_view)
        try view(self, index)
    else if (is_state)
        try state(self, index)
    else
        try abi(self, index);

    return table[index];
}

const SharedTypes = struct {
    const borrow = @import("../node/view.zig").slice;
    const entry = @import("generated_shared_state");
    const Input = std.meta.Child(entry.Input);
    const Abi = std.meta.Child(@FieldType(Input, "abi"));
    const Request = std.meta.Child(@FieldType(Input, "request"));
    const publication = @import("construction/publication.zig");

    fn fill(self: *Lower, id: ir.TypeId, mode: @FieldType(Request, "mode")) Lower.Error!void {
        var arena = std.heap.ArenaAllocator.init(self.workspace);
        var stack: [std.heap.page_size_min]u8 = undefined;
        var temporary = std.heap.BufferFirstAllocator.init(&stack, arena.allocator());

        defer arena.deinit();

        const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Abi, "types")), self.program.types);
        const expressions = &self.builder.nodes.expressions;

        const update = (entry.executeIn(temporary.allocator(), &.{
            .abi = &.{
                .types = &types,
                .names = self.type_names,
                .cached = borrow(@FieldType(Abi, "cached"), self.abi_types),
                .root = @backingInt(id),
                .base = @intCast(expressions.tags.items.len),
            },
            .selected = self.state_plan.selected,
            .borrowed = self.state_plan.borrowed,
            .keys = std.mem.sliceAsBytes(self.state_plan.keys),
            .states = borrow(@FieldType(Input, "states"), self.state_types),
            .state_layouts = borrow(@FieldType(Input, "state_layouts"), self.state_layouts),
            .views = borrow(@FieldType(Input, "views"), self.view_types),
            .abi_layouts = borrow(@FieldType(Input, "abi_layouts"), self.abi_layouts),
            .request = &.{ .id = @backingInt(id), .mode = mode },
            .track_touched = if (self.type_scratch) |scratch| scratch.columns.touched.len != 0 else false,
        }) catch |err| return publication.failure(err)) orelse return error.OutOfMemory;

        try publication.appendRows(self, expressions, update.expressions, if (update.borrow_text) .BorrowingText else .Owned);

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

/// A file that imports the shared type bundle declares only the import; a function uses few of the program's types.
fn shared(self: *Lower, output: *@import("../node/blocks.zig").DeclarationSequence.Output) Lower.Error!void {
    try output.append(self.allocator, .{ .constant = .{
        .name = "zx_abi",
        .value = try self.builtin(.import, &.{try self.builder.string("zxc_abi")}),
    } });

    self.abi_types = self.types;
    self.abi_layouts = self.layouts;
    self.state_types = try self.allocator.alloc(node.ExpressionId, self.types.len);
    self.state_layouts = try self.allocator.alloc(node.ExpressionId, self.types.len);
    self.view_types = try self.allocator.alloc(node.ExpressionId, self.types.len);

    for ([_][]node.ExpressionId{ self.abi_types, self.abi_layouts, self.state_types, self.state_layouts, self.view_types }) |table| @memset(table, unset);
}

fn abi(self: *Lower, index: usize) Lower.Error!void {
    const value = self.program.types.at(index);

    switch (value) {
        .object, .tuple, .enumeration, .tagged_union, .native_reference => {
            const layout = try self.field(try self.builder.identifier("zx_abi"), try typeName(self, index));

            self.abi_layouts[index] = layout;

            self.abi_types[index] = if (value == .enumeration)
                layout

            else if (value == .native_reference and self.program.types.first[index] != 0)
                try self.builder.expression(.{ .pointer = layout })
            else
                try self.builder.expression(.{ .const_pointer = layout });
        },
        else => {
            const expression = try plain(self, value, self.abi_types);

            self.abi_types[index] = expression;
            self.abi_layouts[index] = expression;
        },
    }
}

/// The value layout of a type the state plan selected; other types keep their ABI expressions, and optionals wrap
/// their child's state expression.
fn state(self: *Lower, index: usize) Lower.Error!void {
    const value = self.program.types.at(index);
    const id: ir.TypeId = @fromBackingInt(@intCast(index));

    if (value == .optional) {
        const optional = try self.builder.expression(.{ .optional_type = try get(self, self.state_types, value.optional) });

        self.state_types[index] = optional;
        self.state_layouts[index] = optional;

        return;
    }

    if (!self.state_plan.selected[index]) {
        self.state_types[index] = try get(self, self.abi_types, id);
        self.state_layouts[index] = try get(self, self.abi_layouts, id);

        return;
    }

    const selected = try self.field(try self.builder.identifier("zx_abi"), try self.state_plan.name(self.allocator, id, try typeName(self, index)));

    self.state_types[index] = if (self.state_plan.referenced(id)) try self.builder.expression(.{ .const_pointer = selected }) else selected;
    self.state_layouts[index] = selected;
}

/// Scalars, error sets, tasks, optionals and lists, over the child expressions `table` holds.
fn plain(self: *Lower, value: ir.Type, table: []const node.ExpressionId) Lower.Error!node.ExpressionId {
    return switch (value) {
        .scalar => |scalar| switch (scalar) {
            .string => try self.builder.expression(.{ .const_slice = try self.builder.expression(.{ .primitive = .u8 }) }),
            else => try self.builder.expression(.{ .primitive = std.meta.stringToEnum(@FieldType(node.Expression, "primitive"), @tagName(scalar)).? }),
        },
        .error_set => |members| try self.builder.expression(.{ .error_set = members }),
        .task => |task| try self.call(try @import("intrinsics/seed.zig").standardField(self, &.{ "Io", "Future" }), &.{try self.builder.expression(.{ .error_union = .{ .errors = self.program.typeOf(task.errors).error_set, .payload = try get(self, table, task.result) } })}, false),
        .optional => |child| try self.builder.expression(.{ .optional_type = try get(self, table, child) }),
        .list => |child| try self.builder.expression(.{ .const_slice = try get(self, table, child) }),
        .object, .tuple, .enumeration, .tagged_union, .native_reference => unreachable,
    };
}

fn typeName(self: *Lower, index: usize) Lower.Error![]const u8 {
    return if (self.type_names) |names| names[index] else try std.fmt.allocPrint(self.allocator, "zx_type_{d}", .{index});
}

fn view(self: *Lower, index: usize) Lower.Error!void {
    const id: ir.TypeId = @fromBackingInt(@intCast(index));
    const value = self.program.typeOf(id);

    if (value == .optional) {
        const child = try get(self, self.view_types, value.optional);

        self.view_types[index] = if (child == try get(self, self.state_types, value.optional)) try get(self, self.state_types, id) else try self.builder.expression(.{ .optional_type = child });
    } else if (value == .list and @import("state_value/element_emission.zig").Elements.inlineStored(self, id)) {
        self.view_types[index] = try self.builder.expression(.{ .const_slice = try get(self, self.abi_layouts, value.list) });
    } else if ((value == .object or value == .tuple) and self.state_plan.selected[index]) {
        const changed = self.state_plan.referenced(id) or switch (value) {
            .object => |fields| changed: {
                for (0..fields.len) |field_index| {
                    const child = fields.at(field_index).type_id;

                    if (try get(self, self.view_types, child) != try get(self, self.state_types, child)) break :changed true;
                }

                break :changed false;
            },
            .tuple => |children| changed: {
                for (0..children.len) |child_index| {
                    const child = children.at(child_index);

                    if (try get(self, self.view_types, child) != try get(self, self.state_types, child)) break :changed true;
                }

                break :changed false;
            },
            else => unreachable,
        };

        if (!changed) {
            self.view_types[index] = try get(self, self.state_layouts, id);

            return;
        }

        const name = try self.state_plan.name(self.allocator, id, try typeName(self, index));

        self.view_types[index] = try self.field(try self.builder.identifier("zx_abi"), try std.fmt.allocPrint(self.allocator, "view_{s}", .{name}));
    } else self.view_types[index] = try get(self, self.abi_types, id);
}

const TypeDefinitions = struct {
    const generated = @import("generated_abi_definitions");

    pub fn build(self: *Lower, declarations: ?*@import("../node/blocks.zig").DeclarationSequence.Output, exported: bool) Lower.Error!void {
        const Input = std.meta.Child(generated.Input);
        const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "types")), self.program.types);

        const input: Input = .{
            .types = &types,
            .selected = self.state_plan.selected,
            .element_storage = self.state_plan.element_storage,
            .borrowed = self.state_plan.borrowed,
            .unboxed = self.state_plan.unboxed,
            .keys = std.mem.sliceAsBytes(self.state_plan.keys),
            .names = self.type_names,
            .origin = &@import("construction/publication.zig").snapshot(std.meta.Child(@FieldType(Input, "origin")), self),
            .exported = exported,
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
        if (!@import("genz_options").generated_analysis) return seed(owned, program, base_names, state_plan);

        const generated = @import("generated_abi_type_names");
        const Input = std.meta.Child(generated.Input);

        const input: Input = .{
            .kinds = program.types.kinds,
            .names = base_names,
            .selected = state_plan.selected,
            .keys = std.mem.sliceAsBytes(state_plan.keys),
        };

        return generated.executeIn(owned, &input) catch |err| switch (err) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => unreachable,
        };
    }
    fn seed(owned: std.mem.Allocator, program: ir.Program, base_names: []const []const u8, state_plan: Analysis) std.mem.Allocator.Error![]const []const u8 {
        var type_names: std.ArrayList([]const u8) = .empty;
        var type_set: @import("zx").bytes.Map(void) = .empty;

        for (0..program.types.count(), base_names, 0..) |view_index, name, index| {
            const value = program.types.at(view_index);

            if (value != .list and value != .object and value != .tuple and value != .enumeration and value != .tagged_union and value != .native_reference) continue;
            if (value != .list and !(try type_set.getOrPut(owned, name)).found_existing) try type_names.append(owned, name);

            if (state_plan.selected[index]) {
                const internal_name = try state_plan.name(owned, @fromBackingInt(@intCast(index)), name);

                if (!(try type_set.getOrPut(owned, internal_name)).found_existing) try type_names.append(owned, internal_name);

                if (value == .object or value == .tuple) {
                    const view_name = try std.fmt.allocPrint(owned, "view_{s}", .{internal_name});

                    if (!(try type_set.getOrPut(owned, view_name)).found_existing) try type_names.append(owned, view_name);
                }
            }
        }

        return type_names.toOwnedSlice(owned);
    }
};

pub const Scalar = struct {
    pub fn check(types: ir.TypeTable, type_id: ir.TypeId) bool {
        if (@import("genz_options").generated_analysis) {
            const generated = @import("generated_scalar_type");
            var memory = std.heap.FixedBufferAllocator.init(&.{});

            return generated.executeIn(memory.allocator(), &.{ .kinds = types.kinds, .first = types.first, .type_id = @backingInt(type_id) }) catch |err| std.debug.panic("scalar type query failed: {s}", .{@errorName(err)});
        }

        var value = types.get(type_id);

        while (value == .optional) value = types.get(value.optional);

        return switch (value) {
            .scalar, .enumeration, .error_set => true,
            else => false,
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
    items: []u32 = &.{},
    columns: Columns = .{},
    dirty: u32 = 0,
    pub fn init(allocator: std.mem.Allocator) Self {
        return .{ .allocator = allocator };
    }
    pub fn prepare(self: *Self, count: usize) std.mem.Allocator.Error!Columns {
        std.debug.assert(self.dirty == 0);

        const plan = (try @import("generated_type_scratch_plan").executeValue(.failing, &.{
            .length = self.items.len,
            .count = count,
        })) orelse return error.OutOfMemory;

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
        if (self.dirty == 0) return;

        const entry = @import("generated_type_scratch_reset");

        const result = entry.executeValue(.failing, &.{
            .touched = self.columns.touched,
            .dirty = self.dirty,
        }) catch unreachable;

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
        self.allocator.free(self.items);
    }
};

pub fn materializeType(frame: *anyopaque, id: u32, representation: @import("expressions/evaluate.zig").Api.StoredType) Lower.Error!u32 {
    const self = @import("expressions/evaluate.zig").borrow(frame);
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

fn appendTypeRows(self: *Lower, declarations: ?*@import("../node/blocks.zig").DeclarationSequence.Output, rows: anytype) Lower.Error!void {
    const nodes = self.builder.nodes;
    const start = nodes.declaration_rows.tags.items.len;

    module.appendBorrowed(self.allocator, nodes, @TypeOf(rows), rows) catch |err| return @import("construction/publication.zig").failure(err);

    if (declarations) |roots| try roots.spans.append(.{ .start = @intCast(start), .len = @intCast(rows.declarations.tags.len) });
}

/// Takes a table allocated by the generated type builder.
fn adoptIds(source: []const u32) []node.ExpressionId {
    return @ptrCast(@constCast(source));
}
