const std = @import("std");
const builtin = @import("builtin");
const zx = @import("zx");
const paths = Paths;
const scopes = @import("../../package_scope.zig");
const intrinsic = @import("../../function_import.zig").Intrinsic.specifier;
const source_index = @import("../../source_index.zig");
const compiled = @import("../../compiled.zig");
const registry = @import("registry.zig");
const enabled = @import("parser_options").generated_parser;
pub const Target = union(enum) { source: []const u8, compiled: compiled.Target };
pub const Resolved = struct { target: Target, source_row: ?usize = null };
pub const SourceSelection = struct { path: []const u8, row: ?usize = null };
pub const Route = if (enabled) @FieldType(Specifier.Classification, "route") else enum { File, Package, Intrinsic, Interface, Invalid };
pub const Scope = @import("../../package_scope.zig").ImportScope;

pub const Memory = struct {
    source: std.mem.Allocator,
    compiled: std.mem.Allocator,
};

const SeedFilePlan = struct {
    kind: enum { Relative, Root, Extension, Invalid },
    prefix: u64,
    path: []const u8,
    suffix: []const u8,
    directory: bool,
    rx: bool,
};

const ResolvedFile = struct { path: []const u8, fallback: bool };
const SeedShape = enum { Source, Compiled, InvalidSource, InvalidCompiled, Duplicate };

pub fn classify(path: []const u8) Route {
    if (comptime enabled) return Specifier.lookup(path).route;

    return switch (Specifier.classify(path) catch return .Invalid) {
        .file => .File,
        .package => .Package,
        else => if (std.mem.eql(u8, path, intrinsic)) .Intrinsic else .Interface,
    };
}

pub fn resolvePath(allocator: std.mem.Allocator, from: []const u8, path: []const u8, root: []const u8, reporter: *zx.Reporter, span: zx.Span) zx.Error![]const u8 {
    if (comptime enabled) {
        const result = try resolveFile(allocator, from, path, root, null, .{ .scopes = &.{}, .owner = null }, false, false, reporter, span);

        return result.target.source;
    }

    return (try seedResolveFile(allocator, from, path, root, false, false, reporter, span)).path;
}

fn seedResolveFile(allocator: std.mem.Allocator, from: []const u8, path: []const u8, root: []const u8, allow_rx: bool, check_direction: bool, reporter: *zx.Reporter, span: zx.Span) zx.Error!ResolvedFile {
    if (check_direction) try checkImportDirection(allow_rx, path, reporter, span);

    const plan = seedFilePlan(path, allow_rx);

    try reportPath(plan.kind, reporter, span);

    var buffer: [512]u8 = undefined;
    var scratch = std.heap.BufferFirstAllocator.init(&buffer, allocator);
    const temporary = scratch.allocator();

    const source = if (plan.directory)
        try paths.directoryFor(temporary, plan.path, plan.rx)
    else
        try std.fmt.allocPrint(temporary, "{s}{s}", .{ plan.path, plan.suffix });

    defer temporary.free(source);

    const base = switch (plan.kind) {
        .Root => root,
        .Relative => std.fs.path.dirname(from) orelse ".",
        else => unreachable,
    };

    return .{
        .path = try std.fs.path.resolve(allocator, &.{ base, source[@intCast(plan.prefix)..] }),
        .fallback = !plan.directory and !plan.rx,
    };
}

fn reportPath(kind: anytype, reporter: *zx.Reporter, span: zx.Span) zx.Error!void {
    switch (kind) {
        .Extension => return reporter.fail(.module, span, "project imports must omit the .zx extension; runtime and RX imports are forbidden"),
        .Invalid => return reporter.fail(.module, span, "imports require ./, ../ or @/ paths; external interfaces require explicit registration"),
        .Relative, .Root => {},
    }
}

