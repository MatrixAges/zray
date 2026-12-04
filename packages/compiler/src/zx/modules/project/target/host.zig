const std = @import("std");
const builtin = @import("builtin");
const zx = @import("zx");
const paths = Paths;
const scopes = @import("../../package_scope.zig");
const intrinsic = @import("../../function_import.zig").Intrinsic.specifier;
const source_index = @import("../../source_index.zig");
const compiled = @import("../../compiled.zig");

pub const PackageMatch = struct { first: ?usize = null, duplicate: bool = false };
pub const Target = union(enum) { source: []const u8, compiled: compiled.Target };
pub const Resolved = struct { target: Target, source_row: ?usize = null };
pub const Route = @FieldType(Specifier.Classification, "route");
pub const Scope = @import("../../package_scope.zig").ImportScope;

pub const Memory = struct {
    source: std.mem.Allocator,
    compiled: std.mem.Allocator,
};

pub fn classify(path: []const u8) Route {
    return Specifier.lookup(path).route;
}

pub fn resolvePath(allocator: std.mem.Allocator, from: []const u8, path: []const u8, root: []const u8, reporter: *zx.Reporter, span: zx.Span) zx.Error![]const u8 {
    const result = try resolveFile(allocator, from, path, root, null, .{ .scopes = &.{}, .owner = null }, false, false, reporter, span);

    return result.target.source;
}

pub fn resolve(allocator: std.mem.Allocator, from: []const u8, path: []const u8, route: Route, options: anytype, reporter: *zx.Reporter, span: zx.Span) zx.Error!Target {
    if (route == .Invalid) return reporter.fail(.module, span, "invalid or unknown import specifier");

    return resolveScoped(.{ .source = allocator, .compiled = allocator }, from, path, route, options, Scope.init(options.package_scopes, from), null, reporter, span);
}

pub fn resolveScoped(memory: Memory, from: []const u8, path: []const u8, route: Route, options: anytype, scope: Scope, matched_package: ?PackageMatch, reporter: *zx.Reporter, span: zx.Span) zx.Error!Target {
    return (try resolveIndexed(memory, from, path, route, options, scope, matched_package, reporter, span)).target;
}

pub fn resolveIndexed(memory: Memory, from: []const u8, path: []const u8, route: Route, options: anytype, scope: Scope, matched_package: ?PackageMatch, reporter: *zx.Reporter, span: zx.Span) zx.Error!Resolved {
    if (route == .Invalid) return reporter.fail(.module, span, "invalid or unknown import specifier");
    if (route != .File) try scope.checkOwner(reporter, span);

    const allow_rx = std.mem.endsWith(u8, from, ".rx");

    switch (route) {
        .File => {
            const allocator = memory.source;
            const root = scope.root(options.root_dir);

            return resolveFile(allocator, from, path, root, options.source_index, scope, allow_rx, true, reporter, span);
        },
        .Package => return .{ .target = try resolvePackage(memory, options.root_dir, scope.dependencies(options.packages), path, matched_package, allow_rx, reporter, span) },
        .Intrinsic, .Interface => return reporter.fail(.module, span, "native and standard imports must use the interface registry"),
        .Invalid => unreachable,
    }
}

pub fn checkImportDirection(allow_rx: bool, target: []const u8, reporter: *zx.Reporter, span: zx.Span) zx.Error!void {
    const rule = zx.facade.OperationWith(@import("generated_frontend_modules_facade"), "ProjectImportDirection", "project_import_direction", .{ .wrap_out = true });
    const input: std.meta.Child(rule.Input) = .{ .path = target, .allow_rx = allow_rx };
    var buffer: [2048]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);
    const issue = zx.columns.invoke(rule.executeIn, scratch.allocator(), &input) catch unreachable;

    if (issue) |message| return reporter.fail(.module, span, message);

    return;
}

fn resolveFile(allocator: std.mem.Allocator, from: []const u8, path: []const u8, root: []const u8, index: ?*const source_index.Map, scope: Scope, allow_rx: bool, check_direction: bool, reporter: *zx.Reporter, span: zx.Span) zx.Error!Resolved {
    const rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "ProjectFileResolution", "project_file_resolution");
    var view: FileView(std.meta.Child(rule.Input)) = undefined;

    view.bind(.{ .from = from, .path = path, .root = root, .table = index orelse &source_index.Map.empty, .scope = scope, .allow_rx = allow_rx, .check_direction = check_direction });

    const selected = rule.executeIn(allocator, &view.input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.WriteFailed => return error.OutOfMemory,
        else => unreachable,
    };

    if (selected.discarded) |discarded| allocator.free(discarded);

    errdefer if (selected.path.len != 0) allocator.free(selected.path);

    if (selected.issue) |issue| return reporter.fail(.module, span, issue);

    return .{ .target = .{ .source = selected.path }, .source_row = if (selected.row) |value| @intCast(value) else null };
}

