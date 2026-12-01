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
/// Source targets borrow the normalized unit path held by the project arena.
pub fn copyImport(allocator: std.mem.Allocator, item: anytype, target: Target.Wire, identity: ?[]const u8) std.mem.Allocator.Error!Import {
    if (comptime @import("parser_options").generated_parser) {
        const rule = @import("generated_module_record_import");
        const Input = std.meta.Child(rule.Input);
        const destination = Target.from(target);
        var names_storage: @import("binding/input.zig").Storage = undefined;
        const names = names_storage.importNames(item);

        const input: Input = .{
            .names = zx.columns.pointer(@FieldType(Input, "names"), &names),
            .specifier = item.path,
            .identity = identity,
            .target = &.{ .path = destination.path, .instance = destination.instance, .member = destination.member },
            .compiled = destination.kind == .compiled,
        };

        const owned = zx.columns.invoke(rule.executeValue, allocator, &input) catch |err| switch (@as(anyerror, err)) {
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

    const names = try @import("module_record.zig").SeedNames.own(allocator, item, identity);

    return .{
        .kind = item.kind,
        .exported = item.exported,
        .wildcard = item.wildcard,
        .source_names = names.originals,
        .specifier = names.specifier,
        .identity = names.identity,
        .names = names.locals,
        .span = item.span,
        .target = .from(switch (target) {
            .compiled => |value| .{ .compiled = try @import("compiled.zig").copyTarget(allocator, value) },
            else => target,
        }),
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
            .specifier = @ptrCast(&self.specifier),
            .identity = @ptrCast(&self.identity),
            .target_kind = @ptrCast(&self.target_kind),
            .count = self.specifier.count,
            .source_kind = @backingInt(Target.Kind.source),
            .native_kind = @backingInt(Target.Kind.native),
            .compiled_kind = @backingInt(Target.Kind.compiled),
        };
    }
};

pub fn ArtifactRows(comptime Shape: type) type {
    const Header = std.meta.Child(@FieldType(Shape, "header"));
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
            self.input.header = &self.header_view;

            inline for (fields, &self.columns) |name, *column| {
                if (!@hasField(Shape, name)) continue;

                const path: []const []const u8 = @field(paths, name);
                const Field = zx.memory.columnFieldLayout(Import, path).type;

                column.* = zx.memory.borrowNestedColumn(Field, path, imports);

                @field(self.input, name) = @ptrCast(column);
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

pub const SeedNames = struct {
    const OwnedNames = struct {
        locals: []const []const u8,
        originals: []const []const u8 = &.{},
        specifier: []const u8,
        identity: ?[]const u8 = null,
    };
    pub fn own(allocator: std.mem.Allocator, item: anytype, identity: ?[]const u8) std.mem.Allocator.Error!OwnedNames {
        const locals = try allocator.alloc([]const u8, item.nameCount());

        for (locals, 0..) |*owned, index| owned.* = try allocator.dupe(u8, item.nameAt(index).text);

        var originals: ?[][]const u8 = null;

        for (locals, 0..) |local, index| {
            const original = item.sourceAt(index).text;

            if (originals == null and !std.mem.eql(u8, local, original)) {
                originals = try allocator.alloc([]const u8, locals.len);

                @memcpy(originals.?[0..index], locals[0..index]);
            }

            if (originals) |values| values[index] = if (std.mem.eql(u8, local, original)) local else try allocator.dupe(u8, original);
        }

        return .{ .locals = locals, .originals = originals orelse &.{}, .specifier = try allocator.dupe(u8, item.path), .identity = if (identity) |name| try allocator.dupe(u8, name) else null };
    }
};
