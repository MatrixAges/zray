const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const memory = zx.memory;
const FunctionImport = @import("function_import.zig");
const Signature = @import("source_signature.zig");
const owner = @import("project.zig");
const Delivery = zx.facade.Operation(@import("generated_frontend_modules_facade"), "ProjectBindingDelivery", "project_binding_delivery");
pub const Target = enum { source, compiled, native };

fn ptrOrVal(comptime T: type, value: anytype) T {
    return if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one) value else value.*;
}

pub fn deliver(project: *owner.Project, active: *owner.LoadFrame, item: anytype, imported: owner.Imported, target: Target, signature: bool, exported: bool) zx.Error!void {
    const allocator = project.allocator;
    const temporary = project.bindingAllocator();
    const Input = Delivery.ValueInput;
    const Reexports = zx.facade.DerefOne(@typeInfo(@FieldType(Input, "reexports")).optional.child);
    const Facts = zx.facade.DerefOne(@FieldType(Reexports, "facts"));
    const Members = zx.facade.DerefOne(@typeInfo(@FieldType(Input, "members")).optional.child);
    const Named = zx.facade.DerefOne(@FieldType(Members, "named"));
    const Fallback = zx.facade.DerefOne(@typeInfo(@FieldType(Members, "fallback")).optional.child);
    var names: @import("module_record.zig").ImportNames(zx.facade.DerefOne(@FieldType(Input, "names"))) = undefined;

    names.bind(item);

    const ports = FunctionImport.Readable.borrowRows(imported.members);
    const named = ports.view(Named);
    const fallback: Fallback = if (imported.default_member) |*value| value.borrow(Fallback) else undefined;

    const member_view: Members = .{
        .named = ptrOrVal(@FieldType(Members, "named"), &named),
        .fallback = if (imported.default_member != null) ptrOrVal(@typeInfo(@FieldType(Members, "fallback")).optional.child, &fallback) else null,
    };

    const exports = ir.Export.borrowNames(imported.exports);
    const constants = memory.borrowTextColumn("name", imported.constant_exports);
    const member_names = memory.borrowTextColumn("name", imported.members);
    const signatures = if (signature) imported.signatures else &.{};
    const signature_names = memory.borrowTextColumn("name", signatures);
    const facts = try Signature.bindingFacts(Facts, temporary, &member_view, project.functions.stores.items);
    const kinds = Signature.kinds(zx.facade.DerefOne(@FieldType(Reexports, "kinds")));

    const reexports: ?Reexports = if (signature and exported) .{
        .signatures = signatures.len,
        .facts = ptrOrVal(@FieldType(Reexports, "facts"), &facts),
        .kinds = ptrOrVal(@FieldType(Reexports, "kinds"), &kinds),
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
        .names = ptrOrVal(@FieldType(Input, "names"), &names.view),
        .type_kinds = project.types.view().kinds,
        .exports = zx.columns.pointer(@FieldType(Input, "exports"), &exports),
        .constants = zx.columns.pointer(@FieldType(Input, "constants"), &constants),
        .member_names = zx.columns.pointer(@FieldType(Input, "member_names"), &member_names),
        .default_name = if (imported.default_member) |*member| member.name else null,
        .signature_names = if (signatures.len == 0) null else zx.columns.pointer(@typeInfo(@FieldType(Input, "signature_names")).optional.child, &signature_names),
        .members = if (signature) null else ptrOrVal(@typeInfo(@FieldType(Input, "members")).optional.child, &member_view),
        .reexports = if (reexports) |*value| ptrOrVal(@typeInfo(@FieldType(Input, "reexports")).optional.child, value) else null,
    };

    const result = Delivery.executeCanonical(temporary, input) catch |err| {
        if (err == error.OutOfMemory or err == error.Overflow) return error.OutOfMemory;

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