pub fn FileView(comptime Input: type) type {
    return struct {
        const Fields = struct {
            from: []const u8,
            path: []const u8,
            root: []const u8,
            table: *const source_index.Map,
            scope: Scope,
            allow_rx: bool,
            check_direction: bool,
        };

        const Roots = std.meta.Child(@FieldType(Input, "roots"));
        const Index = std.meta.Child(@FieldType(Input, "index"));

        input: Input,
        roots: Roots,
        paths: zx.memory.TextColumn,
        index: Index,
        pub fn bind(view: *@This(), fields: Fields) void {
            view.paths = zx.memory.borrowTextColumn("root", fields.scope.scopes);
            view.roots = .{ .items = @ptrCast(&view.paths), .length = view.paths.count };
            view.index = .{ .keys = fields.table.keys, .buckets = @ptrCast(&fields.table.buckets), .capacity = fields.table.buckets.len };

            view.input = .{
                .path = fields.path,
                .from = fields.from,
                .root = fields.root,
                .windows_basename = if (builtin.os.tag == .windows) std.fs.path.basename(fields.path) else null,
                .allow_rx = fields.allow_rx,
                .check_direction = fields.check_direction,
                .roots = &view.roots,
                .owner = fields.scope.owner,
                .windows = builtin.os.tag == .windows,
                .index = &view.index,
            };
        }
    };
}

fn resolvePackage(memory: Memory, root: []const u8, packages: []const scopes.Package, name: []const u8, matched: ?PackageMatch, allow_rx: bool, reporter: *zx.Reporter, span: zx.Span) zx.Error!Target {
    const rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "ProjectPackageAdmission", "project_package_admission");
    const Input = std.meta.Child(rule.Input);

    const selected: PackageMatch = matched orelse blk: {
        const names = zx.memory.borrowTextColumn("specifier", packages);
        var buffer: [1024]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);

        const found = zx.columns.invoke(rule.executeIn, scratch.allocator(), &Input{
            .present = false,
            .missing_owner = false,
            .entry = "",
            .members = null,
            .duplicate = false,
            .allow_rx = allow_rx,
            .root = root,
            .lookup = &.{ .specifiers = &.{ .items = @ptrCast(&names), .length = names.count }, .name = name, .check_duplicates = true },
        }) catch unreachable;

        if (found.issue) |issue| return reporter.fail(.module, span, issue);

        break :blk .{ .first = @intCast(found.selected.?), .duplicate = false };
    };

    const package = if (selected.first) |index| &packages[index] else null;
    const compiled_target = if (package) |value| value.compiled else null;
    const allocator = if (compiled_target != null) memory.compiled else memory.source;

    const input: Input = .{
        .present = package != null,
        .missing_owner = false,
        .entry = if (package) |value| value.entry else "",
        .members = if (compiled_target) |value| &.{
            .instance = value.instance,
            .artifact = value.artifact,
            .name = value.name,
        } else null,
        .duplicate = selected.duplicate,
        .allow_rx = allow_rx,
        .root = root,
        .lookup = null,
    };

    const result = zx.columns.invoke(rule.executeIn, allocator, &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        else => unreachable,
    };

    if (result.issue) |issue| return reporter.fail(.module, span, issue);

    errdefer allocator.free(result.path);

    const library = result.compiled orelse return .{ .source = result.path };
    const instance = try allocator.dupe(u8, library.instance);

    errdefer allocator.free(instance);

    return .{ .compiled = .{ .artifact = library.artifact, .instance = instance, .name = try allocator.dupe(u8, library.name) } };
}

pub const Specifier = struct {
    const rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "Specifier", "specifier");
    const Result = @typeInfo(@TypeOf(rule.executeIn(undefined, undefined))).error_union.payload;
    const Classification = if (@typeInfo(Result) == .pointer) std.meta.Child(Result) else Result;
    pub const Kind = enum { file, package, zig, c, standard, legacy_library };

    fn lookup(path: []const u8) Classification {
        var buffer: [2048]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);
        const output = rule.executeIn(scratch.allocator(), path) catch unreachable;

        return if (@typeInfo(@TypeOf(output)) == .pointer) output.* else output;
    }
    pub fn classify(specifier: []const u8) error{InvalidSpecifier}!Kind {
        return switch (lookup(specifier).kind) {
            .File => .file,
            .Package => .package,
            .Zig => .zig,
            .C => .c,
            .Standard => .standard,
            .LegacyLibrary => .legacy_library,
            .Invalid => error.InvalidSpecifier,
        };
    }
};

pub const Paths = struct {
    const path_rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "ModulePath", "module_path");
    const Input = std.meta.Child(path_rule.Input);
    const Execution = @TypeOf(path_rule.executeIn(undefined, undefined));
    const Result = @typeInfo(Execution).error_union.payload;
    const Output = if (@typeInfo(Result) == .pointer) std.meta.Child(Result) else Result;

    fn inspect(allocator: std.mem.Allocator, input: Input) @typeInfo(Execution).error_union.error_set!Output {
        const result = try zx.columns.invoke(path_rule.executeIn, allocator, &input);

        return if (@typeInfo(Result) == .pointer) result.* else result;
    }
    fn metadata(action: @FieldType(Input, "action"), path: []const u8, basename: []const u8) Output {
        var buffer: [2048]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);

        return inspect(scratch.allocator(), .{ .action = action, .path = path, .basename = basename, .rx = false }) catch unreachable;
    }
    pub fn callMember(reference: []const u8) ?[]const u8 {
        const name = std.fs.path.basename(reference);
        const action = metadata(.Member, reference, name);

        return if (action.member) |offset| name[@intCast(offset)..] else null;
    }
};
