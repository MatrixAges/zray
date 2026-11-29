const std = @import("std");
const ir = @import("zx").ir;
const node = @import("../../node.zig");
const Lower = @import("../lower.zig");

pub fn declarations(self: *Lower) Lower.Error![]const node.Declaration {
    var output: std.ArrayList(node.Declaration) = .empty;
    var modules: std.ArrayList(node.Declaration) = .empty;
    var layouts: std.ArrayList(node.Declaration) = .empty;
    var scoped = false;

    for (0..self.program.native_modules.count()) |module_row| {
        const module = self.program.native_modules.at(module_row);

        if (module.identity != null) scoped = true;
    }

    try @import("../types.zig").lower(self, &output, true);

    var seen: std.StringHashMapUnmanaged(void) = .empty;

    for (0..self.program.native_modules.count()) |module_row| {
        const module = self.program.native_modules.at(module_row);
        const entry = try seen.getOrPut(self.allocator, module.key());

        if (entry.found_existing) continue;

        var names: std.StringHashMapUnmanaged(void) = .empty;
        var members: std.ArrayList(node.Declaration) = .empty;
        var storage: std.ArrayList(node.Declaration) = .empty;

        for (0..self.program.native_modules.count()) |implementation_row| {
            const implementation = self.program.native_modules.at(implementation_row);

            if (!std.mem.eql(u8, implementation.key(), module.key())) continue;

            for (0..implementation.types.count()) |binding_index| {
                const binding = implementation.types.at(binding_index);
                const name = try names.getOrPut(self.allocator, binding.name);

                if (name.found_existing) continue;

                try members.append(self.allocator, .{ .constant = .{
                    .name = binding.name,
                    .value = try self.typeExpr(binding.type_id),
                    .exported = true,
                } });

                try storage.append(self.allocator, .{ .constant = .{
                    .name = binding.name,
                    .value = try self.layoutExpr(binding.type_id),
                    .exported = true,
                } });
            }
        }

        for (0..self.program.functions.count()) |function_row| {
            const function = self.program.functions.at(function_row);
            const external = function.external orelse continue;
            const implementation = self.program.native_modules.at(@backingInt(external.module));

            if (!std.mem.eql(u8, implementation.key(), module.key())) continue;

            const name = try names.getOrPut(self.allocator, external.exportName());

            if (name.found_existing) continue;

            const signature = try self.allocator.alloc(node.Declaration, 4);
            signature[0] = .{ .constant = .{ .name = "Input", .value = try self.typeExpr(function.input_type), .exported = true } };
            signature[1] = .{ .constant = .{ .name = "Output", .value = try self.typeExpr(function.output_type), .exported = true } };
            signature[2] = .{ .constant = .{ .name = "InputValue", .value = try self.layoutExpr(function.input_type), .exported = true } };
            signature[3] = .{ .constant = .{ .name = "OutputValue", .value = try self.layoutExpr(function.output_type), .exported = true } };

            try members.append(self.allocator, .{ .constant = .{
                .name = external.exportName(),
                .value = try self.builder.expression(.{ .namespace_type = signature }),
                .exported = true,
            } });
        }

        try modules.append(self.allocator, .{ .constant = .{
            .name = module.key(),
            .value = try self.builder.expression(.{ .namespace_type = try members.toOwnedSlice(self.allocator) }),
            .exported = true,
        } });

        try layouts.append(self.allocator, .{ .constant = .{
            .name = module.key(),
            .value = try self.builder.expression(.{ .namespace_type = try storage.toOwnedSlice(self.allocator) }),
            .exported = true,
        } });
    }

    try output.append(self.allocator, .{ .constant = .{
        .name = if (scoped) "native_by_identity" else "native",
        .value = try self.builder.expression(.{ .namespace_type = try modules.toOwnedSlice(self.allocator) }),
        .exported = true,
    } });

    try output.append(self.allocator, .{ .constant = .{
        .name = if (scoped) "layouts_by_identity" else "layouts",
        .value = try self.builder.expression(.{ .namespace_type = try layouts.toOwnedSlice(self.allocator) }),
        .exported = true,
    } });

    return output.toOwnedSlice(self.allocator);
}

