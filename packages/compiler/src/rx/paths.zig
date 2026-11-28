const std = @import("std");
const generated_paths = @import("rx_options").generated_paths;
pub const Error = error{ InvalidPath, OutOfMemory };
pub const SourceKind = enum { module, store };

pub fn validateSource(allocator: std.mem.Allocator, path: []const u8, kind: SourceKind) Error!void {
    if (generated_paths) return switch (kind) {
        .module => Generated.validate(path, .ModuleFile, ""),
        .store => Generated.validate(path, .SpecialFile, ".store.rx"),
    };

    const normalized = try switch (kind) {
        .module => normalize(allocator, path),
        .store => normalizeStore(allocator, path),
    };

    allocator.free(normalized);
}

pub fn isModuleFile(path: []const u8) bool {
    if (generated_paths) return Generated.check(path, &.{}, .ModuleFile);

    const name = std.fs.path.basename(path);

    return path.len > 0 and path[0] != '/' and path[path.len - 1] != '/' and
        std.mem.indexOfAny(u8, path, "\\:\x00") == null and
        std.mem.endsWith(u8, name, ".rx") and name.len > 3 and
        !std.mem.eql(u8, name, "app.rx") and
        !std.mem.endsWith(u8, name, ".gateway.rx") and
        !std.mem.endsWith(u8, name, ".store.rx");
}

pub fn normalize(allocator: std.mem.Allocator, path: []const u8) Error![]const u8 {
    if (generated_paths) return Generated.resolvePath(allocator, &.{}, path, .ModuleFile, "");
    if (!isModuleFile(path)) return error.InvalidPath;

    return normalizeSegments(allocator, path);
}

pub fn normalizeGateway(allocator: std.mem.Allocator, path: []const u8) Error![]const u8 {
    return normalizeSpecial(allocator, path, ".gateway.rx");
}

pub fn normalizeStore(allocator: std.mem.Allocator, path: []const u8) Error![]const u8 {
    return normalizeSpecial(allocator, path, ".store.rx");
}

fn normalizeSpecial(allocator: std.mem.Allocator, path: []const u8, suffix: []const u8) Error![]const u8 {
    if (generated_paths) return Generated.resolvePath(allocator, &.{}, path, .SpecialFile, suffix);

    const name = std.fs.path.basename(path);

    if (path.len == 0 or path[0] == '/' or path[path.len - 1] == '/' or
        std.mem.indexOfAny(u8, path, "\\:\x00") != null or
        !std.mem.endsWith(u8, name, suffix) or name.len <= suffix.len) return error.InvalidPath;

    return normalizeSegments(allocator, path);
}

fn normalizeSegments(allocator: std.mem.Allocator, path: []const u8) Error![]const u8 {
    var segments: std.ArrayList([]const u8) = .empty;

    defer segments.deinit(allocator);

    var parts = std.mem.splitScalar(u8, path, '/');

    while (parts.next()) |part| {
        if (part.len == 0 or std.mem.eql(u8, part, ".")) continue;

        if (std.mem.eql(u8, part, "..")) {
            if (segments.pop() == null) return error.InvalidPath;
        } else {
            try segments.append(allocator, part);
        }
    }

    return std.mem.join(allocator, "/", segments.items);
}

pub fn isModuleReference(path: []const u8) bool {
    if (generated_paths) return Generated.check(path, &.{}, .ModuleReference);
    if (std.mem.endsWith(u8, path, ".rx")) return isModuleFile(path);

    const name = std.fs.path.basename(path);

    return path.len > 0 and path[0] != '/' and path[path.len - 1] != '/' and
        std.mem.indexOfAny(u8, path, "\\:\x00") == null and
        name.len > 0 and !std.mem.eql(u8, name, ".") and !std.mem.eql(u8, name, "..") and
        !std.mem.eql(u8, name, "app") and
        !std.mem.endsWith(u8, name, ".gateway") and !std.mem.endsWith(u8, name, ".store");
}

pub fn resolve(allocator: std.mem.Allocator, owner: []const u8, reference: []const u8) Error![]const u8 {
    const directory = std.fs.path.dirname(owner) orelse ".";

    if (generated_paths) return Generated.resolvePath(allocator, directory, reference, .ModuleReference, "");
    if (!isModuleReference(reference)) return error.InvalidPath;

    const joined = try std.fmt.allocPrint(allocator, "{s}/{s}{s}", .{
        directory,
        reference,
        if (std.mem.endsWith(u8, reference, ".rx")) "" else ".rx",
    });

    defer allocator.free(joined);

    return normalize(allocator, joined);
}

