const std = @import("std");
const builtin = @import("builtin");
const zx = @import("zx");
const scopes = @import("../../package_scope.zig");
const source_index = @import("../../source_index.zig");
const compiled = @import("../../compiled.zig");

pub const PackageMatch = struct { first: ?usize = null, duplicate: bool = false };
pub const LocalPrefix = struct { name: []const u8, target: []const u8 };
pub const LocalPrefixIssue = struct { message: []const u8, bad_index: usize };
pub const Target = union(enum) { source: []const u8, compiled: compiled.Target };
pub const Resolved = struct { target: Target, source_row: ?usize = null };
pub const Route = @FieldType(Specifier.Classification, "route");
pub const Scope = @import("../../package_scope.zig").ImportScope;
pub const Memory = struct { source: std.mem.Allocator, compiled: std.mem.Allocator };

pub fn classify(path: []const u8) Route {
    return Specifier.lookup(path).route;
}

pub fn resolvePath(allocator: std.mem.Allocator, from: []const u8, path: []const u8, root: []const u8, reporter: *zx.Reporter, span: zx.Span) zx.Error![]const u8 {
    return (try resolveFile(allocator, from, path, root, null, .{ .scopes = &.{}, .owner = null }, &.{}, false, false, reporter, span)).target.source;
}

pub fn resolve(allocator: std.mem.Allocator, from: []const u8, path: []const u8, route: Route, options: anytype, reporter: *zx.Reporter, span: zx.Span) zx.Error!Target {
    return (try resolveIndexed(.{ .source = allocator, .compiled = allocator }, from, path, route, options, Scope.init(options.package_scopes, from), null, reporter, span)).target;
}

pub fn resolveScoped(memory: Memory, from: []const u8, path: []const u8, route: Route, options: anytype, scope: Scope, matched_package: ?PackageMatch, reporter: *zx.Reporter, span: zx.Span) zx.Error!Target {
    return (try resolveIndexed(memory, from, path, route, options, scope, matched_package, reporter, span)).target;
}

pub fn resolveIndexed(memory: Memory, from: []const u8, path: []const u8, route: Route, options: anytype, scope: Scope, matched_package: ?PackageMatch, reporter: *zx.Reporter, span: zx.Span) zx.Error!Resolved {
    if (route == .Invalid) return reporter.fail(.module, span, "invalid or unknown import specifier");
    if (route != .File) try scope.checkOwner(reporter, span);

    const allow_rx = std.mem.endsWith(u8, from, ".rx");

    return switch (route) {
        .File => resolveFile(memory.source, from, path, options.aliasRoot(from, scope.root(options.root_dir)), options.source_index, scope, options.path_prefixes, allow_rx, true, reporter, span),
        .Package => resolvePackage(memory, options, scope.dependencies(options.packages), scope.scopes.len == 0, path, matched_package, allow_rx, reporter, span),
        .Interface => if (@import("../../standard_sources.zig").isSourceStandard(path))
            resolvePackage(memory, options, scope.dependencies(options.packages), scope.scopes.len == 0, path, matched_package, allow_rx, reporter, span)
        else
            reporter.fail(.module, span, "native and standard imports must use the interface registry"),
        .Intrinsic => reporter.fail(.module, span, "native and standard imports must use the interface registry"),
        .Invalid => unreachable,
    };
}

pub fn checkImportDirection(allow_rx: bool, target: []const u8, reporter: *zx.Reporter, span: zx.Span) zx.Error!void {
    const rule = zx.facade.OperationWith(@import("generated_frontend_modules_facade"), "ProjectImportDirection", "project_import_direction", .{ .wrap_out = true });
    const input: rule.ValueInput = .{ .path = target, .allow_rx = allow_rx };
    var buffer: [2048]u8 = undefined;
    var scratch = std.heap.FixedBufferAllocator.init(&buffer);

    if (zx.columns.invoke(rule.executeCanonical, scratch.allocator(), &input) catch unreachable) |message| return reporter.fail(.module, span, message);
}

fn resolveFile(allocator: std.mem.Allocator, from: []const u8, path: []const u8, root: []const u8, index: ?*const source_index.Map, scope: Scope, path_prefixes: []const scopes.PathPrefix, allow_rx: bool, check_direction: bool, reporter: *zx.Reporter, span: zx.Span) zx.Error!Resolved {
    const rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "ProjectFileResolution", "project_file_resolution");
    var view: FileView(rule.ValueInput) = undefined;

    view.bind(.{ .from = from, .path = path, .root = root, .table = index orelse &source_index.Map.empty, .scope = scope, .path_prefixes = path_prefixes, .allow_rx = allow_rx, .check_direction = check_direction });

    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const selected = rule.executeCanonical(arena.allocator(), view.input) catch |err| return if (err == error.OutOfMemory or err == error.WriteFailed) error.OutOfMemory else unreachable;

    if (selected.issue) |issue| return reporter.failOwned(allocator, .module, span, issue);

    return .{ .target = .{ .source = try allocator.dupe(u8, selected.path) }, .source_row = if (selected.row) |value| @intCast(value) else null };
}

