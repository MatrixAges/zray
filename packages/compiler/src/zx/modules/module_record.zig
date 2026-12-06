const std = @import("std");
const zx = @import("zx");

pub const Target = struct {
    pub const Kind = enum(u8) { source, compiled, native, external, intrinsic };

    pub const Wire = union(Kind) {
        source: []const u8,
        compiled: @import("compiled.zig").Target,
        native,
        external,
        intrinsic,
    };
    kind: Kind,
    path: []const u8 = &.{},
    instance: []const u8 = &.{},
    member: []const u8 = &.{},
    pub fn from(value: Wire) Target {
        return switch (value) {
            .source => |path| .{ .kind = .source, .path = path },
            .compiled => |target| .{ .kind = .compiled, .path = target.artifact, .instance = target.instance, .member = target.name },
            .native, .external, .intrinsic => .{ .kind = std.meta.activeTag(value) },
        };
    }
    pub fn jsonStringify(self: Target, writer: anytype) !void {
        const wire: Wire = switch (self.kind) {
            .source => .{ .source = self.path },
            .compiled => .{ .compiled = .{ .instance = self.instance, .artifact = self.path, .name = self.member } },
            .native => .native,
            .external => .external,
            .intrinsic => .intrinsic,
        };

        try writer.write(wire);
    }

    pub fn jsonParse(allocator: std.mem.Allocator, source: anytype, options: std.json.ParseOptions) std.json.ParseError(@TypeOf(source.*))!Target {
        return from(try std.json.innerParse(Wire, allocator, source, options));
    }
};

pub const Reexports = struct { types: []const zx.ir.Export = &.{}, constants: []const zx.ir.Constant = &.{}, functions: []const @import("function_import.zig") = &.{} };

pub const Import = struct {
    kind: @FieldType(zx.ast.Import, "kind"),
    specifier: []const u8,
    identity: ?[]const u8 = null,
    names: []const []const u8,
    source_names: []const []const u8 = &.{},
    exported: bool = false,
    wildcard: bool = false,
    span: zx.Span,
    target: Target,
};

path: []const u8,
source_digest: [32]u8,
type_range: struct { start: usize, end: usize },
exports: []const zx.ir.Export,
constant_exports: []const zx.ir.Constant = &.{},
reexports: Reexports = .{},
constant_imports: []const zx.ir.Constant = &.{},
imports: []const Import,
type_imports: []const zx.ir.Export,
function_imports: []const @import("function_import.zig"),
body: union(enum) { types, entry, function: zx.ir.FunctionId },
own_function: ?zx.ir.FunctionId = null,
fn ptrOrVal(comptime T: type, value: anytype) T {
    return if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one) value else value.*;
}

/// Source targets borrow the normalized unit path held by the project arena.
pub fn copyImport(allocator: std.mem.Allocator, item: anytype, target: Target.Wire, identity: ?[]const u8) std.mem.Allocator.Error!Import {
    const rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "ModuleRecordImport", "module_record_import");
    const Input = rule.ValueInput;
    const destination = Target.from(target);

    var names: ImportNames(zx.facade.DerefOne(@FieldType(Input, "names"))) = undefined;

    names.bind(item);

    const target_view: zx.facade.DerefOne(@FieldType(Input, "target")) = .{ .path = destination.path, .instance = destination.instance, .member = destination.member };

    const input: Input = .{
        .names = ptrOrVal(@FieldType(Input, "names"), &names.view),
        .specifier = item.path,
        .identity = identity,
        .target = ptrOrVal(@FieldType(Input, "target"), &target_view),
        .compiled = destination.kind == .compiled,
    };

    const owned = zx.columns.invoke(rule.executeCanonical, allocator, &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        else => unreachable,
    };

    return .{
        .kind = item.kind,
        .exported = item.exported,
        .wildcard = item.wildcard,
        .span = item.span,
        .specifier = owned.specifier,
        .identity = owned.identity,
        .names = owned.locals,
        .source_names = owned.originals,
        .target = .{ .kind = destination.kind, .path = owned.path, .instance = owned.instance, .member = owned.member },
    };
}

