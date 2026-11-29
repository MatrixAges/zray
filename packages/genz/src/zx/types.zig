const std = @import("std");
const ir = @import("zx").ir;
const node = @import("../node.zig");
const module = @import("../node/import_module.zig");
const Lower = @import("lower.zig");
/// A type expression not built yet: a file that imports the shared type bundle builds each one when first used.
const Scratch = TypeScratch;
const unset = Scratch.unset;

pub fn lower(self: *Lower, output: ?*@import("../node/blocks.zig").DeclarationSequence.Output, exported: bool) Lower.Error!void {
    if (self.shared_types) return shared(self, output.?);

    const has_lists = if (@import("genz_options").generated_analysis)
        try TypeDefinitions.build(self, output, exported)

    else
        try seedDefinitions(self, output.?, exported);

    self.abi_types = self.types;
    self.abi_layouts = self.layouts;

    if (@import("genz_options").generated_analysis) {
        try buildStateTypes(self, output, exported);
    } else {
        try @import("type_bundle/seed.zig").stateTypes(self, output, exported);
    }

    if (has_lists) {
        if (@import("genz_options").generated_analysis) {
            try appendGrowth(self, output, exported);
        } else {
            try output.?.appendSlice(self.allocator, &try @import("growth/declarations_seed.zig").declarations(self, exported));
        }
    }
}

/// List growth emitted into generated code: an append allocates a buffer with a header recording its capacity and the
/// length of the furthest value built on it. Appending to a value at that frontier writes in place and moves the
/// frontier; any other value copies, so older values never see the write. Only the values the uniqueness plan proves
/// headered are checked, and a pop of a unique headered value hands the frontier back. A loop whose state must own a
/// list renews it once on entry, copying the records on the way so the loop never writes into its initial value.
fn appendGrowth(self: *Lower, output: ?*@import("../node/blocks.zig").DeclarationSequence.Output, exported: bool) Lower.Error!void {
    const publication = @import("construction/publication.zig");
    const entry = @import("generated_growth_declarations");
    const Parameter = @typeInfo(@TypeOf(entry.executeValue)).@"fn".param_types[1].?;
    const indirect = @typeInfo(Parameter) == .pointer;
    const Input = if (indirect) std.meta.Child(Parameter) else Parameter;
    const Bases = std.meta.Child(@FieldType(Input, "bases"));
    const bases = publication.snapshot(Bases, self);
    const input: Input = .{ .bases = &bases, .exported = exported, .shared_types = self.shared_types };
    const result = entry.executeValue(self.allocator, if (indirect) &input else input) catch |err| return publication.failure(err);

    if (!result.valid) return error.OutOfMemory;

    const first = self.builder.nodes.declaration_rows.tags.items.len;
    const Output = std.meta.Child(entry.Output);

    @import("../node/import_module.zig").appendBorrowed(self.allocator, self.builder.nodes, Output, result) catch |err| return publication.failure(err);

    self.uses_allocator = self.uses_allocator or result.uses_allocator;

    if (output) |roots| try roots.spans.append(.{
        .start = @intCast(first),
        .len = result.declaration_count,
    });
}