pub fn FileView(comptime Input: type) type {
    return struct {
        const Fields = struct { from: []const u8, path: []const u8, root: []const u8, table: *const source_index.Map, scope: Scope, path_prefixes: []const scopes.PathPrefix = &.{}, allow_rx: bool, check_direction: bool };
        const Roots = @FieldType(Input, "roots");
        const Index = @FieldType(Input, "index");
        const Buckets = @FieldType(Index, "buckets");
        const PathPrefixSlice = @typeInfo(@FieldType(Input, "path_prefixes")).optional.child;
        input: Input,
        roots: Roots,
        paths: zx.memory.TextColumn,
        buckets: Buckets,
        index: Index,
        pub fn bind(view: *@This(), fields: Fields) void {
            view.paths = zx.memory.borrowTextColumn("root", fields.scope.scopes);
            view.roots = .{ .items = zx.columns.pointer(@FieldType(Roots, "items"), @as(*const zx.memory.TextColumn, &view.paths)), .length = view.paths.count };
            view.buckets = .{ .values = fields.table.buckets };
            view.index = .{ .keys = fields.table.keys, .buckets = view.buckets, .capacity = fields.table.buckets.len };

            view.input = .{
                .path = fields.path,
                .from = fields.from,
                .root = fields.root,
                .windows_basename = if (builtin.os.tag == .windows) std.fs.path.basename(fields.path) else null,
                .allow_rx = fields.allow_rx,
                .check_direction = fields.check_direction,
                .path_prefixes = zx.columns.view(PathPrefixSlice, fields.scope.pathPrefixes(fields.path_prefixes)),
                .roots = view.roots,
                .owner = fields.scope.owner,
                .windows = builtin.os.tag == .windows,
                .index = view.index,
            };
        }
    };
}

fn matchesAliasPrefix(prefixes: []const []const u8, name: []const u8) bool {
    for (prefixes) |raw| {
        const prefix = std.mem.trimEnd(u8, raw, "/");

        if (prefix.len != 0 and name.len > prefix.len + 1 and name[prefix.len] == '/' and std.mem.startsWith(u8, name, prefix)) {
            return true;
        }
    }

    return false;
}

fn resolveConventionPackage(allocator: std.mem.Allocator, root_dir: []const u8, prefixes: []const []const u8, index: ?*const source_index.Map, name: []const u8, allow_rx: bool) zx.Error!?Resolved {
    if (!matchesAliasPrefix(prefixes, name)) return null;

    const base = if (root_dir.len == 0 or std.mem.eql(u8, root_dir, "."))
        try allocator.dupe(u8, name)
    else
        try std.fs.path.resolve(allocator, &.{ root_dir, name });

    defer allocator.free(base);

    const suffixes: []const []const u8 = if (allow_rx)
        &.{ ".zx", "/index.zx", ".rx", "/index.rx" }

    else
        &.{ ".zx", "/index.zx" };

    if (index) |map| {
        for (suffixes) |suffix| {
            const candidate = try std.mem.concat(allocator, u8, &.{ base, suffix });

            if (map.get(candidate)) |row| {
                return .{ .target = .{ .source = candidate }, .source_row = row };
            }

            allocator.free(candidate);
        }

        return null;
    }

    return .{ .target = .{ .source = try std.mem.concat(allocator, u8, &.{ base, ".zx" }) }, .source_row = null };
}

fn resolvePackage(memory: Memory, options: anytype, packages: []const scopes.Package, unscoped: bool, name: []const u8, matched: ?PackageMatch, allow_rx: bool, reporter: *zx.Reporter, span: zx.Span) zx.Error!Resolved {
    const rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "ProjectPackageAdmission", "project_package_admission");
    const Input = rule.ValueInput;

    const selected: PackageMatch = matched orelse blk: {
        if (packages.len == 0) break :blk .{};

        const select_rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "ProjectPackageSelect", "project_package_select");
        const names = zx.memory.borrowTextColumn("specifier", packages);
        const Lookup = select_rule.ValueInput;
        const Specifiers = @FieldType(Lookup, "specifiers");
        const specifiers: Specifiers = .{ .items = zx.columns.pointer(@FieldType(Specifiers, "items"), &names), .length = names.count };
        const lookup: Lookup = .{ .specifiers = specifiers, .name = name, .check_duplicates = true };
        var buffer: [1024]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);
        const found = zx.columns.invoke(select_rule.executeCanonical, scratch.allocator(), &lookup) catch unreachable;

        break :blk .{ .first = if (found.first) |index| @intCast(index) else null, .duplicate = found.duplicate };
    };

    if (selected.first == null and !selected.duplicate and unscoped and options.alias_roots.len != 0) {
        if (try resolveConventionPackage(memory.source, options.root_dir, options.alias_roots, options.source_index, name, allow_rx)) |convention| {
            return convention;
        }
    }

    const package = if (selected.first) |index| &packages[index] else null;
    const compiled_target = if (package) |value| value.compiled else null;
    const allocator = if (compiled_target != null) memory.compiled else memory.source;
    const Members = @typeInfo(@FieldType(Input, "members")).optional.child;
    const members_view: ?Members = if (compiled_target) |value| .{ .instance = value.instance, .artifact = value.artifact, .name = value.name } else null;

    const input: Input = .{
        .present = package != null,
        .missing_owner = false,
        .entry = if (package) |value| value.entry else "",
        .members = members_view,
        .duplicate = selected.duplicate,
        .allow_rx = allow_rx,
        .root = options.root_dir,
        .lookup = null,
    };

    const result = zx.columns.invoke(rule.executeCanonical, allocator, &input) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else unreachable;

    if (result.issue) |issue| return reporter.fail(.module, span, issue);

    errdefer allocator.free(result.path);

    const library = result.compiled orelse return .{ .target = .{ .source = result.path } };
    const instance = try allocator.dupe(u8, library.instance);

    errdefer allocator.free(instance);

    return .{ .target = .{ .compiled = .{ .artifact = library.artifact, .instance = instance, .name = try allocator.dupe(u8, library.name) } } };
}

