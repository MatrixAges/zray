const std = @import("std");
const manifest = @import("generation_manifest.zig");
const Entry = @import("entries.zig").Entry;
const native_lookup_marker = "$zray";
const Text = []const u8;
const Allocator = std.mem.Allocator;
const path = std.fs.path;

pub const Loaded = struct {
    source: []const u8,
    project: manifest.Project,
    extra_alias_roots: []const []const u8 = &.{},
    path_prefixes: []const manifest.Prefix = &.{},
};

fn eql(a: Text, b: Text) bool {
    return std.mem.eql(u8, a, b);
}

fn starts(text: Text, prefix: Text) bool {
    return std.mem.startsWith(u8, text, prefix);
}

fn stripDotSlash(text: Text) Text {
    return if (starts(text, "./")) text[2..] else text;
}

fn exportKeyToName(allocator: Allocator, key: Text) !Text {
    if (eql(key, ".")) return "index";

    const name = try allocator.dupe(u8, stripDotSlash(key));

    for (name) |*c| {
        if (c.* == '/' or c.* == '-') c.* = '_';
    }

    return name;
}

const Pair = struct { key: Text, value: Value };

const Value = union(enum) {
    scalar: Text,
    mapping: []const Pair,
    sequence: []const Value,
    fn string(self: Value) !Text {
        return if (self == .scalar) self.scalar else error.InvalidManifest;
    }
    fn fields(self: Value) ![]const Pair {
        return if (self == .mapping) self.mapping else error.InvalidManifest;
    }
    fn items(self: Value) ![]const Value {
        return if (self == .sequence) self.sequence else error.InvalidManifest;
    }
};

const ParseError = error{ InvalidYaml, OutOfMemory };

const Flow = struct {
    allocator: Allocator,
    rest: Text,
    fn space(self: *Flow) void {
        self.rest = std.mem.trimStart(u8, self.rest, " \t");
    }
    fn take(self: *Flow, c: u8) bool {
        self.space();

        if (self.rest.len == 0 or self.rest[0] != c) return false;

        self.rest = self.rest[1..];

        return true;
    }
    fn quoted(self: *Flow) ParseError!Text {
        const quote = self.rest[0];
        self.rest = self.rest[1..];
        var out: std.ArrayList(u8) = .empty;

        while (self.rest.len != 0) {
            var c = self.rest[0];

            self.rest = self.rest[1..];

            if (c == quote) {
                if (quote != '\'' or !starts(self.rest, "'")) return out.items;

                self.rest = self.rest[1..];
            } else if (quote == '"' and c == '\\') {
                if (self.rest.len == 0) return error.InvalidYaml;

                c = switch (self.rest[0]) {
                    '"', '\\' => self.rest[0],
                    'n' => '\n',
                    't' => '\t',
                    'r' => '\r',
                    else => return error.InvalidYaml,
                };

                self.rest = self.rest[1..];
            }

            try out.append(self.allocator, c);
        }

        return error.InvalidYaml;
    }
    fn scalar(self: *Flow, stops: Text) ParseError!Text {
        self.space();

        if (self.rest.len == 0) return error.InvalidYaml;
        if (self.rest[0] == '"' or self.rest[0] == '\'') return self.quoted();

        const end = std.mem.indexOfAny(u8, self.rest, stops) orelse self.rest.len;

        if (end == 0) return error.InvalidYaml;

        const text = std.mem.trimEnd(u8, self.rest[0..end], " \t");

        self.rest = self.rest[end..];

        return text;
    }
    fn value(self: *Flow, nested: bool) ParseError!Value {
        if (self.take('[')) {
            var list: std.ArrayList(Value) = .empty;

            while (!self.take(']')) {
                try list.append(self.allocator, try self.value(true));
                if (self.take(']')) break;
                if (!self.take(',')) return error.InvalidYaml;
            }

            return .{ .sequence = list.items };
        }

        if (self.take('{')) {
            var map: std.ArrayList(Pair) = .empty;

            while (!self.take('}')) {
                const key = try self.scalar(":,[]{}");

                if (!self.take(':')) return error.InvalidYaml;
                try map.append(self.allocator, .{ .key = key, .value = try self.value(true) });
                if (self.take('}')) break;
                if (!self.take(',')) return error.InvalidYaml;
            }

            return .{ .mapping = map.items };
        }

        return .{ .scalar = try self.scalar(if (nested) ",[]{}" else "") };
    }
    fn parse(allocator: Allocator, text: Text) ParseError!Value {
        var flow = Flow{ .allocator = allocator, .rest = text };
        const result = try flow.value(false);

        flow.space();

        if (flow.rest.len != 0) return error.InvalidYaml;

        return result;
    }
};