pub fn resolveStore(allocator: std.mem.Allocator, owner: []const u8, reference: []const u8) Error![]const u8 {
    const directory = std.fs.path.dirname(owner) orelse ".";

    if (generated_paths) return Generated.resolvePath(allocator, directory, reference, .StoreReference, "");

    const name = std.fs.path.basename(reference);

    if (reference.len == 0 or reference[0] == '/' or reference[reference.len - 1] == '/' or
        std.mem.indexOfAny(u8, reference, "\\:\x00") != null or
        std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) return error.InvalidPath;

    const has_suffix = std.mem.endsWith(u8, reference, ".store.rx");

    if (std.mem.endsWith(u8, reference, ".rx") and !has_suffix) return error.InvalidPath;

    const joined = try std.fmt.allocPrint(allocator, "{s}/{s}{s}", .{
        directory,
        reference,
        if (has_suffix) "" else ".store.rx",
    });

    defer allocator.free(joined);

    return normalizeStore(allocator, joined);
}

pub fn isFunctionReference(reference: []const u8) bool {
    if (generated_paths) {
        return Generated.check(reference, &.{}, .FunctionReference);
    }

    return reference.len != 0 and reference[0] != '/' and
        std.mem.indexOfAny(u8, reference, "\\:\x00") == null and
        !std.mem.endsWith(u8, reference, ".rx");
}

pub fn resolveFunction(allocator: std.mem.Allocator, owner: []const u8, reference: []const u8) Error![]const u8 {
    const directory = std.fs.path.dirname(owner) orelse ".";

    if (generated_paths) return Generated.resolvePath(allocator, directory, reference, .FunctionReference, "");
    if (!isFunctionReference(reference)) return error.InvalidPath;

    const joined = try std.fmt.allocPrint(allocator, "{s}/{s}{s}", .{
        directory,
        reference,
        if (std.mem.endsWith(u8, reference, "/")) "index.zx" else if (std.mem.eql(u8, std.fs.path.basename(reference), ".") or std.mem.eql(u8, std.fs.path.basename(reference), "..")) "/index.zx" else if (std.mem.endsWith(u8, reference, ".zx")) "" else ".zx",
    });

    defer allocator.free(joined);

    return normalizeSpecial(allocator, joined, ".zx");
}

const Generated = struct {
    const check_rule = @import("generated_path_kind");
    const path_rule = @import("generated_paths");
    const PathParameter = @typeInfo(@TypeOf(path_rule.executeValue)).@"fn".param_types[1].?;
    const Request = if (@typeInfo(PathParameter) == .pointer) std.meta.Child(PathParameter) else PathParameter;
    const Kind = @FieldType(Request, "kind");
    const CheckKind = @FieldType(std.meta.Child(check_rule.Input), "kind");
    const Result = @typeInfo(@TypeOf(path_rule.executeValue(undefined, undefined))).error_union.payload;

    fn check(path: []const u8, suffix: []const u8, kind: CheckKind) bool {
        var empty = std.heap.FixedBufferAllocator.init(&.{});

        return check_rule.executeValue(empty.allocator(), &.{ .path = path, .suffix = suffix, .kind = kind }) catch unreachable;
    }
    fn validate(path: []const u8, kind: Kind, suffix: []const u8) Error!void {
        var empty = std.heap.FixedBufferAllocator.init(&.{});

        _ = try run(empty.allocator(), &.{ .directory = &.{}, .path = path, .kind = kind, .suffix = suffix, .collect = false });
    }
    fn resolvePath(allocator: std.mem.Allocator, directory: []const u8, path: []const u8, kind: Kind, suffix: []const u8) Error![]const u8 {
        var arena = std.heap.ArenaAllocator.init(allocator);

        defer arena.deinit();

        var buffer: [512]u8 = undefined;
        var scratch = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());
        const result = try run(scratch.allocator(), &.{ .directory = directory, .path = path, .kind = kind, .suffix = suffix, .collect = true });

        return allocator.dupe(u8, result.text);
    }
    fn run(allocator: std.mem.Allocator, input: *const Request) Error!Result {
        const result = path_rule.executeValue(allocator, if (@typeInfo(PathParameter) == .pointer) input else input.*) catch |err| switch (@as(anyerror, err)) {
            error.Overflow, error.OutOfMemory => return error.OutOfMemory,
            else => unreachable,
        };

        if (!result.valid) return error.InvalidPath;

        return result;
    }
};

pub const module_reference = struct {
    const project = @import("frontend").project;

    pub fn dependencies(options: project.Options, owner: []const u8) []const project.Package {
        return project.ImportScope.init(options.package_scopes, owner).dependencies(options.packages);
    }
    pub fn isPackage(reference: []const u8, packages: []const project.Package) bool {
        return project.matchPackage(packages, reference, false).first != null;
    }
};
