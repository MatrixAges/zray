const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const memory = zx.memory;
const binding = @import("../binding.zig");
const FunctionImport = @import("../function_import.zig");
const Signature = @import("../source_signature.zig");
const Names = @import("../module_record.zig").ImportNames;
const delivery = zx.facade.Operation(@import("generated_frontend_modules_facade"), "ProjectBindingDelivery", "project_binding_delivery");
pub const Input = @typeInfo(@FieldType(std.meta.Child(delivery.Input), "request")).optional.child;
const Record = std.meta.Child(Input);
const Public = std.meta.Child(@FieldType(Record, "members"));
const Exports = std.meta.Child(@FieldType(Record, "exports"));

pub const Lists = struct {
    types: struct {
        exports: []const ir.Export,
        values: []const ir.Constant,
        aliases: *std.ArrayList(ir.Export),
        constants: *std.ArrayList(ir.Constant),
    },
    functions: ?struct { members: binding.ImportedMembers, imports: *std.ArrayList(FunctionImport) } = null,
    reexports: ?struct {
        signatures: []const Signature.Member,
        bindings: binding.ImportedMembers,
        stores: []const *const ir.StoreTable,
        rows: *std.ArrayList(Signature.Member),
        backing: std.mem.Allocator,
    } = null,
};

// Mixed RX/ZX builds borrow this selection request as part of a larger batch.
pub const Storage = struct {
    input: Record,
    names: Names(std.meta.Child(@FieldType(Record, "names"))),
    export_rows: memory.NamedRows,
    exports: Exports,
    text: [3]memory.TextColumn,
    constants: Public,
    members: Public,
    signatures: Public,
    pub fn init(self: *Storage, item: anytype, symbols: *const binding.Symbols) Input {
        self.names.bind(item);

        self.export_rows = ir.Export.borrowNames(symbols.exports);
        self.exports = .{ .rows = zx.columns.pointer(@FieldType(Exports, "rows"), @as(*const memory.NamedRows, &self.export_rows)), .length = self.export_rows.count };
        self.text = .{ memory.borrowTextColumn("name", symbols.constants), symbols.functions.column(), memory.borrowTextColumn("name", symbols.signatures) };

        const texts: *const [3]memory.TextColumn = &self.text;

        self.constants = namesView(&texts[0], null);
        self.members = namesView(&texts[1], symbols.functions.default);
        self.signatures = namesView(&texts[2], null);

        self.input = .{
            .target = switch (symbols.target) {
                .source => .Source,
                .compiled => .Compiled,
                .native => .Native,
            },
            .kind = importKind(item.kind),
            .reexport = item.exported,
            .wildcard = item.wildcard,
            .start = item.span.start,
            .end = item.span.end,
            .names = &self.names.view,
            .type_kinds = symbols.types.kinds,
            .exports = &self.exports,
            .constants = &self.constants,
            .members = &self.members,
            .signatures = if (symbols.signatures.len != 0) &self.signatures else null,
        };

        return &self.input;
    }

    pub fn importNames(self: *Storage, item: anytype) std.meta.Child(@FieldType(Record, "names")) {
        self.names.bind(item);

        return self.names.view;
    }
    fn namesView(column: *const memory.TextColumn, default: ?[]const u8) Public {
        return .{
            .rows = zx.columns.pointer(@FieldType(Public, "rows"), column),
            .length = column.count + @intFromBool(default != null),
            .default_name = default,
        };
    }
};

pub fn importKind(kind: @FieldType(zx.ast.Import, "kind")) @FieldType(Record, "kind") {
    return switch (kind) {
        .function => .Function,
        .enumeration => .Enumeration,
        .type_only => .TypeOnly,
    };
}

pub fn MemberView(comptime Source: type) type {
    const Named = std.meta.Child(@FieldType(Source, "named"));
    const Fallback = std.meta.Child(@typeInfo(@FieldType(Source, "fallback")).optional.child);

    return struct {
        ports: FunctionImport.Readable,
        named: Named,
        fallback: Fallback,
        input: Source,
        pub fn bind(self: *@This(), members: binding.ImportedMembers) void {
            self.ports = FunctionImport.Readable.borrowRows(members.named);
            self.named = self.ports.view(Named);

            if (members.default) |value| self.fallback = value.borrow(Fallback);

            self.input = .{ .named = &self.named, .fallback = if (members.default != null) &self.fallback else null };
        }
    };
}