const Line = struct {
    indent: usize,
    text: Text,
    colon: ?usize = null,
    // Only a colon followed by whitespace separates a block key from its value.
    fn scan(raw: Text) ParseError!Line {
        const text = std.mem.trimStart(u8, raw, " ");
        var line = Line{ .indent = raw.len - text.len, .text = text };
        var quote: u8 = 0;
        var i: usize = 0;

        while (i < text.len) : (i += 1) {
            const c = text[i];

            if (quote != 0) {
                if (c == quote) quote = 0;
                if (quote == '"' and c == '\\') i += 1;

                continue;
            }

            if (c == '#') {
                line.text = text[0..i];

                break;
            }

            if (c == '"' or c == '\'') quote = c;

            if (c == ':' and line.colon == null and (i + 1 == text.len or std.ascii.isWhitespace(text[i + 1]))) {
                line.colon = i;
            }
        }

        if (quote != 0) return error.InvalidYaml;

        line.text = std.mem.trimEnd(u8, line.text, " \t\r");

        if (starts(line.text, "[") or starts(line.text, "{")) line.colon = null;

        return line;
    }
};

const Block = struct {
    allocator: Allocator,
    lines: []const Line,
    fn parse(allocator: Allocator, source: Text) ParseError!Value {
        var lines: std.ArrayList(Line) = .empty;
        var iter = std.mem.splitScalar(u8, source, '\n');

        while (iter.next()) |raw| {
            var line = try Line.scan(raw);

            if (line.text.len == 0 or eql(line.text, "---") or eql(line.text, "...")) continue;

            // Treat the value after a dash like an indented line, including compact maps.
            if (starts(line.text, "- ")) {
                try lines.append(allocator, .{ .indent = line.indent, .text = "-" });

                const indent = line.indent + 1;
                line = try Line.scan(line.text[1..]);
                line.indent += indent;
            }

            try lines.append(allocator, line);
        }

        if (lines.items.len == 0) return .{ .mapping = &.{} };

        var block = Block{ .allocator = allocator, .lines = lines.items };
        const result = try block.read();

        if (block.lines.len != 0) return error.InvalidYaml;

        return result;
    }
    fn child(self: *Block, indent: usize) ParseError!Value {
        if (self.lines.len > 0 and self.lines[0].indent > indent) return self.read();

        return .{ .scalar = "" };
    }
    fn read(self: *Block) ParseError!Value {
        const first = self.lines[0];
        const sequence = eql(first.text, "-");
        var list: std.ArrayList(Value) = .empty;
        var map: std.ArrayList(Pair) = .empty;

        while (self.lines.len != 0 and self.lines[0].indent == first.indent) {
            const line = self.lines[0];
            self.lines = self.lines[1..];

            if (sequence != eql(line.text, "-")) return error.InvalidYaml;

            if (sequence) {
                try list.append(self.allocator, try self.child(line.indent));

                continue;
            }

            const colon = line.colon orelse {
                if (map.items.len != 0) return error.InvalidYaml;

                return Flow.parse(self.allocator, line.text);
            };

            const key = try Flow.parse(self.allocator, line.text[0..colon]);

            if (key != .scalar or key.scalar.len == 0) return error.InvalidYaml;

            const tail = line.text[colon + 1 ..];
            const value = if (tail.len == 0) try self.child(line.indent) else try Flow.parse(self.allocator, tail);

            try map.append(self.allocator, .{ .key = key.scalar, .value = value });
        }

        return if (sequence) .{ .sequence = list.items } else .{ .mapping = map.items };
    }
};