fn seedFilePlan(path: []const u8, allow_rx: bool) SeedFilePlan {
    const rx = allow_rx and std.mem.endsWith(u8, path, ".rx");
    const stem = if (rx) path[0 .. path.len - ".rx".len] else path;
    const directory = paths.directoryReference(stem);

    const kind: @FieldType(SeedFilePlan, "kind") = if (!directory and std.fs.path.extension(stem).len != 0)
        .Extension

    else if (std.mem.startsWith(u8, stem, "@/"))
        .Root
    else if (std.mem.eql(u8, stem, ".") or std.mem.eql(u8, stem, "..") or std.mem.startsWith(u8, stem, "./") or std.mem.startsWith(u8, stem, "../"))
        .Relative
    else
        .Invalid;

    return .{
        .kind = kind,
        .prefix = if (kind == .Root) "@/".len else 0,
        .path = stem,
        .suffix = if (rx) ".rx" else ".zx",
        .directory = directory,
        .rx = rx,
    };
}

pub fn resolve(allocator: std.mem.Allocator, from: []const u8, path: []const u8, route: Route, options: anytype, reporter: *zx.Reporter, span: zx.Span) zx.Error!Target {
    if (route == .Invalid) return reporter.fail(.module, span, "invalid or unknown import specifier");

    return resolveScoped(.{ .source = allocator, .compiled = allocator }, from, path, route, options, Scope.init(options.package_scopes, from), null, reporter, span);
}

pub fn resolveScoped(memory: Memory, from: []const u8, path: []const u8, route: Route, options: anytype, scope: Scope, matched_package: ?registry.Match, reporter: *zx.Reporter, span: zx.Span) zx.Error!Target {
    return (try resolveIn(false, memory, from, path, route, options, scope, matched_package, reporter, span)).target;
}

pub fn resolveIndexed(memory: Memory, from: []const u8, path: []const u8, route: Route, options: anytype, scope: Scope, matched_package: ?registry.Match, reporter: *zx.Reporter, span: zx.Span) zx.Error!Resolved {
    return resolveIn(true, memory, from, path, route, options, scope, matched_package, reporter, span);
}

fn resolveIn(comptime keep_row: bool, memory: Memory, from: []const u8, path: []const u8, route: Route, options: anytype, scope: Scope, matched_package: ?registry.Match, reporter: *zx.Reporter, span: zx.Span) zx.Error!Resolved {
    if (route == .Invalid) return reporter.fail(.module, span, "invalid or unknown import specifier");

    try scope.checkOwner(reporter, span);

    const allow_rx = std.mem.endsWith(u8, from, ".rx");

    switch (route) {
        .File => {
            const allocator = memory.source;
            const root = scope.root(options.root_dir);

            if (comptime enabled) {
                var result = try resolveFile(allocator, from, path, root, options.source_index, scope, allow_rx, true, reporter, span);

                if (!keep_row) result.source_row = null;

                return result;
            }

            const file = try seedResolveFile(allocator, from, path, root, allow_rx, true, reporter, span);
            var resolved = file.path;

            errdefer allocator.free(resolved);

            const selected: SourceSelection = if (!file.fallback)
                .{ .path = resolved }

            else if (comptime keep_row)
                try selectIndexed(allocator, resolved, options.source_index)
            else
                .{ .path = try select(allocator, resolved, options.source_index) };

            if (selected.path.ptr != resolved.ptr) allocator.free(resolved);

            resolved = selected.path;

            try scope.checkFile(resolved, reporter, span);

            return .{ .target = .{ .source = resolved }, .source_row = selected.row };
        },
        .Package => {
            const dependencies = scope.dependencies(options.packages);
            const package = matched_package orelse registry.package(dependencies, path, true);

            return .{ .target = try dependency(memory, options.root_dir, dependencies, package, allow_rx, reporter, span) };
        },
        .Intrinsic, .Interface => return reporter.fail(.module, span, "native and standard imports must use the interface registry"),
        .Invalid => unreachable,
    }
}

