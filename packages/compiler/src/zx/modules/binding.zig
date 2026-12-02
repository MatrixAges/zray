const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const memory = zx.memory;
const BindingContext = @import("binding.zig").ImportedMembers.Context;
const FunctionImport = @import("function_import.zig");
pub const Request = @import("binding/input.zig");
const Publisher = @import("binding/input.zig").Destinations;
const Reexports = @import("binding/input.zig").Reexports;
pub const Members = ImportedMembers;
pub const Symbols = ImportedMembers.Symbols;
const Selection = @import("binding.zig").ImportedMembers.Selection;
pub const selectSeed = @import("binding/seed.zig").select;

pub const Lists = struct {
    types: Publisher.TypeLists,
    functions: ?Publisher.FunctionList = null,
    reexports: ?Reexports.List = null,
};

pub fn deliver(allocator: std.mem.Allocator, temporary: std.mem.Allocator, item: anytype, symbols: *const Symbols, reporter: *zx.Reporter, lists: Lists) zx.Error!void {
    const rule = @import("generated_project_binding_delivery");
    const Input = std.meta.Child(rule.Input);
    var storage: Request.Storage = undefined;
    var publisher: Publisher.Publication = undefined;
    var reexports: Reexports = undefined;

    publisher.init(lists.types, lists.functions);

    if (lists.reexports) |list| reexports.init(list);

    const input: Input = .{
        .request = storage.init(item, symbols),
        .destinations = &publisher.destinations,
        .reexports = if (lists.reexports != null) &reexports.input else null,
    };

    const result = rule.executeIn(temporary, &input) catch |err|
        return bindingFailure(allocator, item.span, reporter, err);

    if (result.message.len != 0) return reporter.fail(
        .module,
        .{ .start = @intCast(result.start), .end = @intCast(result.end) },
        try allocator.dupe(u8, result.message),
    );

    if (result.aliases.len != 0) {
        try lists.types.aliases.ensureUnusedCapacity(allocator, result.aliases.len);

        for (result.aliases) |row| {
            lists.types.aliases.appendAssumeCapacity(.{
                .name = try allocator.dupe(u8, row.name),
                .type_id = @fromBackingInt(row.type_id),
            });
        }
    }

    if (result.constants.len != 0) {
        try lists.types.constants.ensureUnusedCapacity(allocator, result.constants.len);

        for (result.constants) |row| {
            var constant = lists.types.values[@intCast(row.index)];

            constant.name = try allocator.dupe(u8, row.name);

            if (constant.value == .string) constant.value.string = try allocator.dupe(u8, constant.value.string);

            lists.types.constants.appendAssumeCapacity(constant);
        }
    }

    if (lists.functions) |function_list| {
        if (result.functions.len != 0) {
            const namespace = if (result.functions[0].namespace) |text| try allocator.dupe(u8, text) else null;

            try function_list.imports.ensureUnusedCapacity(allocator, result.functions.len);

            for (result.functions) |row| {
                function_list.imports.appendAssumeCapacity(.{
                    .namespace = namespace,
                    .name = try allocator.dupe(u8, row.name),
                    .id = if (row.id) |id| @fromBackingInt(id) else null,
                    .input_type = if (row.input_type) |id| @fromBackingInt(id) else null,
                    .output_type = if (row.output_type) |id| @fromBackingInt(id) else null,
                    .intrinsic = if (row.intrinsic) |operation| @fromBackingInt(operation) else null,
                });
            }
        }
    }

    if (lists.reexports) |list| {
        if (result.reexports.len != 0) {
            try list.rows.ensureUnusedCapacity(list.backing, result.reexports.len);

            const first = list.rows.items.len;

            errdefer {
                for (list.rows.items[first..]) |row| allocator.free(row.name);

                list.rows.shrinkRetainingCapacity(first);
            }

            for (result.reexports) |row| {
                const name = try allocator.dupe(u8, row.name);

                if (row.source_row) |src| {
                    var member = list.signatures[@intCast(src)];

                    member.name = name;

                    list.rows.appendAssumeCapacity(member);
                } else {
                    list.rows.appendAssumeCapacity(.{
                        .name = name,
                        .kind = @fromBackingInt(row.kind),
                        .ports = .{
                            .input_type = @fromBackingInt(row.input_type),
                            .output_type = @fromBackingInt(row.output_type),
                        },
                        .has_store = row.has_store,
                    });
                }
            }
        }
    }
}

fn bindingFailure(allocator: std.mem.Allocator, span: zx.Span, reporter: *zx.Reporter, err: anyerror) zx.Error {
    if (err == error.OutOfMemory or err == error.Overflow) return error.OutOfMemory;

    const message = std.fmt.allocPrint(allocator, "internal compiler error: generated import binding failed with {s}", .{@errorName(err)}) catch return error.OutOfMemory;

    return reporter.fail(.contract, span, message);
}