fn nativeInterface(value: Value) !manifest.Interface {
    var specifier: Text = "";
    var file: Text = "";
    var module: Text = "";
    var lookup = false;

    for (try value.fields()) |field| {
        if (eql(field.key, "specifier")) {
            specifier = try field.value.string();
        } else if (eql(field.key, "path")) {
            file = try field.value.string();
        } else if (eql(field.key, "module")) {
            module = try field.value.string();
        } else if (eql(field.key, "namespace")) {
            for (try field.value.items()) |item| {
                if (eql(try item.string(), native_lookup_marker)) lookup = true;
            }
        } else return error.UnknownManifestField;
    }

    if (specifier.len == 0 or file.len == 0 or module.len == 0) return error.InvalidNativeInterface;

    return .{
        .specifier = if (std.mem.indexOfScalar(u8, specifier, ':') != null) specifier else null,
        .path = file,
        .module = module,
        .resolve_members = lookup,
    };
}

const Package = struct {
    name: Text = "",
    version: Text = "",
    entry: Text = "",
    exports: []const Pair = &.{},
    dependencies: []const Pair = &.{},
    prefixes: []const Pair = &.{},
    patterns: []const Value = &.{},
    interfaces: []manifest.Interface = &.{},
    fn parse(allocator: Allocator, source: Text) !Package {
        const doc = try Block.parse(allocator, source);
        var pkg: Package = .{};

        const ignored = [_]Text{
            "private", "library", "lint", "dev_dependencies", "native_modules",
            "externals", "libraries", "include_paths", "library_paths",
        };

        fields: for (try doc.fields()) |field| {
            const key = field.key;
            const value = field.value;

            if (eql(key, "name")) {
                pkg.name = try value.string();
            } else if (eql(key, "version")) {
                pkg.version = try value.string();
            } else if (eql(key, "entry")) {
                pkg.entry = try value.string();
            } else if (eql(key, "exports")) {
                pkg.exports = try value.fields();
            } else if (eql(key, "dependencies")) {
                pkg.dependencies = try value.fields();
            } else if (eql(key, "prefixes")) {
                pkg.prefixes = try value.fields();
            } else if (eql(key, "workspace")) {
                for (try value.fields()) |sub| {
                    if (!eql(sub.key, "packages")) return error.UnknownManifestField;

                    pkg.patterns = try sub.value.items();

                    for (pkg.patterns) |pattern| _ = try pattern.string();
                }
            } else if (eql(key, "native_interfaces")) {
                const items = try value.items();

                pkg.interfaces = try allocator.alloc(manifest.Interface, items.len);

                for (items, pkg.interfaces) |item, *dest| dest.* = try nativeInterface(item);
            } else {
                for (ignored) |known| {
                    if (eql(key, known)) continue :fields;
                }

                return error.UnknownManifestField;
            }
        }

        if (pkg.entry.len != 0 and pkg.exports.len != 0) return error.ConflictingEntryAndExports;

        return pkg;
    }
    fn entries(self: Package, allocator: Allocator) ![]const Entry {
        if (self.entry.len == 0 and self.exports.len == 0) return error.EmptyEntrySet;

        const result = try allocator.alloc(Entry, @max(1, self.exports.len));

        if (self.entry.len != 0) {
            result[0] = .{ .path = stripDotSlash(self.entry), .name = "main" };
        }

        for (self.exports, result[0..self.exports.len]) |field, *dest| {
            dest.* = .{
                .name = try exportKeyToName(allocator, field.key),
                .path = stripDotSlash(try field.value.string()),
            };
        }

        return result;
    }
};

const Members = std.StringHashMapUnmanaged(Text);
const Dependency = struct { name: Text, dir: Text };

fn workspaceDir(members: Members, name: Text, body: Text) !Text {
    if (std.mem.lastIndexOfScalar(u8, body, '@')) |at| {
        if (at > 0 and std.mem.indexOfScalar(u8, body[at..], '/') == null) {
            return members.get(body[0..at]) orelse error.MissingWorkspaceDependency;
        }
    }

    if (body.len != 0 and !std.ascii.isDigit(body[0]) and std.mem.indexOfScalar(u8, "*^~", body[0]) == null) {
        if (members.get(body)) |dir| return dir;
    }

    return members.get(name) orelse error.MissingWorkspaceDependency;
}