pub const Specifier = struct {
    const rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "Specifier", "specifier");
    const Classification = rule.ValueOutput;
    pub const Kind = enum { file, package, zig, c, standard, legacy_library };

    fn lookup(path: []const u8) Classification {
        var buffer: [2048]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);

        return rule.executeCanonical(scratch.allocator(), path) catch unreachable;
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

pub fn findLocalPrefixIssue(allocator: std.mem.Allocator, local_prefixes: []const LocalPrefix, pkg_prefixes: []const scopes.PathPrefix) std.mem.Allocator.Error!?LocalPrefixIssue {
    if (local_prefixes.len == 0) return null;

    const rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "ExpandLocalPrefix", "expand_local_prefix");
    const Input = rule.ValueInput;
    const LocalPrefixSlice = @FieldType(Input, "local_prefixes");
    const PkgPrefixSlice = @FieldType(Input, "pkg_prefixes");
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const outcome = rule.executeCanonical(arena.allocator(), .{
        .mode = .Validate,
        .path = "",
        .local_prefixes = zx.columns.view(LocalPrefixSlice, local_prefixes),
        .pkg_prefixes = zx.columns.view(PkgPrefixSlice, pkg_prefixes),
    }) catch |err| return if (err == error.OutOfMemory or err == error.WriteFailed) error.OutOfMemory else unreachable;

    if (outcome.kind != .Invalid) return null;

    return .{
        .message = try allocator.dupe(u8, outcome.issue.?),
        .bad_index = if (outcome.bad_index) |idx| @intCast(idx) else 0,
    };
}

pub fn validateLocalPrefixesWithSpans(allocator: std.mem.Allocator, local_prefixes: []const LocalPrefix, spans: []const zx.Span, pkg_prefixes: []const scopes.PathPrefix, reporter: *zx.Reporter, fallback_span: zx.Span) zx.Error!void {
    const issue = (try findLocalPrefixIssue(allocator, local_prefixes, pkg_prefixes)) orelse return;

    defer allocator.free(issue.message);

    const span = if (issue.bad_index < spans.len) spans[issue.bad_index] else fallback_span;

    return reporter.failOwned(allocator, .module, span, issue.message);
}

pub fn validateLocalPrefixes(allocator: std.mem.Allocator, local_prefixes: []const LocalPrefix, pkg_prefixes: []const scopes.PathPrefix, reporter: *zx.Reporter, span: zx.Span) zx.Error!void {
    return validateLocalPrefixesWithSpans(allocator, local_prefixes, &.{}, pkg_prefixes, reporter, span);
}

pub fn expandLocalPrefix(allocator: std.mem.Allocator, path: []const u8, local_prefixes: []const LocalPrefix, reporter: *zx.Reporter, span: zx.Span) zx.Error![]const u8 {
    if (local_prefixes.len == 0 or path.len < 3 or path[0] != '@') return path;

    const rule = zx.facade.Operation(@import("generated_frontend_modules_facade"), "ExpandLocalPrefix", "expand_local_prefix");
    const Input = rule.ValueInput;
    const LocalPrefixSlice = @FieldType(Input, "local_prefixes");
    const PkgPrefixSlice = @FieldType(Input, "pkg_prefixes");
    const empty_pkg: []const scopes.PathPrefix = &.{};
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const outcome = rule.executeCanonical(arena.allocator(), .{
        .mode = .Expand,
        .path = path,
        .local_prefixes = zx.columns.view(LocalPrefixSlice, local_prefixes),
        .pkg_prefixes = zx.columns.view(PkgPrefixSlice, empty_pkg),
    }) catch |err| return if (err == error.OutOfMemory or err == error.WriteFailed) error.OutOfMemory else unreachable;

    if (outcome.issue) |issue| return reporter.failOwned(allocator, .module, span, issue);
    if (outcome.kind == .Expanded) return try allocator.dupe(u8, outcome.path);

    return path;
}