pub fn applySeed(allocator: std.mem.Allocator, temporary: std.mem.Allocator, item: anytype, context: BindingContext, reporter: *zx.Reporter, aliases: *std.ArrayList(zx.ir.Export), imports: *std.ArrayList(FunctionImport), constants: *std.ArrayList(zx.ir.Constant)) zx.Error!void {
    const members: Members = .{ .default = if (context.default_member) |*member| member else null, .named = context.members };
    const functions = if (item.kind == .type_only) Members.Names{} else members.names();
    const symbols = Symbols{ .target = context.target, .types = context.types, .exports = context.exports, .constants = context.constant_exports, .functions = functions };
    const selected = try selectSeed(temporary, item, &symbols, reporter);

    try publishTypes(allocator, selected, context.exports, context.constant_exports, aliases, constants);
    try publishSeedFunctions(allocator, selected, members, imports, &.{}, false);
}

pub fn publishTypes(allocator: std.mem.Allocator, selected: Selection, exports: []const zx.ir.Export, values: []const zx.ir.Constant, aliases: *std.ArrayList(zx.ir.Export), constants: *std.ArrayList(zx.ir.Constant)) std.mem.Allocator.Error!void {
    try aliases.ensureUnusedCapacity(allocator, selected.aliases.names.len);

    for (selected.aliases.names, selected.aliases.indices) |name, index| {
        aliases.appendAssumeCapacity(.{ .name = try allocator.dupe(u8, name), .type_id = exports[@intCast(index)].type_id });
    }

    try constants.ensureUnusedCapacity(allocator, selected.constants.names.len);

    for (selected.constants.names, selected.constants.indices) |name, index| {
        var constant = values[@intCast(index)];

        constant.name = try allocator.dupe(u8, name);

        if (constant.value == .string) constant.value.string = try allocator.dupe(u8, constant.value.string);

        constants.appendAssumeCapacity(constant);
    }
}

pub fn publishSeedFunctions(allocator: std.mem.Allocator, selected: Selection, members: Members, imports: *std.ArrayList(FunctionImport), prefix: []const FunctionImport, preserve_namespace: bool) std.mem.Allocator.Error!void {
    const namespace = if (!preserve_namespace and selected.functions.names.len != 0 and selected.namespace != null) try allocator.dupe(u8, selected.namespace.?) else null;
    const count = std.math.add(usize, prefix.len, selected.functions.names.len) catch return error.OutOfMemory;

    try imports.ensureUnusedCapacity(allocator, count);

    imports.appendSliceAssumeCapacity(prefix);

    for (selected.functions.names, selected.functions.indices) |name, index| {
        var imported = members.at(@intCast(index)).*;

        imported.name = try allocator.dupe(u8, name);

        if (!preserve_namespace) imported.namespace = namespace;

        imports.appendAssumeCapacity(imported);
    }
}

pub const ImportedMembers = struct {
    const Self = @This();
    const Function = @import("function_import.zig");
    const Signature = @import("source_signature.zig").Member;

    default: ?*const Function = null,
    named: []const Function,
    pub fn names(self: Self) Names {
        return .{
            .default = if (self.default) |member| member.name else null,
            .named = .{ .functions = self.named },
        };
    }
    pub const Names = struct {
        default: ?[]const u8 = null,
        named: union(enum) {
            functions: []const Function,
            signatures: []const Signature,
        } = .{ .functions = &.{} },
        pub fn count(self: Names) usize {
            return @as(usize, @intFromBool(self.default != null)) + switch (self.named) {
                inline else => |items| items.len,
            };
        }

        pub fn at(self: Names, row: usize) []const u8 {
            if (row == 0) if (self.default) |name| return name;

            const index = row - @intFromBool(self.default != null);

            return switch (self.named) {
                inline else => |items| items[index].name,
            };
        }

        pub fn column(self: Names) @import("zx").memory.TextColumn {
            return switch (self.named) {
                inline else => |items| memory.borrowTextColumn("name", items),
            };
        }
    };
    pub fn at(self: Self, row: usize) *const Function {
        if (self.default) |member| return if (row == 0) member else &self.named[row - 1];

        return &self.named[row];
    }
    pub const Context = struct {
        target: enum { source, compiled, native },
        types: ir.TypeTable,
        exports: []const ir.Export,
        constant_exports: []const ir.Constant = &.{},
        members: []const Function,
        default_member: ?Function = null,
    };
    pub const Symbols = struct {
        target: @FieldType(Context, "target"),
        types: ir.TypeTable,
        exports: []const ir.Export,
        constants: []const ir.Constant,
        functions: Names = .{},
        signatures: []const @import("source_signature.zig").Member = &.{},
    };
    pub const Bindings = struct {
        names: []const []const u8,
        indices: []const u64,
    };
    pub const Selection = struct {
        aliases: Bindings,
        constants: Bindings,
        functions: Bindings,
        namespace: ?[]const u8,
    };
};