const Loader = struct {
    io: std.Io,
    allocator: Allocator,
    dir: Text,
    fn readPackage(self: Loader, dir: Text) !?Text {
        const file = try path.join(self.allocator, &.{ dir, "pkg.yaml" });

        return std.Io.Dir.cwd().readFileAlloc(self.io, file, self.allocator, .unlimited) catch |err| switch (err) {
            error.FileNotFound => null,
            else => return err,
        };
    }

    fn member(self: Loader, members: *Members, dir: Text) !void {
        const source = try self.readPackage(dir) orelse return;
        const pkg = try Package.parse(self.allocator, source);

        if (pkg.name.len != 0) try members.put(self.allocator, pkg.name, dir);
    }

    fn discover(self: Loader, members: *Members, pattern: Text) !void {
        const glob = std.mem.endsWith(u8, pattern, "/*");
        const base = if (glob) pattern[0 .. pattern.len - 2] else pattern;
        const dir = try path.resolve(self.allocator, &.{ self.dir, base });

        if (!glob) return self.member(members, dir);

        var parent = std.Io.Dir.cwd().openDir(self.io, dir, .{ .iterate = true }) catch |err| switch (err) {
            error.FileNotFound => return,
            else => return err,
        };

        defer parent.close(self.io);

        var iter = parent.iterate();

        while (try iter.next(self.io)) |child| {
            if (child.kind != .directory) continue;
            try self.member(members, try path.join(self.allocator, &.{ dir, child.name }));
        }
    }
    fn dependencies(self: Loader, pkg: Package) ![]const Dependency {
        var members: Members = .empty;

        for (pkg.patterns) |pattern| try self.discover(&members, pattern.scalar);

        var deps: std.ArrayList(Dependency) = .empty;
        const scheme = "workspace:";

        for (pkg.dependencies) |field| {
            const requirement = try field.value.string();

            if (!starts(requirement, scheme)) continue;

            const body = requirement[scheme.len..];

            const dir = if (starts(body, "/"))
                body

            else if (starts(body, "./") or starts(body, "../"))
                try path.resolve(self.allocator, &.{ self.dir, body })
            else
                try workspaceDir(members, field.key, body);
            try deps.append(self.allocator, .{ .name = field.key, .dir = dir });
        }

        return deps.items;
    }

    fn exists(self: Loader, dir: Text, file: Text) !bool {
        const full = try path.join(self.allocator, &.{ dir, file });

        std.Io.Dir.cwd().access(self.io, full, .{}) catch |err| switch (err) {
            error.FileNotFound => return false,
            else => return err,
        };

        return true;
    }
    fn ownRoot(self: Loader, entries: []const Entry, deps: []const Dependency) !?Text {
        outer: for (entries) |entry| {
            const file = entry.path;

            for (deps) |dep| {
                if (starts(file, dep.name) and starts(file[dep.name.len..], "/")) continue :outer;
            }

            if (try self.exists(self.dir, file)) return self.dir;

            const src = try path.join(self.allocator, &.{ self.dir, "src" });

            if (try self.exists(src, file)) return src;
            if (try self.exists(".", file)) return ".";
            if (try self.exists("src", file)) return "src";

            var current: Text = if (path.isAbsolute(self.dir))
                self.dir

            else
                try path.resolve(self.allocator, &.{ try std.process.currentPathAlloc(self.io, self.allocator), self.dir });

            for (0..8) |_| {
                current = path.dirname(current) orelse break;

                const ancestor_src = try path.join(self.allocator, &.{ current, "src" });

                if (try self.exists(ancestor_src, file)) return ancestor_src;
            }

            return self.dir;
        }

        return null;
    }

    fn interfacePath(self: Loader, root: ?Text, file: Text) !Text {
        const clean = stripDotSlash(file);

        if (starts(file, "/") or starts(file, "../")) return path.resolve(self.allocator, &.{ self.dir, file });

        if (root) |dir| {
            if (!try self.exists(dir, clean) and try self.exists(self.dir, clean)) {
                return path.resolve(self.allocator, &.{ self.dir, clean });
            }
        }

        return clean;
    }
    fn addExports(self: Loader, dep: Dependency, source: *std.ArrayList(u8), packages: *std.ArrayList(manifest.Package)) !void {
        const bytes = try self.readPackage(dep.dir) orelse return;

        try source.print(self.allocator, "\n---dep:{s}---\n", .{dep.name});
        try source.appendSlice(self.allocator, bytes);

        const pkg = try Package.parse(self.allocator, bytes);

        for (pkg.exports) |field| {
            const specifier = if (eql(field.key, "."))
                dep.name
            else
                try std.fmt.allocPrint(self.allocator, "{s}/{s}", .{ dep.name, stripDotSlash(field.key) });

            try packages.append(self.allocator, .{
                .specifier = specifier,
                .entry = try std.fmt.allocPrint(self.allocator, "{s}/{s}", .{ dep.name, stripDotSlash(try field.value.string()) }),
            });
        }
    }
    fn project(self: Loader, bytes: Text) !Loaded {
        const allocator = self.allocator;
        const pkg = try Package.parse(allocator, bytes);
        const entries = try pkg.entries(allocator);
        const deps = try self.dependencies(pkg);
        const path_prefixes = try parsePrefixes(allocator, pkg.prefixes);
        const root = try self.ownRoot(entries, deps);
        var roots: std.ArrayList(manifest.Root) = .empty;
        var aliases: std.ArrayList(Text) = .empty;
        var packages: std.ArrayList(manifest.Package) = .empty;
        var source: std.ArrayList(u8) = .empty;

        const cwd: Text = if (root != null and deps.len != 0)
            try std.process.currentPathAlloc(self.io, allocator)
        else
            "";

        if (deps.len != 0) try source.appendSlice(allocator, bytes);
        if (root) |dir| try roots.append(allocator, .{ .path = dir });

        for (deps) |dep| {
            const nested = root != null and eql(
                try path.resolve(allocator, &.{ cwd, dep.dir }),
                try path.resolve(allocator, &.{ cwd, root.?, dep.name }),
            );

            if (nested) {
                try aliases.append(allocator, dep.name);
            } else {
                try roots.append(allocator, .{
                    .path = dep.dir,
                    .prefix = try std.fmt.allocPrint(allocator, "{s}/", .{dep.name}),
                });
            }

            try self.addExports(dep, &source, &packages);
        }

        for (pkg.interfaces) |*item| item.path = try self.interfacePath(root, item.path);

        return .{
            .source = if (deps.len == 0) bytes else source.items,
            .extra_alias_roots = aliases.items,
            .path_prefixes = path_prefixes,
            .project = .{
                .roots = roots.items,
                .entries = entries,
                .interfaces = pkg.interfaces,
                .packages = packages.items,
                .path_prefixes = path_prefixes,
            },
        };
    }
};

