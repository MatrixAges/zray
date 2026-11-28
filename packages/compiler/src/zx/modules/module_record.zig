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
    if (comptime @import("parser_options").generated_parser and @hasField(@TypeOf(item.header), "storage")) {
        const rule = @import("generated_module_record_import");
        const storage = item.header.storage;
        const row = storage.imports[item.index];
        const first: usize = @intCast(row.first);
        const count: usize = @intCast(row.count);
        const Input = std.meta.Child(rule.Input);
        const Names = std.meta.Child(@FieldType(Input, "names"));
        const destination = Target.from(target);

        const input: Input = .{
            .names = &.{
                .source = item.header.source,
                .locals = zx.columns.slice(@FieldType(Names, "locals"), storage.import_names[first..][0..count]),
                .originals = zx.columns.slice(@FieldType(Names, "originals"), storage.import_sources[first..][0..count]),
            },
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
            .source_kind = @intFromEnum(Target.Kind.source),
            .native_kind = @intFromEnum(Target.Kind.native),
            .compiled_kind = @intFromEnum(Target.Kind.compiled),
        };
    }
};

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
