const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const memory = zx.memory;
const FunctionImport = @import("function_import.zig");
const Signature = @import("source_signature.zig");
const Delivery = zx.facade.Operation(@import("generated_frontend_modules_facade"), "ProjectBindingDelivery", "project_binding_delivery");
pub const Request = @import("binding/input.zig");
pub const Members = ImportedMembers;
pub const Symbols = ImportedMembers.Symbols;
pub const Lists = Request.Lists;

pub fn deliver(allocator: std.mem.Allocator, temporary: std.mem.Allocator, item: anytype, symbols: *const Symbols, reporter: *zx.Reporter, lists: Lists) zx.Error!void {
    const Input = std.meta.Child(Delivery.Input);
    const Reexports = std.meta.Child(@typeInfo(@FieldType(Input, "reexports")).optional.child);
    const Facts = std.meta.Child(@FieldType(Reexports, "facts"));
    const Source = std.meta.Child(@FieldType(Facts, "members"));
    var names: @import("module_record.zig").ImportNames(std.meta.Child(@FieldType(Input, "names"))) = undefined;
    var functions: Request.MemberView(std.meta.Child(@typeInfo(@FieldType(Input, "members")).optional.child)) = undefined;
    var reexports: Request.MemberView(Source) = undefined;

    names.bind(item);

    if (lists.functions) |list| functions.bind(list.members);
    if (lists.reexports) |list| reexports.bind(list.bindings);

    const exports = ir.Export.borrowNames(symbols.exports);
    const alias_exports = ir.Export.borrowNames(lists.types.exports);
    const constants = memory.borrowTextColumn("name", symbols.constants);
    const member_names = symbols.functions.column();
    const signature_names = memory.borrowTextColumn("name", symbols.signatures);

    const input: Input = .{
        .request = null,
        .target = switch (symbols.target) {
            .source => .Source,
            .compiled => .Compiled,
            .native => .Native,
        },
        .kind = Request.importKind(item.kind),
        .reexport = item.exported,
        .wildcard = item.wildcard,
        .start = item.span.start,
        .end = item.span.end,
        .names = &names.view,
        .type_kinds = symbols.types.kinds,
        .exports = zx.columns.pointer(@FieldType(Input, "exports"), &exports),
        .alias_exports = zx.columns.pointer(@FieldType(Input, "alias_exports"), &alias_exports),
        .constants = zx.columns.pointer(@FieldType(Input, "constants"), &constants),
        .member_names = zx.columns.pointer(@FieldType(Input, "member_names"), &member_names),
        .default_name = symbols.functions.default,
        .signature_names = if (symbols.signatures.len == 0) null else zx.columns.pointer(@typeInfo(@FieldType(Input, "signature_names")).optional.child, &signature_names),
        .members = if (lists.functions != null) &functions.input else null,
        .reexports = if (lists.reexports) |list| &.{
            .signatures = list.signatures.len,
            .facts = &Signature.bindingFacts(Facts, &reexports.input, list.stores),
            .kinds = &Signature.kinds(std.meta.Child(@FieldType(Reexports, "kinds"))),
        } else null,
    };

    const result = Delivery.executeIn(temporary, &input) catch |err|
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

pub const ImportedMembers = struct {
    const Self = @This();
    const Function = @import("function_import.zig");
    const SignatureMember = Signature.Member;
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
            signatures: []const SignatureMember,
        } = .{ .functions = &.{} },
        pub fn count(self: Names) usize {
            return @as(usize, @intFromBool(self.default != null)) + switch (self.named) {
                inline else => |items| items.len,
            };
        }

        pub fn column(self: Names) @import("zx").memory.TextColumn {
            return switch (self.named) {
                inline else => |items| memory.borrowTextColumn("name", items),
            };
        }
    };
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
