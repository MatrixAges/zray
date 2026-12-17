const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const memory = zx.memory;
const FunctionImport = @import("function_import.zig");
const Signature = @import("source_signature.zig");
const owner = @import("project.zig");
const Delivery = zx.facade.Operation(@import("generated_frontend_modules_facade"), "ProjectBindingDelivery", "project_binding_delivery");

pub const Target = enum { source, compiled, native };

pub fn deliver(project: *owner.Project, active: *owner.LoadFrame, item: anytype, imported: owner.Imported, target: Target, signature: bool, exported: bool) zx.Error!void {
    const allocator = project.allocator;

    if (imported.generator_module) |gen_idx| {
        if (item.exported and (item.kind == .function or reexportsDefault(item))) {
            return project.reporter.fail(.module, item.span, "re-exporting a generator function is not supported");
        }

        if (item.kind == .function) {
            if (item.wildcard) return project.reporter.fail(.module, item.span, "namespace import of a generator module is not supported");
            if (item.nameCount() != 1) return project.reporter.fail(.module, item.span, "default generator import requires one binding");
            if (!signature) try active.generator_imports.append(allocator, .{ .name = try allocator.dupe(u8, item.nameAt(0).text), .module_idx = gen_idx });

            return;
        }
    }

    const temporary = project.bindingAllocator();
    const Input = Delivery.ValueInput;
    const Reexports = @typeInfo(@FieldType(Input, "reexports")).optional.child;
    const Facts = @FieldType(Reexports, "facts");
    const Members = @typeInfo(@FieldType(Input, "members")).optional.child;
    const Named = @FieldType(Members, "named");
    const Fallback = @typeInfo(@FieldType(Members, "fallback")).optional.child;
    var names: @import("module_record.zig").ImportNames(@FieldType(Input, "names")) = undefined;

    names.bind(item);

    const ports = FunctionImport.Readable.borrowRows(imported.members);
    const named = ports.view(Named);
    const fallback: ?Fallback = if (imported.default_member) |*value| value.borrow(Fallback) else null;

    const member_view: Members = .{
        .named = named,
        .fallback = fallback,
    };

    const exports = ir.Export.borrowNames(imported.exports);
    const constants = memory.borrowTextColumn("name", imported.constant_exports);
    const member_names = memory.borrowTextColumn("name", imported.members);
    const signatures = if (signature) imported.signatures else &.{};
    const signature_names = memory.borrowTextColumn("name", signatures);
    const facts = Signature.bindingFacts(Facts, member_view, project.functions.stores.items);
    const kinds = Signature.kinds(@FieldType(Reexports, "kinds"));

    const reexports: ?Reexports = if (signature and exported) .{
        .signatures = signatures.len,
        .facts = facts,
        .kinds = kinds,
    } else null;

    const input: Input = .{
        .target = switch (target) {
            .source => .Source,
            .compiled => .Compiled,
            .native => .Native,
        },
        .kind = switch (item.kind) {
            .function => .Function,
            .enumeration => .Enumeration,
            .type_only => .TypeOnly,
        },
        .reexport = item.exported,
        .wildcard = item.wildcard,
        .start = item.span.start,
        .end = item.span.end,
        .names = names.view,
        .type_kinds = project.types.view().kinds,
        .exports = zx.columns.pointer(@FieldType(Input, "exports"), &exports),
        .constants = zx.columns.pointer(@FieldType(Input, "constants"), &constants),
        .member_names = zx.columns.pointer(@FieldType(Input, "member_names"), &member_names),
        .default_name = if (imported.default_member) |*member| member.name else null,
        .signature_names = if (signatures.len == 0) null else zx.columns.pointer(@typeInfo(@FieldType(Input, "signature_names")).optional.child, &signature_names),
        .members = if (signature) null else member_view,
        .reexports = reexports,
    };

    const result = Delivery.executeCanonical(temporary, input) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        if (err == error.Overflow or err == error.IntegerOverflow or err == error.TableFull) return error.InternalOverflow;

        const message = std.fmt.allocPrint(allocator, "internal compiler error: generated import binding failed with {s}", .{@errorName(err)}) catch return error.OutOfMemory;

        return project.reporter.fail(.contract, item.span, message);
    };

    if (result.message.len != 0) return project.reporter.fail(
        .module,
        .{ .start = @intCast(result.start), .end = @intCast(result.end) },
        try allocator.dupe(u8, result.message),
    );

    const aliases = if (exported) &active.export_aliases else &active.aliases;

    if (result.aliases.len != 0) {
        try aliases.ensureUnusedCapacity(allocator, result.aliases.len);
        for (result.aliases) |row| aliases.appendAssumeCapacity(.{ .name = try allocator.dupe(u8, row.name), .type_id = @fromBackingInt(row.type_id) });
    }

    const constant_list = if (exported) &active.export_constants else &active.constant_imports;

    if (result.constants.len != 0) {
        try constant_list.ensureUnusedCapacity(allocator, result.constants.len);

        for (result.constants) |row| {
            var constant = imported.constant_exports[@intCast(row.index)];

            constant.name = try allocator.dupe(u8, row.name);

            if (constant.value == .string) constant.value.string = try allocator.dupe(u8, constant.value.string);

            constant_list.appendAssumeCapacity(constant);
        }
    }

    if (!signature and result.functions.len != 0) {
        const imports = if (exported) &active.export_functions else &active.imports;
        const namespace = if (result.functions[0].namespace) |text| try allocator.dupe(u8, text) else null;

        try imports.ensureUnusedCapacity(allocator, result.functions.len);

        for (result.functions) |row| {
            imports.appendAssumeCapacity(.{
                .namespace = namespace,
                .name = try allocator.dupe(u8, row.name),
                .id = if (row.id) |id| @fromBackingInt(id) else null,
                .input_type = if (row.input_type) |id| @fromBackingInt(id) else null,
                .output_type = if (row.output_type) |id| @fromBackingInt(id) else null,
                .intrinsic = if (row.intrinsic) |operation| @fromBackingInt(operation) else null,
            });
        }

        if (!exported and item.kind == .function and !item.wildcard and namespace == null) {
            if (result.functions[0].output_type) |out| try Cursor.importMethods(allocator, imports, project.types.view(), @fromBackingInt(out), imported.members);
        }
    }

    if (signature and exported and result.reexports.len != 0) {
        const rows = &active.signature_members;

        try rows.ensureUnusedCapacity(project.scratch(), result.reexports.len);

        const first = rows.items.len;

        errdefer {
            for (rows.items[first..]) |row| allocator.free(row.name);

            rows.shrinkRetainingCapacity(first);
        }

        for (result.reexports) |row| {
            const name = try allocator.dupe(u8, row.name);

            if (row.source_row) |src| {
                var member = signatures[@intCast(src)];

                member.name = name;

                rows.appendAssumeCapacity(member);
            } else {
                rows.appendAssumeCapacity(.{
                    .name = name,
                    .kind = @fromBackingInt(row.kind),
                    .ports = .{ .input_type = @fromBackingInt(row.input_type), .output_type = @fromBackingInt(row.output_type) },
                    .has_store = row.has_store,
                });
            }
        }
    }
}

