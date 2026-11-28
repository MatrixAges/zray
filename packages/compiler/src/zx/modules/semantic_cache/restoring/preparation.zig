const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Artifact = @import("../../artifact.zig");
const FunctionImport = @import("../../function_import.zig");
const names = @import("../../../ir/canonical/validation/names/view.zig");
const Preflight = @import("preparation.zig").AdmissionView;
const generated = @import("generated_semantic_restore");
const Transaction = std.meta.Child(@FieldType(std.meta.Child(generated.Input), "planning"));
const Input = std.meta.Child(@FieldType(Transaction, "rebind"));
const TypeRequest = std.meta.Child(@FieldType(Transaction, "types"));
const Aliases = std.meta.Child(@FieldType(Input, "aliases"));
const Bindings = std.meta.Child(@FieldType(Input, "bindings"));
const BindingColumns = std.meta.Child(@FieldType(Bindings, "previous"));
const Signatures = std.meta.Child(@FieldType(Input, "signatures"));
const Modules = std.meta.Child(@FieldType(Input, "modules"));
const Origins = @import("../../nominal_origins.zig");
const Merge = std.meta.Child(@FieldType(TypeRequest, "merge"));
const Table = std.meta.Child(@FieldType(Merge, "source"));
const Nominal = std.meta.Child(@FieldType(Merge, "origins"));
const Constants = std.meta.Child(@typeInfo(@FieldType(TypeRequest, "current_constants")).optional.child);
const marshal = @import("../../../analysis/constants/input.zig").marshal;
const scalar_rows = @import("../../../analysis/type_table.zig").scalar_rows;

pub fn execute(frame: *@import("run.zig").Frame) Artifact.Error!@import("../restore.zig").Restored {
    const temporary = frame.workspace;
    const module = frame.module;
    const current = frame.current;
    const decoded = frame.decoded;
    const current_types = current.types.view();
    const source = ir.TypeTable.borrow(Table, module.types);
    const destination = ir.TypeTable.borrow(Table, current_types);
    const scalars = ir.TypeTable.borrow(Table, scalar_rows);
    const empty = ir.TypeTable.borrow(Table, .{});
    const origins = Origins.Table.borrow(Nominal, module.nominal_types);
    const base_origins = Origins.Table.borrow(Nominal, current.origins.items.view());

    const merge: Merge = .{
        .source = &source,
        .origins = &origins,
        .names = module.nominal_types.names,
        .base_origins = &base_origins,
    };

    const types_request: TypeRequest = .{
        .merge = &merge,
        .current_types = &destination,
        .scalar_types = &scalars,
        .empty = &empty,
        .current_constants = try marshal(Constants, temporary, current.constant_imports),
        .cached_constants = try marshal(Constants, temporary, module.constant_imports),
        .cached_exports = if (decoded) null else try marshal(Constants, temporary, module.constant_exports),
        .scalar_count = scalar_rows.count(),
        .maximum_count = std.math.maxInt(u32),
        .decoded = decoded,
    };

    const SignatureTable = std.meta.Child(@FieldType(Signatures, "previous"));
    const NativeTable = std.meta.Child(@FieldType(Modules, "previous"));
    const previous_signatures = ir.SignatureTable.borrow(SignatureTable, &module.functions);
    const current_signatures = ir.SignatureTable.borrow(SignatureTable, current.functions);
    const previous_modules = zx.columns.columns(NativeTable, module.native_modules);
    const current_modules = zx.columns.columns(NativeTable, current.native_modules);
    const AliasRows = std.meta.Child(@FieldType(Aliases, "previous"));
    const previous_aliases = names.borrow(module.type_imports);
    const current_aliases = names.borrow(current.aliases);
    const previous_names = names.view(AliasRows, &previous_aliases);
    const current_names = names.view(AliasRows, &current_aliases);
    const old_imports = FunctionImport.borrowColumns(module.function_imports);
    const new_imports = FunctionImport.borrowColumns(current.imports);
    const old_members = FunctionImport.borrowColumns(module.members);
    const new_members = FunctionImport.borrowColumns(current.members);

    const input: Input = .{
        .aliases = &.{ .previous = &previous_names, .current = &current_names },
        .modules = &.{ .previous = &previous_modules, .current = &current_modules },
        .bindings = &.{ .previous = &old_imports.bind(BindingColumns), .current = &new_imports.bind(BindingColumns) },
        .members = &.{ .previous = &old_members.bind(BindingColumns), .current = &new_members.bind(BindingColumns) },
        .signatures = &.{ .previous = &previous_signatures, .current = &current_signatures },
        .has_body = module.function != null,
        .linked_count = current.functions.count(),
    };

    var preflight: Preflight = undefined;

    preflight.init(module, current, decoded, &previous_modules, &current_modules);

    const transaction: Transaction = .{
        .preflight = &preflight.input,
        .types = &types_request,
        .rebind = &input,
    };

    return frame.execute(&transaction);
}