pub const Columns = struct {
    const memory = zx.memory;

    specifier: memory.TextColumn,
    identity: memory.ReadColumn,
    target_kind: memory.ReadColumn,
    pub fn borrow(items: []const Import) Columns {
        return .{
            .specifier = memory.borrowTextColumn("specifier", items),
            .identity = memory.borrowReadColumn(?[]const u8, "identity", items),
            .target_kind = memory.borrowNestedColumn(Target.Kind, &.{ "target", "kind" }, items),
        };
    }

    pub fn view(self: *const Columns, comptime Header: type) Header {
        return .{
            .specifier = zx.columns.pointer(@FieldType(Header, "specifier"), &self.specifier),
            .identity = zx.columns.pointer(@FieldType(Header, "identity"), &self.identity),
            .target_kind = zx.columns.pointer(@FieldType(Header, "target_kind"), &self.target_kind),
            .count = self.specifier.count,
            .source_kind = @backingInt(Target.Kind.source),
            .native_kind = @backingInt(Target.Kind.native),
            .compiled_kind = @backingInt(Target.Kind.compiled),
        };
    }
};

pub fn ArtifactRows(comptime Shape: type) type {
    const Header = zx.facade.DerefOne(@FieldType(Shape, "header"));
    const paths = .{ .names = &.{"names"}, .source_names = &.{"source_names"}, .kind = &.{"kind"}, .exported = &.{"exported"}, .wildcard = &.{"wildcard"}, .start = &.{ "span", "start" }, .end = &.{ "span", "end" }, .path = &.{ "target", "path" }, .instance = &.{ "target", "instance" }, .member = &.{ "target", "member" } };
    const fields = @typeInfo(@TypeOf(paths)).@"struct".field_names;

    return struct {
        header: Columns,
        header_view: Header,
        columns: [fields.len]zx.memory.ReadColumn,
        input: Shape,
        pub fn bind(self: *@This(), imports: []const Import) void {
            self.header = Columns.borrow(imports);
            self.header_view = self.header.view(Header);
            self.input.header = ptrOrVal(@FieldType(Shape, "header"), &self.header_view);

            inline for (fields, &self.columns) |name, *column| {
                if (!@hasField(Shape, name)) continue;

                const path: []const []const u8 = @field(paths, name);
                const Field = zx.memory.columnFieldLayout(Import, path).type;

                column.* = zx.memory.borrowNestedColumn(Field, path, imports);

                @field(self.input, name) = zx.columns.pointer(@FieldType(Shape, name), @as(*const zx.memory.ReadColumn, column));
            }
        }
    };
}

pub fn materializedImports(allocator: std.mem.Allocator, rows: anytype) std.mem.Allocator.Error![]Import {
    const imports = try allocator.alloc(Import, rows.len);

    for (imports, rows) |*slot, row| {
        slot.* = .{
            .specifier = row.specifier,
            .identity = row.identity,
            .names = row.names,
            .source_names = row.source_names,
            .kind = @fromBackingInt(row.kind),
            .exported = row.exported,
            .wildcard = row.wildcard,
            .span = .{ .start = @intCast(row.start), .end = @intCast(row.end) },
            .target = .{ .kind = @fromBackingInt(row.target.kind), .path = row.target.path, .instance = row.target.instance, .member = row.target.member },
        };
    }

    return imports;
}

pub fn ImportNames(comptime View: type) type {
    const Native = zx.facade.DerefOne(@typeInfo(@FieldType(View, "native")).optional.child);
    const memory = zx.memory;

    return struct {
        columns: [4]memory.ReadColumn,
        native: Native,
        view: View,
        pub fn bind(self: *@This(), item: anytype) void {
            if (comptime @hasField(@TypeOf(item.header), "storage")) {
                const storage = item.header.storage;
                const row = storage.imports[item.index];
                const first: usize = @intCast(row.first);
                const count: usize = @intCast(row.count);
                self.view = .{ .source = item.header.source, .locals = zx.columns.slice(@FieldType(View, "locals"), storage.import_names[first..][0..count]), .originals = zx.columns.slice(@FieldType(View, "originals"), storage.import_sources[first..][0..count]), .count = count, .native = null };
            } else {
                const declaration = item.header.program.imports[item.index];
                const originals = if (declaration.source_names.len == 0) declaration.names else declaration.source_names;

                self.columns = .{ memory.borrowTextColumn("text", declaration.names), memory.borrowTextColumn("text", originals), memory.borrowNestedColumn(usize, &.{ "span", "start" }, originals), memory.borrowNestedColumn(usize, &.{ "span", "end" }, originals) };

                const columns: *const [4]memory.ReadColumn = &self.columns;
                self.native = zx.columns.view(Native, .{ .locals = &columns[0], .originals = &columns[1], .starts = &columns[2], .ends = &columns[3] });
                self.view = zx.columns.view(View, .{ .source = @as([]const u8, ""), .locals = @as(@FieldType(View, "locals"), &.{}), .originals = @as(@FieldType(View, "originals"), &.{}), .count = @as(u64, declaration.names.len), .native = @as(?*const Native, &self.native) });
            }
        }
    };
}