fn seedDefinitions(self: *Lower, output: *std.ArrayList(node.Declaration), exported: bool) Lower.Error!bool {
    var declared: std.StringHashMapUnmanaged(void) = .empty;
    var has_lists = false;

    for (0..self.program.types.count()) |index| {
        const value = self.program.types.at(index);

        if (value == .list) has_lists = true;

        self.types[index] = switch (value) {
            .object, .tuple, .enumeration, .native_reference => blk: {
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

        if (value != .object and value != .tuple and value != .native_reference) self.layouts[index] = self.types[index];
    }

    return has_lists;
}

/// The expression `table` holds for `id`, built first when the file imports the shared type bundle.
pub fn get(self: *Lower, table: []const node.ExpressionId, id: ir.TypeId) Lower.Error!node.ExpressionId {
    const index = @backingInt(id);

    if (table[index] == unset) {
        if (table.ptr == self.view_types.ptr) try view(self, index) else if (table.ptr == self.state_types.ptr or table.ptr == self.state_layouts.ptr) try state(self, index) else try abi(self, index);
    }

    return table[index];
}

pub fn resource(self: *Lower, id: ir.TypeId, selection: anytype) Lower.Error!node.ExpressionId {
    const table = switch (selection) {
        .None => return @fromBackingInt(0),
        .AbiType => self.abi_types,
        .AbiLayout => self.abi_layouts,
        .StateType => self.state_types,
        .StateLayout => self.state_layouts,
        .ViewType => self.view_types,
    };

    return get(self, table, id);
}

/// A file that imports the shared type bundle declares only the import; a function uses few of the program's types.
fn shared(self: *Lower, output: *@import("../node/blocks.zig").DeclarationSequence.Output) Lower.Error!void {
    try output.append(self.allocator, .{ .constant = .{
        .name = "zx_abi",
        .value = try self.builtin(.import, &.{try self.builder.string("zxc_abi")}),
    } });

    self.abi_types = self.types;
    self.abi_layouts = self.layouts;

    if (self.type_scratch != null) return;
    if (@import("genz_options").generated_analysis) return prepareShared(self);

    self.state_types = try self.allocator.alloc(node.ExpressionId, self.types.len);
    self.state_layouts = try self.allocator.alloc(node.ExpressionId, self.types.len);
    self.view_types = try self.allocator.alloc(node.ExpressionId, self.types.len);

    for ([_][]node.ExpressionId{ self.abi_types, self.abi_layouts, self.state_types, self.state_layouts, self.view_types }) |table| @memset(table, unset);
}

pub fn allocateAbiTables(allocator: std.mem.Allocator, count: usize) Lower.Error!struct {
    values: []node.ExpressionId,
    layouts: []node.ExpressionId,
} {
    const values = try allocateTypeTable(@import("generated_lowering_workspace_abi"), allocator, count);

    return .{
        .values = values,
        .layouts = try allocator.dupe(node.ExpressionId, values),
    };
}

fn prepareShared(self: *Lower) Lower.Error!void {
    const values = try allocateTypeTable(@import("generated_lowering_workspace_shared"), self.allocator, self.types.len);
    const layouts = try self.allocator.dupe(node.ExpressionId, values);
    const views = try self.allocator.dupe(node.ExpressionId, values);

    @memcpy(self.abi_types, values);
    @memcpy(self.abi_layouts, values);

    self.state_types = values;
    self.state_layouts = layouts;
    self.view_types = views;
}

fn allocateTypeTable(comptime entry: type, allocator: std.mem.Allocator, count: usize) Lower.Error![]node.ExpressionId {
    const Parameter = @typeInfo(@TypeOf(entry.executeState)).@"fn".param_types[1].?;
    const indirect = @typeInfo(Parameter) == .pointer;
    const Input = if (indirect) std.meta.Child(Parameter) else Parameter;
    const input: Input = .{ .count = count };

    const result = entry.executeState(allocator, if (indirect) &input else input) catch |err|
        return @import("construction/publication.zig").failure(err);

    // Nonempty results are newly allocated by the generated initializer.
    std.debug.assert(result.items.len == 0 or result.storage == .exclusive);

    return @ptrCast(@constCast(result.items));
}

fn abi(self: *Lower, index: usize) Lower.Error!void {
    if (@import("genz_options").generated_analysis) return @import("types/cache.zig").SharedAbi.build(self, index);

    return seedAbi(self, index);
}

fn seedAbi(self: *Lower, index: usize) Lower.Error!void {
    const value = self.program.types.at(index);

    switch (value) {
        .object, .tuple, .enumeration, .native_reference => {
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
    if (@import("genz_options").generated_analysis) return @import("types/cache.zig").SharedState.build(self, index, .State);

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
        .object, .tuple, .enumeration, .native_reference => unreachable,
    };
}

fn typeName(self: *Lower, index: usize) Lower.Error![]const u8 {
    return if (self.type_names) |names| names[index] else try std.fmt.allocPrint(self.allocator, "zx_type_{d}", .{index});
}

fn view(self: *Lower, index: usize) Lower.Error!void {
    if (@import("genz_options").generated_analysis) return @import("types/cache.zig").SharedState.build(self, index, .View);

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

    pub fn build(self: *Lower, declarations: ?*@import("../node/blocks.zig").DeclarationSequence.Output, exported: bool) Lower.Error!bool {
        const Input = std.meta.Child(generated.Input);
        const Output = std.meta.Child(@FieldType(std.meta.Child(generated.Output), "types"));
        const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "types")), self.program.types);
        var scratch = std.heap.ArenaAllocator.init(self.workspace);

        defer scratch.deinit();

        const input: Input = .{
            .types = &types,
            .names = self.type_names,
            .base = @intCast(self.builder.nodes.expressions.tags.items.len),
            .field_base = @intCast(self.builder.nodes.field_columns.count()),
            .exported = exported,
        };

        const result = @import("zx").columns.invoke(generated.executeValue, scratch.allocator(), &input) catch |err| switch (err) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => unreachable,
        };

        const output = result.types;

        if (!output.valid) return error.OutOfMemory;

        for (output.values, self.types) |value, *slot| {
            slot.* = @fromBackingInt(value);
        }

        for (output.layouts, self.layouts) |layout, *slot| {
            slot.* = @fromBackingInt(layout);
        }

        try appendTypeRows(self, declarations, Output, output, result.fields, if (self.type_names != null) .text else .owned);

        return output.has_lists;
    }
};