pub const AdmissionView = struct {
    const Current = @import("../restore.zig").Current;
    const Record = @import("../../module_record.zig");
    const RecordColumns = @import("../../module_record.zig").Columns;
    const AdmissionInput = std.meta.Child(@FieldType(Transaction, "preflight"));
    const CachedModules = std.meta.Child(@FieldType(AdmissionInput, "cached_modules"));
    const AdmissionSignatures = std.meta.Child(@FieldType(AdmissionInput, "signatures"));
    const Dependencies = std.meta.Child(@FieldType(AdmissionInput, "dependencies"));
    const Columns = std.meta.Child(@FieldType(Dependencies, "previous"));
    const Header = std.meta.Child(@FieldType(Columns, "header"));
    const Control = std.meta.Child(@typeInfo(@FieldType(AdmissionInput, "control")).optional.child);

    control: Control,
    signatures: AdmissionSignatures,
    previous: Rows,
    incoming: Rows,
    previous_header: Header,
    incoming_header: Header,
    previous_rows: Columns,
    incoming_rows: Columns,
    dependencies: Dependencies,
    input: AdmissionInput,
    const Self = @This();

    pub fn init(self: *Self, module: *const Artifact.Module, current: *const Current, decoded: bool, previous_modules: anytype, current_modules: anytype) void {
        const unchecked = if (decoded) null else if (module.function) |*value| value else null;

        if (unchecked) |value| {
            self.control = .{
                .control = zx.columns.pointer(@FieldType(Control, "control"), value.body.control),
                .root = if (value.body.root) |root| @backingInt(root) else null,
            };
        }

        self.previous = .borrow(module.dependencies);
        self.incoming = .borrow(current.dependencies);
        self.previous_header = self.previous.header.view(Header);
        self.incoming_header = self.incoming.header.view(Header);
        self.previous_rows = self.previous.view(&self.previous_header);
        self.incoming_rows = self.incoming.view(&self.incoming_header);
        self.dependencies = .{ .previous = &self.previous_rows, .current = &self.incoming_rows };
        self.signatures = ir.SignatureTable.borrow(AdmissionSignatures, &module.functions);

        self.input = .{
            .signatures = &self.signatures,
            .cached_modules = zx.columns.pointer(*const CachedModules, previous_modules),
            .current_modules = zx.columns.pointer(*const CachedModules, current_modules),
            .types = module.type_imports.len,
            .current_types = current.aliases.len,
            .functions = module.function_imports.len,
            .current_functions = current.imports.len,
            .constants = module.constant_imports.len,
            .current_constants = current.constant_imports.len,
            .members = module.members.len,
            .current_members = current.members.len,
            .decoded = decoded,
            .verified_native = current.verified.native,
            .dependencies = &self.dependencies,
            .control = if (unchecked != null) &self.control else null,
        };
    }

    const Rows = struct {
        header: RecordColumns,
        names: zx.memory.ReadColumn,
        source_names: zx.memory.ReadColumn,
        kind: zx.memory.ReadColumn,
        exported: zx.memory.ReadColumn,
        wildcard: zx.memory.ReadColumn,
        path: zx.memory.TextColumn,
        instance: zx.memory.TextColumn,
        member: zx.memory.TextColumn,
        fn borrow(items: []const Record.Import) Rows {
            const memory = zx.memory;

            return .{
                .header = .borrow(items),
                .names = memory.borrowReadColumn([]const []const u8, "names", items),
                .source_names = memory.borrowReadColumn([]const []const u8, "source_names", items),
                .kind = memory.borrowReadColumn(@FieldType(Record.Import, "kind"), "kind", items),
                .exported = memory.borrowReadColumn(bool, "exported", items),
                .wildcard = memory.borrowReadColumn(bool, "wildcard", items),
                .path = memory.borrowNestedColumn([]const u8, &.{ "target", "path" }, items),
                .instance = memory.borrowNestedColumn([]const u8, &.{ "target", "instance" }, items),
                .member = memory.borrowNestedColumn([]const u8, &.{ "target", "member" }, items),
            };
        }
        fn view(self: *const Rows, header: *const Header) Columns {
            return .{
                .header = header,
                .names = @ptrCast(&self.names),
                .source_names = @ptrCast(&self.source_names),
                .kind = @ptrCast(&self.kind),
                .exported = @ptrCast(&self.exported),
                .wildcard = @ptrCast(&self.wildcard),
                .path = @ptrCast(&self.path),
                .instance = @ptrCast(&self.instance),
                .member = @ptrCast(&self.member),
            };
        }
    };
};