pub fn checkImportDirection(allow_rx: bool, target: []const u8, reporter: *zx.Reporter, span: zx.Span) zx.Error!void {
    if (comptime enabled) {
        const rule = @import("generated_project_import_direction");
        const input: std.meta.Child(rule.Input) = .{ .path = target, .allow_rx = allow_rx };
        var empty = std.heap.FixedBufferAllocator.init(&.{});
        const issue = zx.columns.invoke(rule.executeValue, empty.allocator(), &input) catch unreachable;

        if (issue) |message| return reporter.fail(.module, span, message);

        return;
    }

    if (!allow_rx and std.mem.endsWith(u8, target, ".rx")) {
        return reporter.fail(.module, span, "ZX cannot import RX modules; compose RX calls in an RX module");
    }
}

fn resolveFile(allocator: std.mem.Allocator, from: []const u8, path: []const u8, root: []const u8, index: ?*const source_index.Map, scope: Scope, allow_rx: bool, check_direction: bool, reporter: *zx.Reporter, span: zx.Span) zx.Error!Resolved {
    const table = index orelse &source_index.Map.empty;
    const roots = zx.memory.borrowTextColumn("root", scope.scopes);
    const rule = @import("generated_project_file_resolution");

    const input: std.meta.Child(rule.Input) = .{
        .path = path,
        .from = from,
        .root = root,
        .basename = std.fs.path.basename(path),
        .extension = std.fs.path.extension(path).len != 0,
        .allow_rx = allow_rx,
        .check_direction = check_direction,
        .roots = &.{ .items = @ptrCast(&roots), .length = roots.count },
        .owner = scope.owner,
        .windows = builtin.os.tag == .windows,
        .index = &.{ .keys = table.keys, .buckets = @ptrCast(&table.buckets), .capacity = table.buckets.len },
    };

    const selected = rule.executeIn(allocator, &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.WriteFailed => return error.OutOfMemory,
        else => unreachable,
    };

    if (selected.discarded) |discarded| allocator.free(discarded);

    errdefer if (selected.path.len != 0) allocator.free(selected.path);

    if (selected.issue) |issue| return reporter.fail(.module, span, issue);

    return .{ .target = .{ .source = selected.path }, .source_row = if (selected.row) |value| @intCast(value) else null };
}

fn dependency(memory: Memory, root: []const u8, packages: []const scopes.Package, selected: registry.Match, allow_rx: bool, reporter: *zx.Reporter, span: zx.Span) zx.Error!Target {
    if (comptime enabled) {
        const package = if (selected.first) |index| &packages[index] else null;

        return resolvePackage(memory, root, package, selected.duplicate, allow_rx, reporter, span);
    }

    const index = selected.first orelse return reporter.fail(.module, span, "ZX package is not declared in the project dependencies");
    const package = &packages[index];

    if (package.compiled == null) try checkImportDirection(allow_rx, package.entry, reporter, span);

    const allocator = if (package.compiled != null) memory.compiled else memory.source;
    const artifact = if (package.compiled) |target| target.artifact else null;

    try reportPackage(seedPackageShape(package, selected.duplicate), reporter, span);

    const resolved = try std.fs.path.resolve(allocator, &.{ root, artifact orelse package.entry });

    errdefer allocator.free(resolved);

    if (package.compiled) |target| {
        const instance = try allocator.dupe(u8, target.instance);

        errdefer allocator.free(instance);

        return .{ .compiled = .{ .instance = instance, .artifact = resolved, .name = try allocator.dupe(u8, target.name) } };
    }

    return .{ .source = resolved };
}

fn reportPackage(kind: anytype, reporter: *zx.Reporter, span: zx.Span) zx.Error!void {
    switch (kind) {
        .InvalidSource => return reporter.fail(.module, span, "package entry must be a .zx or .rx source file"),
        .InvalidCompiled => return reporter.fail(.module, span, "compiled package target must identify one instance, artifact and public module"),
        .Duplicate => return reporter.fail(.module, span, "duplicate ZX package specifier"),
        .Source, .Compiled => {},
    }
}