pub const ExportNames = struct {
    const Analysis = @import("state_value/analysis.zig");

    pub fn build(owned: std.mem.Allocator, workspace: std.mem.Allocator, program: ir.Program, base_names: []const []const u8, state_plan: Analysis) std.mem.Allocator.Error![]const []const u8 {
        if (!@import("genz_options").generated_analysis) return seed(owned, program, base_names, state_plan);

        const generated = @import("generated_abi_type_names");
        const Input = std.meta.Child(generated.Input);
        var scratch = std.heap.ArenaAllocator.init(workspace);
        var buffer: [std.heap.page_size_min]u8 = undefined;
        var buffered = std.heap.BufferFirstAllocator.init(&buffer, scratch.allocator());

        defer scratch.deinit();

        const temporary = buffered.allocator();

        const input: Input = .{
            .kinds = program.types.kinds,
            .names = base_names,
            .selected = state_plan.selected,
            .keys = std.mem.sliceAsBytes(state_plan.keys),
        };

        const output = generated.executeIn(temporary, &input) catch |err| switch (err) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => unreachable,
        };

        const names = try owned.alloc([]const u8, output.names.len);

        errdefer owned.free(names);

        var copied: usize = 0;

        errdefer for (names[0..copied], output.origins[0..copied]) |name, origin| if (origin == null) owned.free(name);

        for (output.names, output.origins, names) |name, origin, *target| {
            target.* = if (origin) |id| base_names[id] else try owned.dupe(u8, name);
            copied += 1;
        }

        return names;
    }
    fn seed(owned: std.mem.Allocator, program: ir.Program, base_names: []const []const u8, state_plan: Analysis) std.mem.Allocator.Error![]const []const u8 {
        var type_names: std.ArrayList([]const u8) = .empty;
        var type_set: @import("zx").bytes.Map(void) = .empty;

        for (0..program.types.count(), base_names, 0..) |view_index, name, index| {
            const value = program.types.at(view_index);

            if (value != .list and value != .object and value != .tuple and value != .enumeration and value != .native_reference) continue;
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
    const zx = @import("zx");
    const Id = @import("../node.zig").ExpressionId;
    const Self = @This();
    pub const unset: Id = @fromBackingInt(std.math.maxInt(u32));
    const generated = @import("genz_options").generated_analysis;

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

        if (!generated) return @import("types/scratch_seed.zig").prepare(self, count);

        const plan_entry = @import("generated_type_scratch_plan");
        const bind_entry = @import("generated_type_scratch_bind");
        const PlanInput = std.meta.Child(plan_entry.Input);
        var fixed = std.heap.FixedBufferAllocator.init(&.{});

        const plan_input: PlanInput = .{
            .length = self.items.len,
            .count = count,
        };

        const plan = (zx.columns.invoke(plan_entry.executeValue, fixed.allocator(), &plan_input) catch unreachable) orelse return error.OutOfMemory;

        if (plan.cells != 0) {
            const cells = std.math.cast(usize, plan.cells) orelse return error.OutOfMemory;
            const next = try self.allocator.alloc(u32, cells);

            @memset(next[0..@intCast(plan.fill)], @backingInt(TypeScratch.unset));
            self.allocator.free(self.items);

            self.items = next;
        }

        const starts = bind_entry.executeValue(fixed.allocator(), plan.stride) catch unreachable;
        const words = self.items;
        const ids: []Id = @ptrCast(words);

        self.columns = .{
            .abi_types = ids[@intCast(starts.abi_types)..][0..count],
            .abi_layouts = ids[@intCast(starts.abi_layouts)..][0..count],
            .state_types = ids[@intCast(starts.state_types)..][0..count],
            .state_layouts = ids[@intCast(starts.state_layouts)..][0..count],
            .views = ids[@intCast(starts.views)..][0..count],
            .touched = words[@intCast(starts.touched)..][0..count],
        };

        return self.columns;
    }
    pub fn reset(self: *Self) void {
        if (!generated) return @import("types/scratch_seed.zig").reset(self);
        if (self.dirty == 0) return;

        const entry = @import("generated_type_scratch_reset");
        const Parameter = entry.Input;
        const Input = if (comptime @typeInfo(Parameter) == .pointer) std.meta.Child(Parameter) else Parameter;
        var fixed = std.heap.FixedBufferAllocator.init(&.{});

        const input: Input = .{
            .touched = self.columns.touched,
            .dirty = self.dirty,
        };

        const result = entry.executeValue(fixed.allocator(), if (comptime @typeInfo(Parameter) == .pointer) &input else input) catch unreachable;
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
        .ListElement => try @import("state_value/element_emission.zig").typeExpr(self, type_id),
        .IterationType => try @import("iteration_value/types.zig").get(self.iteration_resources.?.context, type_id),
        .IterationItem => try @import("iteration_value/types.zig").get(self.iteration_resources.?.context, self.program.typeOf(type_id).list),
        .Layout => try self.layoutExpr(type_id),
        .Type => try self.typeExpr(type_id),
        .ActiveIterationType => try @import("iteration_value/types.zig").get(self.iteration_value.?, type_id),
        inline else => |kind| try resource(
            self,
            type_id,
            @field(@import("state_value/element_emission.zig").StoredTable, @tagName(kind)),
        ),
    });
}

