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
        .mut_masks = zx.columns.pointer(@typeInfo(@FieldType(Members, "mut_masks")).optional.child, &ports.mut_mask),
    };

    const exports = ir.Export.borrowNames(imported.exports);
    const constants = memory.borrowTextColumn("name", imported.constant_exports);
    const member_names = memory.borrowTextColumn("name", imported.members);
    const signatures = if (signature) imported.signatures else &.{};
    const signature_names = memory.borrowTextColumn("name", signatures);
    const facts = Signature.bindingFacts(Facts, member_view, project.functions.stores.items);
    const kinds = Signature.kinds(@FieldType(Reexports, "kinds"));

    const reexports: ?Reexports = if (signature) .{
        .signatures = signatures.len,
        .facts = facts,
        .kinds = kinds,
    } else null;

    const type_view = project.types.view();
    const type_labels = memory.borrowTextSlice(type_view.labels);
    const ExistingImports = @typeInfo(@FieldType(Input, "existing_imports")).optional.child;
    const want_existing = !signature and !item.wildcard;
    const existing_list = if (exported) active.export_functions.items else active.imports.items;
    const existing_ids = if (want_existing) memory.borrowOptionalU32Column("id", existing_list) else undefined;
    const existing_names = if (want_existing) memory.borrowTextColumn("name", existing_list) else undefined;

    const existing_imports: ?ExistingImports = if (want_existing) .{
        .ids = zx.columns.pointer(@FieldType(ExistingImports, "ids"), &existing_ids),
        .names = zx.columns.pointer(@FieldType(ExistingImports, "names"), &existing_names),
        .count = existing_list.len,
    } else null;

    const gen_export_names = memory.borrowTextColumn("name", imported.generator_exports);

    const gen_export_modules = if (imported.generator_exports.len == 0)
        @as([]const u32, &.{})

    else blk: {
        const mods = try temporary.alloc(u32, imported.generator_exports.len);

        for (imported.generator_exports, mods) |g, *slot| slot.* = g.module_idx;

        break :blk mods;
    };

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
        .type_kinds = type_view.kinds,
        .type_firsts = type_view.first,
        .exports = zx.columns.pointer(@FieldType(Input, "exports"), &exports),
        .constants = zx.columns.pointer(@FieldType(Input, "constants"), &constants),
        .member_names = zx.columns.pointer(@FieldType(Input, "member_names"), &member_names),
        .default_name = if (imported.default_member) |*member| member.name else null,
        .signature_names = if (signatures.len == 0) null else zx.columns.pointer(@typeInfo(@FieldType(Input, "signature_names")).optional.child, &signature_names),
        .members = if (signature and target == .source) null else member_view,
        .reexports = reexports,
        .generator_module = if (imported.generator_module) |gen_idx| gen_idx else null,
        .generator_export_names = if (imported.generator_exports.len == 0) null else zx.columns.pointer(@typeInfo(@FieldType(Input, "generator_export_names")).optional.child, &gen_export_names),
        .generator_export_modules = gen_export_modules,
        .type_labels = zx.columns.pointer(@FieldType(Input, "type_labels"), &type_labels),
        .existing_imports = existing_imports,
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

    if (result.generator_imports.len != 0) {
        if (!signature or exported) {
            const gen_list = if (exported) &active.export_generators else &active.generator_imports;

            try gen_list.ensureUnusedCapacity(allocator, result.generator_imports.len);

            for (result.generator_imports) |gen_imp| {
                gen_list.appendAssumeCapacity(.{ .name = try allocator.dupe(u8, gen_imp.name), .module_idx = @intCast(gen_imp.module_idx) });
            }
        }
    }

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
            constant.value = try constant.value.clone(allocator);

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
                .mut_mask = row.mut_mask orelse 0,
                .intrinsic = if (row.intrinsic) |operation| @fromBackingInt(operation) else null,
            });
        }
    }

    if (signature and result.reexports.len != 0) {
        const rows = if (exported) &active.signature_members else &active.signature_imports;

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
                    .ports = .{ .input_type = @fromBackingInt(row.input_type), .output_type = @fromBackingInt(row.output_type), .mut_mask = row.mut_mask },
                    .has_store = row.has_store,
                });
            }
        }
    }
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
    fn isCursorCompanion(member_name: []const u8, base: []const u8, prefix: []const u8, suffix: []const u8) bool {
        if (std.mem.eql(u8, member_name, base)) return true;

        return member_name.len == prefix.len + suffix.len and
            std.mem.startsWith(u8, member_name, prefix) and
            std.mem.endsWith(u8, member_name, suffix);
    }

    pub fn importMethods(allocator: std.mem.Allocator, imports: *std.ArrayList(FunctionImport), table: ir.TypeTable, output: ir.TypeId, members: []const FunctionImport) !void {
        const suffix = key(table, output) orelse return;

        for (members) |member| {
            const base: []const u8 = if (isCursorCompanion(member.name, "start", "$cursor_start#", suffix))
                "start"

            else if (isCursorCompanion(member.name, "next", "$cursor_next#", suffix))
                "next"
            else
                continue;

            for (imports.items) |existing| {
                if (existing.id == member.id and std.mem.startsWith(u8, existing.name, "$cursor_")) break;
            } else {
                const name = try std.fmt.allocPrint(allocator, "$cursor_{s}#{s}", .{ base, suffix });

                try imports.append(allocator, .{ .name = name, .id = member.id, .input_type = member.input_type, .output_type = member.output_type });
            }
        }
    }
};