fn resolvePackage(memory: Memory, root: []const u8, package: ?*const scopes.Package, duplicate: bool, allow_rx: bool, reporter: *zx.Reporter, span: zx.Span) zx.Error!Target {
    const rule = @import("generated_project_package_admission");
    const compiled_target = if (package) |value| value.compiled else null;
    const allocator = if (compiled_target != null) memory.compiled else memory.source;

    const input: std.meta.Child(rule.Input) = .{
        .present = package != null,
        .entry = if (package) |value| value.entry else "",
        .members = if (compiled_target) |value| &.{
            .instance = value.instance,
            .artifact = value.artifact,
            .name = value.name,
        } else null,
        .duplicate = duplicate,
        .allow_rx = allow_rx,
        .root = root,
    };

    const result = zx.columns.invoke(rule.executeValue, allocator, &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        else => unreachable,
    };

    if (result.issue) |issue| return reporter.fail(.module, span, issue);

    errdefer allocator.free(result.path);

    if (compiled_target == null) return .{ .source = result.path };

    const instance = try allocator.dupe(u8, result.instance);

    errdefer allocator.free(instance);

    return .{ .compiled = .{ .artifact = result.path, .instance = instance, .name = try allocator.dupe(u8, result.export_name) } };
}

fn seedPackageShape(package: *const scopes.Package, duplicate: bool) SeedShape {
    if (package.compiled) |value| {
        if (package.entry.len != 0 or value.instance.len == 0 or value.artifact.len == 0 or value.name.len == 0) return .InvalidCompiled;

        return if (duplicate) .Duplicate else .Compiled;
    }

    if (!std.mem.endsWith(u8, package.entry, ".zx") and !std.mem.endsWith(u8, package.entry, ".rx")) return .InvalidSource;

    return if (duplicate) .Duplicate else .Source;
}

pub fn select(allocator: std.mem.Allocator, candidate: []const u8, index: ?*const source_index.Map) std.mem.Allocator.Error![]const u8 {
    return (try selectIndexed(allocator, candidate, index)).path;
}

pub fn selectIndexed(allocator: std.mem.Allocator, candidate: []const u8, index: ?*const source_index.Map) std.mem.Allocator.Error!SourceSelection {
    const known = index orelse return .{ .path = candidate };

    if (comptime enabled) {
        const selected = try paths.selectIndexed(allocator, candidate, known, null);

        return .{ .path = selected.path, .row = selected.row };
    }

    var row: ?usize = null;
    const selected = try paths.select(allocator, candidate, source_index.Known{ .paths = known, .matched_row = &row });

    return .{ .path = selected, .row = row };
}

pub fn checkFile(from: []const u8, target: []const u8, packages: []const scopes.Scope, reporter: *zx.Reporter, span: zx.Span) zx.Error!void {
    return Scope.init(packages, from).checkFile(target, reporter, span);
}