fn reexportsDefault(item: anytype) bool {
    if (!item.exported) return false;

    if (comptime @hasField(@TypeOf(item.header), "storage")) {
        for (0..item.nameCount()) |k| {
            if (std.mem.eql(u8, item.header.importSourceAt(item.index, k).text, "default")) return true;
        }

        return false;
    }

    const declaration = item.header.program.imports[item.index];
    const originals = if (declaration.source_names.len == 0) declaration.names else declaration.source_names;

    for (originals) |orig| {
        if (std.mem.eql(u8, orig.text, "default")) return true;
    }

    return false;
}

pub const Cursor = struct {
    pub fn patch(table: *ir.TypeStorage, first: usize, from: u32, to: u32) void {
        const prefix = table.view().prefix(first);

        std.mem.replaceScalar(u32, table.children.items[prefix.children.len..], from, to);
        std.mem.replaceScalar(u32, table.field_types.items[prefix.field_types.len..], from, to);

        for (first..table.count()) |i| {
            if (table.kinds.items[i] == @backingInt(ir.TypeTable.Rows.Kind.optional) and table.first.items[i] == from) table.first.items[i] = to;
        }
    }

    pub fn resize(table: *ir.TypeStorage, to: u32, extra: u32) void {
        table.second.items[to] += extra;

        for (to + 1..table.count()) |i| switch (@as(ir.TypeTable.Rows.Kind, @fromBackingInt(table.kinds.items[i]))) {
            .object, .tagged_union => table.first.items[i] += extra,
            else => {},
        };
    }

    pub const remap = @import("project/execution/body.zig").remapCursor;
    pub const membersFor = @import("project/execution/body.zig").cursorMembers;
    pub const entry_error = "Cursor cannot be the top-level entry Output; consume it in a caller module";

    pub fn key(table: ir.TypeTable, output: ir.TypeId) ?[]const u8 {
        const value = table.get(output);

        if (value != .tagged_union) return null;

        const label = value.tagged_union.name;

        if (!std.mem.startsWith(u8, label, "$Cursor#")) return null;

        const end = if (std.mem.endsWith(u8, label, "#init")) label.len - "#init".len else label.len;

        return label["$Cursor#".len..end];
    }
    pub fn importMethods(allocator: std.mem.Allocator, imports: *std.ArrayList(FunctionImport), table: ir.TypeTable, output: ir.TypeId, members: []const FunctionImport) !void {
        const suffix = key(table, output) orelse return;

        for (members) |member| {
            if (!std.mem.eql(u8, member.name, "start") and !std.mem.eql(u8, member.name, "next")) continue;

            for (imports.items) |existing| {
                if (existing.id == member.id and std.mem.startsWith(u8, existing.name, "$cursor_")) break;
            } else {
                const name = try std.fmt.allocPrint(allocator, "$cursor_{s}#{s}", .{ member.name, suffix });

                try imports.append(allocator, .{ .name = name, .id = member.id, .input_type = member.input_type, .output_type = member.output_type });
            }
        }
    }
};