fn isPrefixChar(c: u8) bool {
    return (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or (c >= '0' and c <= '9') or c == '_' or c == '-';
}

fn parsePrefixes(allocator: Allocator, pairs: []const Pair) ![]const manifest.Prefix {
    if (pairs.len == 0) return &.{};

    const result = try allocator.alloc(manifest.Prefix, pairs.len);

    for (pairs, 0..) |field, idx| {
        const name = field.key;

        if (name.len < 2 or name[0] != '@') return error.InvalidPathPrefix;

        for (name[1..]) |c| {
            if (!isPrefixChar(c)) return error.InvalidPathPrefix;
        }

        for (result[0..idx]) |prev| {
            if (eql(prev.name, name)) return error.DuplicatePathPrefix;
        }

        const raw_target = try field.value.string();

        if (raw_target.len == 0 or raw_target[0] == '/' or raw_target[raw_target.len - 1] == '/') {
            return error.InvalidPathPrefix;
        }

        if (std.mem.indexOfScalar(u8, raw_target, '\\') != null) return error.InvalidPathPrefix;

        var seg_iter = std.mem.splitScalar(u8, raw_target, '/');

        while (seg_iter.next()) |seg| {
            if (seg.len == 0 or eql(seg, ".") or eql(seg, "..")) return error.InvalidPathPrefix;
        }

        result[idx] = .{ .name = name, .target = raw_target };
    }

    return result;
}

pub fn load(io: std.Io, allocator: std.mem.Allocator, manifest_path: []const u8) !Loaded {
    if (!std.mem.endsWith(u8, manifest_path, ".yaml") and !std.mem.endsWith(u8, manifest_path, ".yml"))
        return error.UnsupportedManifestFormat;

    const source = try std.Io.Dir.cwd().readFileAlloc(io, manifest_path, allocator, .unlimited);
    const loader = Loader{ .io = io, .allocator = allocator, .dir = path.dirname(manifest_path) orelse "." };

    return loader.project(source);
}

test "block and flow package fields preserve quoted text and declaration order" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const allocator = arena.allocator();

    const pkg = try Package.parse(allocator, "---\r\n# comment\r\n" ++
        \\name: 'it''s #1' # ignored
        \\version: "a\"b\\c\n\t\r"
        \\
        \\exports:
        \\  ".": ./index.zx
        \\  ./a/b-c: ./second.zx
        \\workspace: { packages: [libs/*, "tools", 'more'] }
        \\dependencies: { core: workspace:./core, choice: workspace:* }
        \\native_interfaces:
        \\  - specifier: zig:choice
        \\    path: ./choice.d.zx
        \\    module: choice
        \\    namespace: ["$zray"]
        \\  - { specifier: local, path: ./local.d.zx, module: local, namespace: [] }
        \\private: true
        \\library: {}
        \\lint:
        \\  ignore:
        \\    - examples
        \\dev_dependencies: {}
        \\native_modules: [{ module: c:bridge }]
        \\externals: []
        \\libraries: [m]
        \\include_paths: []
        \\library_paths: []
        \\...
    );

    try std.testing.expectEqualStrings("it's #1", pkg.name);
    try std.testing.expectEqualStrings("a\"b\\c\n\t\r", pkg.version);
    try std.testing.expectEqualStrings("more", pkg.patterns[2].scalar);
    try std.testing.expectEqualStrings("workspace:*", pkg.dependencies[1].value.scalar);

    const entries = try pkg.entries(allocator);

    try std.testing.expectEqualStrings("index.zx", entries[0].path);
    try std.testing.expectEqualStrings("a_b_c", entries[1].name);
    try std.testing.expectEqualStrings("zig:choice", pkg.interfaces[0].specifier.?);
    try std.testing.expect(pkg.interfaces[0].resolve_members);
    try std.testing.expect(pkg.interfaces[1].specifier == null);
    try std.testing.expect(!pkg.interfaces[1].resolve_members);
}

test "export names" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const allocator = arena.allocator();

    try std.testing.expectEqualStrings("index", try exportKeyToName(allocator, "."));
    try std.testing.expectEqualStrings("index_native", try exportKeyToName(allocator, "./index_native"));
    try std.testing.expectEqualStrings("a_b_c", try exportKeyToName(allocator, "./a/b-c"));
}

test "reject private fields, conflicting entries and malformed interfaces" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const a = arena.allocator();

    try std.testing.expectError(error.UnknownManifestField, Package.parse(a, "roots: []"));
    try std.testing.expectError(error.UnknownManifestField, Package.parse(a, "workspace: { roots: [] }"));
    try std.testing.expectError(error.UnknownManifestField, Package.parse(a, "native_interfaces: [{ resolve_members: true }]"));
    try std.testing.expectError(error.ConflictingEntryAndExports, Package.parse(a, "entry: main.rx\nexports: { .: index.zx }"));
    try std.testing.expectError(error.InvalidNativeInterface, Package.parse(a, "native_interfaces:\n  - specifier: c:bridge\n    path: bridge.d.zx"));
    try std.testing.expectError(error.InvalidYaml, Package.parse(a, "lint: { ignore: [x }"));
    try std.testing.expectError(error.EmptyEntrySet, (Package{}).entries(a));
}

test "reject non-yaml manifest files" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    var tmp = std.testing.tmpDir(.{});

    defer tmp.cleanup();

    const io = std.testing.io;
    const allocator = arena.allocator();

    try tmp.dir.writeFile(io, .{ .sub_path = "manifest.json", .data = "{}" });

    const file = try tmp.dir.realPathFileAlloc(io, "manifest.json", allocator);

    try std.testing.expectError(error.UnsupportedManifestFormat, load(io, allocator, file));
}

test "load nested, sibling and glob workspace packages in dependency order" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    var tmp = std.testing.tmpDir(.{});

    defer tmp.cleanup();

    const io = std.testing.io;
    const allocator = arena.allocator();

    try tmp.dir.createDirPath(io, "app/core");
    try tmp.dir.createDirPath(io, "outside");
    try tmp.dir.createDirPath(io, "libs/member");

    const yaml =
        \\entry: ./main.rx
        \\workspace:
        \\  packages:
        \\    - ../libs/*
        \\dependencies:
        \\  core: workspace:./core
        \\  external: ^1.0
        \\  other: workspace:../outside
        \\  choice: workspace:*
    ;
    const core = "name: core\nexports: { .: ./index.zx, ./part: ./part.zx }";
    const other = "name: outside\nexports: { api: ./api.zx }";
    const choice = "name: choice\nexports: { .: ./choice.rx }";

    try tmp.dir.writeFile(io, .{ .sub_path = "app/pkg.yaml", .data = yaml });
    try tmp.dir.writeFile(io, .{ .sub_path = "app/main.rx", .data = "" });
    try tmp.dir.writeFile(io, .{ .sub_path = "app/core/pkg.yaml", .data = core });
    try tmp.dir.writeFile(io, .{ .sub_path = "outside/pkg.yaml", .data = other });
    try tmp.dir.writeFile(io, .{ .sub_path = "libs/member/pkg.yaml", .data = choice });

    const loaded = try load(io, allocator, try tmp.dir.realPathFileAlloc(io, "app/pkg.yaml", allocator));
    const project = loaded.project;

    try std.testing.expectEqualStrings("main", project.entries[0].name);
    try std.testing.expectEqual(3, project.roots.len);
    try std.testing.expectEqualStrings("other/", project.roots[1].prefix);
    try std.testing.expectEqualStrings("choice/", project.roots[2].prefix);
    try std.testing.expectEqualStrings("core", loaded.extra_alias_roots[0]);
    try std.testing.expectEqualStrings("core", project.packages[0].specifier);
    try std.testing.expectEqualStrings("core/part", project.packages[1].specifier);
    try std.testing.expectEqualStrings("other/api", project.packages[2].specifier);
    try std.testing.expectEqualStrings("choice/choice.rx", project.packages[3].entry);
    try std.testing.expectEqualStrings(yaml ++ "\n---dep:core---\n" ++ core ++
        "\n---dep:other---\n" ++ other ++ "\n---dep:choice---\n" ++ choice, loaded.source);
}

test "load finds compiler sources above a cached package manifest" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    var tmp = std.testing.tmpDir(.{});

    defer tmp.cleanup();

    const io = std.testing.io;
    const allocator = arena.allocator();
    const cache = "packages/compiler/.zig-cache/o/abc/manifests";
    const src = "packages/compiler/src";
    const file = cache ++ "/main.pkg.yaml";

    try tmp.dir.createDirPath(io, cache);
    try tmp.dir.createDirPath(io, src);
    try tmp.dir.writeFile(io, .{ .sub_path = src ++ "/cached_entry.rx", .data = "" });
    try tmp.dir.writeFile(io, .{ .sub_path = file, .data = "exports: { ./main: cached_entry.rx }" });

    const loaded = try load(io, allocator, try tmp.dir.realPathFileAlloc(io, file, allocator));

    try std.testing.expectEqualStrings(try tmp.dir.realPathFileAlloc(io, src, allocator), loaded.project.roots[0].path);
}

test "parse valid and invalid package prefixes in manifest" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);

    defer arena.deinit();

    const a = arena.allocator();
    const pkg = try Package.parse(a, "exports: { .: ./index.zx }\nprefixes:\n  '@frontend': zx/frontend\n  '@zig_backend': backends/zig");
    const parsed = try parsePrefixes(a, pkg.prefixes);

    try std.testing.expectEqual(2, parsed.len);
    try std.testing.expectEqualStrings("@frontend", parsed[0].name);
    try std.testing.expectEqualStrings("zx/frontend", parsed[0].target);
    try std.testing.expectEqualStrings("@zig_backend", parsed[1].name);
    try std.testing.expectEqualStrings("backends/zig", parsed[1].target);

    const bad_key = try Package.parse(a, "exports: { .: ./index.zx }\nprefixes: { frontend: zx/frontend }");

    try std.testing.expectError(error.InvalidPathPrefix, parsePrefixes(a, bad_key.prefixes));

    const bad_target = try Package.parse(a, "exports: { .: ./index.zx }\nprefixes: { '@bad': ../outside }");

    try std.testing.expectError(error.InvalidPathPrefix, parsePrefixes(a, bad_target.prefixes));

    const dup_key = try Package.parse(a, "exports: { .: ./index.zx }\nprefixes:\n  '@a': x\n  '@a': y");

    try std.testing.expectError(error.DuplicatePathPrefix, parsePrefixes(a, dup_key.prefixes));
}