pub const Specifier = struct {
    const rule = @import("generated_specifier");
    const Result = @typeInfo(@TypeOf(rule.executeValue(undefined, undefined))).error_union.payload;
    const Classification = if (@typeInfo(Result) == .pointer) std.meta.Child(Result) else Result;
    pub const Kind = enum { file, package, zig, c, standard, legacy_library };

    fn lookup(path: []const u8) Classification {
        var buffer: [256]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);
        const output = rule.executeValue(scratch.allocator(), path) catch unreachable;

        return if (@typeInfo(@TypeOf(output)) == .pointer) output.* else output;
    }
    pub fn classify(specifier: []const u8) error{InvalidSpecifier}!Kind {
        if (comptime enabled) {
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

        if (specifier.len == 0 or std.mem.indexOfAny(u8, specifier, "\\\x00\r\n\t ") != null) return error.InvalidSpecifier;

        if (std.mem.indexOfScalar(u8, specifier, ':')) |separator| {
            if (separator + 1 == specifier.len or std.mem.indexOfScalar(u8, specifier[separator + 1 ..], ':') != null) return error.InvalidSpecifier;

            const prefix = specifier[0..separator];

            if (std.mem.eql(u8, prefix, "zig")) return .zig;
            if (std.mem.eql(u8, prefix, "c")) return .c;
            if (std.mem.eql(u8, prefix, "std")) return .standard;
            if (std.mem.eql(u8, prefix, "lib")) return .legacy_library;

            return error.InvalidSpecifier;
        }

        if (std.mem.eql(u8, specifier, ".") or std.mem.eql(u8, specifier, "..")) return .file;
        if (std.mem.startsWith(u8, specifier, "./") or std.mem.startsWith(u8, specifier, "../") or std.mem.startsWith(u8, specifier, "@/")) return .file;
        if (specifier[0] == '/' or specifier[specifier.len - 1] == '/') return error.InvalidSpecifier;

        var segments = std.mem.splitScalar(u8, specifier, '/');

        while (segments.next()) |segment| {
            if (segment.len == 0 or std.mem.eql(u8, segment, ".") or std.mem.eql(u8, segment, "..")) return error.InvalidSpecifier;
        }

        return .package;
    }
};