/// The value layouts of a file that declares its own types; files importing the shared bundle build them on use.
pub fn stateTypes(self: *Lower, output: ?*@import("../../node/blocks.zig").DeclarationSequence.Output, exported: bool) Lower.Error!void {
    self.state_types = try self.allocator.dupe(node.ExpressionId, self.types);
    self.state_layouts = try self.allocator.dupe(node.ExpressionId, self.layouts);
    self.view_types = try self.allocator.dupe(node.ExpressionId, self.types);

    var declared: std.StringHashMapUnmanaged(void) = .empty;

    for (0..self.program.types.count()) |index| {
        const value = self.program.types.at(index);

        if (value == .optional) {
            self.state_types[index] = try self.builder.expression(.{ .optional_type = self.state_types[@backingInt(value.optional)] });
            self.state_layouts[index] = self.state_types[index];
            self.view_types[index] = if (self.view_types[@backingInt(value.optional)] == self.state_types[@backingInt(value.optional)]) self.state_types[index] else try self.builder.expression(.{ .optional_type = self.view_types[@backingInt(value.optional)] });

            continue;
        }

        if (!self.state_plan.selected[index]) continue;

        const id: ir.TypeId = @fromBackingInt(@intCast(index));
        const base = if (self.type_names) |names| names[index] else try std.fmt.allocPrint(self.allocator, "zx_type_{d}", .{index});
        const name = try self.state_plan.name(self.allocator, id, base);

        const selected = blk: {
            const definition = switch (value) {
                .list => |child| try @import("../state_value/list_seed.zig").definition(self, id, child),
                .object => |fields| object: {
                    const items = try self.allocator.alloc(node.Field, fields.len + 1);

                    for (0..fields.len, items[0..fields.len]) |view_index, *item| {
                        const field = fields.at(view_index);

                        item.* = .{ .name = field.name, .value = self.state_types[@backingInt(field.type_id)] };
                    }

                    items[fields.len] = .{
                        .name = try @import("../state_value/conversion.zig").Origin.name(self, id),
                        .value = try self.builder.expression(.{ .optional_type = self.abi_types[index] }),
                        .default_value = try self.builder.expression(.null_value),
                    };

                    break :object try self.builder.expression(.{ .struct_type = items });
                },
                .tuple => |children| tuple: {
                    const items = try self.allocator.alloc(node.ExpressionId, children.len + 1);

                    for (0..children.len, items[0..children.len]) |item_index, *item| {
                        const child = children.at(item_index);
                        item.* = self.state_types[@backingInt(child)];
                    }

                    items[children.len] = try self.builder.expression(.{ .optional_type = self.abi_types[index] });

                    break :tuple try self.builder.expression(.{ .tuple_type = items });
                },
                else => unreachable,
            };

            if (!(try declared.getOrPut(self.allocator, name)).found_existing) try output.?.append(self.allocator, .{ .constant = .{ .name = name, .value = definition, .exported = exported } });

            break :blk try self.builder.identifier(name);
        };

        self.state_types[index] = if (self.state_plan.referenced(id)) try self.builder.expression(.{ .const_pointer = selected }) else selected;
        self.state_layouts[index] = selected;

        if (value == .list and @import("../state_value/element_emission.zig").Elements.inlineStored(self, id) and self.program.typeOf(value.list) == .object) {
            self.view_types[index] = try self.builder.expression(.{ .const_slice = self.abi_layouts[@backingInt(value.list)] });
        }

        if (value == .object or value == .tuple) {
            const changed = self.state_plan.referenced(id) or switch (value) {
                .object => |fields| changed: {
                    for (0..fields.len) |field_index| {
                        const child = @backingInt(fields.at(field_index).type_id);

                        if (self.view_types[child] != self.state_types[child]) break :changed true;
                    }

                    break :changed false;
                },
                .tuple => |children| changed: {
                    for (0..children.len) |child_index| {
                        const child = @backingInt(children.at(child_index));

                        if (self.view_types[child] != self.state_types[child]) break :changed true;
                    }

                    break :changed false;
                },
                else => unreachable,
            };

            const definition = if (!changed) selected else switch (value) {
                .object => |fields| object: {
                    const items = try self.allocator.alloc(node.Field, fields.len + 1);

                    for (items[0..fields.len], 0..) |*item, field_index| {
                        const field = fields.at(field_index);

                        item.* = .{ .name = field.name, .value = self.view_types[@backingInt(field.type_id)] };
                    }

                    items[fields.len] = .{ .name = try @import("../state_value/conversion.zig").Origin.name(self, id), .value = try self.builder.expression(.{ .optional_type = self.abi_types[index] }), .default_value = try self.builder.expression(.null_value) };

                    break :object try self.builder.expression(.{ .struct_type = items });
                },
                .tuple => |children| tuple: {
                    const items = try self.allocator.alloc(node.ExpressionId, children.len + 1);

                    for (items[0..children.len], 0..) |*item, child_index| item.* = self.view_types[@backingInt(children.at(child_index))];

                    items[children.len] = try self.builder.expression(.{ .optional_type = self.abi_types[index] });

                    break :tuple try self.builder.expression(.{ .tuple_type = items });
                },
                else => unreachable,
            };

            const view_name = try std.fmt.allocPrint(self.allocator, "view_{s}", .{name});

            if (!(try declared.getOrPut(self.allocator, view_name)).found_existing) try output.?.append(self.allocator, .{ .constant = .{ .name = view_name, .value = definition, .exported = exported } });

            self.view_types[index] = if (changed) try self.builder.identifier(view_name) else selected;
        }
    }
}