fn appendTypeRows(self: *Lower, declarations: ?*@import("../node/blocks.zig").DeclarationSequence.Output, comptime Output: type, output: anytype, fields: anytype, mode: module.Mode) Lower.Error!void {
    const zx = @import("zx");
    const node_view = @import("../node/view.zig");
    const Expressions = std.meta.Child(@FieldType(Output, "expressions"));
    const Definitions = std.meta.Child(@FieldType(Output, "definitions"));
    const expressions = zx.columns.view(Expressions, output.expressions);
    const definitions = zx.columns.view(Definitions, output.definitions);
    const combined = node_view.join(expressions, definitions);
    const Constants = std.meta.Child(@FieldType(Output, "declarations"));
    const constants = zx.columns.view(Constants, output.declarations);
    const nodes = self.builder.nodes;
    const start = nodes.declaration_rows.tags.items.len;

    switch (mode) {
        inline else => |selected| module.appendColumns(self.allocator, nodes, .{
            .expressions = combined,
            .statements = {},
            .fields = fields,
            .declarations = constants,
        }, .{
            .expressions = selected,
            .declarations = if (selected == .owned) .owned else .borrowed,
            .borrow_field_text = true,
        }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidAst => unreachable,
        },
    }

    if (declarations) |roots| try roots.spans.append(.{ .start = @intCast(start), .len = @intCast(constants.tags.len) });
}

fn buildStateTypes(self: *Lower, declarations: ?*@import("../node/blocks.zig").DeclarationSequence.Output, exported: bool) Lower.Error!void {
    const generated = @import("generated_state_types");
    const node_view = @import("../node/view.zig");
    const Input = std.meta.Child(generated.Input);
    const Output = std.meta.Child(@FieldType(std.meta.Child(generated.Output), "types"));
    const types = ir.TypeTable.borrow(std.meta.Child(@FieldType(Input, "types")), self.program.types);
    const allocator = self.allocator;

    const input: Input = .{
        .types = &types,
        .selected = self.state_plan.selected,
        .element_storage = self.state_plan.element_storage,
        .borrowed = self.state_plan.borrowed,
        .keys = std.mem.sliceAsBytes(self.state_plan.keys),
        .names = self.type_names,
        .abi_types = node_view.slice(@FieldType(Input, "abi_types"), @as([]const node.ExpressionId, self.abi_types)),
        .abi_layouts = node_view.slice(@FieldType(Input, "abi_layouts"), @as([]const node.ExpressionId, self.abi_layouts)),
        .base = @intCast(self.builder.nodes.expressions.tags.items.len),
        .field_base = @intCast(self.builder.nodes.field_columns.count()),
        .exported = exported,
    };

    const result = @import("zx").columns.invoke(generated.executeValue, allocator, &input) catch |err| switch (err) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => unreachable,
    };

    const output = result.types;

    if (!output.valid) return error.OutOfMemory;
    try appendTypeRows(self, declarations, Output, output, result.fields, .borrowed);

    self.state_types = try copyIds(allocator, output.values);
    self.state_layouts = try copyIds(allocator, output.layouts);
    self.view_types = try copyIds(allocator, output.views);
}

fn copyIds(allocator: std.mem.Allocator, source: []const u32) std.mem.Allocator.Error![]node.ExpressionId {
    return allocator.dupe(node.ExpressionId, @as([]const node.ExpressionId, @ptrCast(source)));
}