pub const Paths = struct {
    const path_rule = @import("generated_module_path");
    const Input = std.meta.Child(path_rule.Input);
    const Execution = @TypeOf(path_rule.executeValue(undefined, undefined));
    const Result = @typeInfo(Execution).error_union.payload;
    const Output = if (@typeInfo(Result) == .pointer) std.meta.Child(Result) else Result;

    fn inspect(allocator: std.mem.Allocator, input: Input) @typeInfo(Execution).error_union.error_set!Output {
        const result = try zx.columns.invoke(path_rule.executeValue, allocator, &input);

        return if (@typeInfo(Result) == .pointer) result.* else result;
    }
    fn metadata(action: @FieldType(Input, "action"), path: []const u8, basename: []const u8) Output {
        var buffer: [256]u8 = undefined;
        var scratch = std.heap.FixedBufferAllocator.init(&buffer);

        return inspect(scratch.allocator(), .{ .action = action, .path = path, .basename = basename, .rx = false }) catch unreachable;
    }
    pub fn index(allocator: std.mem.Allocator, candidate: []const u8) std.mem.Allocator.Error![]const u8 {
        std.debug.assert(std.mem.endsWith(u8, candidate, ".zx"));

        return indexFor(allocator, candidate[0 .. candidate.len - ".zx".len], false);
    }
    pub fn select(allocator: std.mem.Allocator, candidate: []const u8, known: anytype) ![]const u8 {
        if (try known.has(candidate)) return candidate;
        if (!std.mem.endsWith(u8, candidate, ".zx")) return candidate;

        const fallback = try index(allocator, candidate);

        errdefer allocator.free(fallback);

        if (try known.has(fallback)) return fallback;

        allocator.free(fallback);

        return candidate;
    }
    pub fn callMember(reference: []const u8) ?[]const u8 {
        const name = std.fs.path.basename(reference);

        if (comptime enabled) {
            const action = metadata(.Member, reference, name);

            return if (action.member) |offset| name[@intCast(offset)..] else null;
        }

        if (std.mem.endsWith(u8, reference, "/")) return null;

        const dot = std.mem.lastIndexOfScalar(u8, name, '.') orelse return null;

        if (dot == 0 or dot + 1 == name.len) return null;
        if (std.mem.eql(u8, name[0..dot], ".") or std.mem.eql(u8, name[0..dot], "..")) return null;

        for ([_][]const u8{ ".zx", ".rx", ".zig" }) |suffix| {
            if (std.mem.eql(u8, name[dot..], suffix)) return null;
        }

        return name[dot + 1 ..];
    }

    pub const CallSource = struct { path: []const u8, named: bool };

    /// The candidate is the normalized file path for the complete dotted spelling.
    pub fn selectQualified(allocator: std.mem.Allocator, candidate: []const u8, member: []const u8, known: anytype) !CallSource {
        if (comptime enabled and @TypeOf(known) == source_index.Known) {
            const selected = try Paths.selectIndexed(allocator, candidate, known.paths, member.len);

            if (known.matched_row) |row| row.* = selected.row;

            return .{ .path = selected.path, .named = selected.named };
        }

        if (try known.has(candidate)) return .{ .path = candidate, .named = false };

        const indexed = try index(allocator, candidate);

        {
            errdefer allocator.free(indexed);

            if (try known.has(indexed)) return .{ .path = indexed, .named = false };
        }

        allocator.free(indexed);

        const end = candidate.len - ".zx".len - member.len - 1;
        const owner = try std.mem.concat(allocator, u8, &.{ candidate[0..end], ".zx" });

        errdefer allocator.free(owner);

        const path = try Paths.select(allocator, owner, known);

        if (path.ptr != owner.ptr) allocator.free(owner);

        return .{ .path = path, .named = true };
    }
    pub fn directoryReference(path: []const u8) bool {
        const name = std.fs.path.basename(path);

        if (comptime enabled) return metadata(.Directory, path, name).directory;

        return std.mem.endsWith(u8, path, "/") or std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..");
    }
    pub fn directory(allocator: std.mem.Allocator, path: []const u8) std.mem.Allocator.Error![]const u8 {
        return directoryFor(allocator, path, false);
    }
    pub fn directoryFor(allocator: std.mem.Allocator, path: []const u8, rx: bool) std.mem.Allocator.Error![]const u8 {
        return indexFor(allocator, std.mem.trimEnd(u8, path, "/"), rx);
    }
    fn indexFor(allocator: std.mem.Allocator, path: []const u8, rx: bool) std.mem.Allocator.Error![]const u8 {
        if (comptime enabled) {
            const result = inspect(allocator, .{ .action = .Index, .path = path, .basename = "", .rx = rx }) catch |err| switch (@as(anyerror, err)) {
                error.OutOfMemory, error.WriteFailed => return error.OutOfMemory,
                else => unreachable,
            };

            return result.index.?;
        }

        return std.fs.path.join(allocator, &.{ path, if (rx) "index.rx" else "index.zx" });
    }
    pub const Selection = struct { path: []const u8, row: ?usize = null, named: bool = false };

    pub fn selectIndexed(allocator: std.mem.Allocator, candidate: []const u8, sources: *const source_index.Map, member_width: ?usize) std.mem.Allocator.Error!Selection {
        // A qualified lookup can allocate both a directory fallback and a member owner.
        var scratch = std.heap.ArenaAllocator.init(allocator);

        defer scratch.deinit();

        const rule = @import("generated_project_source_selection");
        const workspace = if (member_width != null) scratch.allocator() else allocator;

        const input: std.meta.Child(rule.Input) = .{
            .path = candidate,
            .member_width = member_width,
            .index = &.{
                .keys = sources.keys,
                .buckets = @ptrCast(&sources.buckets),
                .capacity = sources.buckets.len,
            },
        };

        const result = rule.executeIn(workspace, &input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.WriteFailed => return error.OutOfMemory,
            else => unreachable,
        };

        if (member_width == null) {
            if (result.discarded) |discarded| allocator.free(discarded);
        }

        const path = if (result.owned) |owned|
            if (member_width != null) try allocator.dupe(u8, owned) else owned
        else
            candidate;

        return .{
            .path = path,
            .row = if (result.row) |row| @intCast(row) else null,
            .named = result.named,
        };
    }
};
