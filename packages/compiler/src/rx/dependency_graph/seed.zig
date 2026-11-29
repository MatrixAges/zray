const std = @import("std");
const dsl = @import("dsl");
const checks = @import("../checks.zig");
const paths = @import("../root.zig").Paths;
const modules = @import("../modules.zig");
const State = enum { unseen, visiting, done };

const Frame = struct {
    owner: usize,
    node: *const dsl.ast.Node,
    child_index: usize = 0,
    entered: bool = false,
    root: bool = false,
};

const Graph = struct {
    allocator: std.mem.Allocator,
    sources: []const modules.Source,
    entries: []const []const u8,
    states: []State,
    reporter: *dsl.Reporter,
    source_index: *usize,
    order: ?*std.ArrayList(usize),
    fn visit(self: *Graph, index: usize) dsl.Error!void {
        if (self.states[index] == .done) return;

        var frames: std.ArrayList(Frame) = .empty;

        defer frames.deinit(self.allocator);

        try self.enterModule(index, &frames);

        while (frames.items.len > 0) {
            const frame = &frames.items[frames.items.len - 1];

            if (!frame.entered) {
                frame.entered = true;

                if (try self.target(frame.owner, frame.node.*)) |next| {
                    try self.enterModule(next, &frames);

                    continue;
                }
            }

            if (frame.child_index < frame.node.children.len) {
                const child = &frame.node.children[frame.child_index];
                const owner = frame.owner;
                frame.child_index += 1;

                try frames.append(self.allocator, .{ .owner = owner, .node = child });

                continue;
            }

            if (frame.root) {
                if (self.order) |order| try order.append(self.allocator, frame.owner);

                self.states[frame.owner] = .done;
            }

            _ = frames.pop();
        }
    }

    fn enterModule(self: *Graph, index: usize, frames: *std.ArrayList(Frame)) dsl.Error!void {
        self.states[index] = .visiting;

        try frames.append(self.allocator, .{ .owner = index, .node = &self.sources[index].node, .root = true });
    }

    fn target(self: *Graph, owner: usize, node: dsl.ast.Node) dsl.Error!?usize {
        const key: ?[]const u8 = if (std.mem.eql(u8, node.name, "Import")) "from" else if (std.mem.eql(u8, node.name, "Call") and checks.attribute(node, "module") != null) "module" else null;

        if (key) |attribute| {
            if (std.mem.eql(u8, attribute, "module") and @import("../root.zig").module_reference.isPackage(checks.attribute(node, attribute).?, self.sources[owner].packages)) return null;

            const path = paths.resolve(self.allocator, self.entries[owner], checks.attribute(node, attribute).?) catch |err| {
                if (err == error.OutOfMemory) return error.OutOfMemory;

                return self.fail(owner, node, attribute, "Module reference escapes the project root or is not a valid module path");
            };

            defer self.allocator.free(path);

            const index = self.findModule(path) orelse return self.fail(owner, node, attribute, "Referenced module file is not registered");

            if (self.states[index] == .visiting) return self.fail(owner, node, attribute, "Reference creates a circular module dependency");

            return if (self.states[index] == .done) null else index;
        }

        return null;
    }
    fn findModule(self: Graph, path: []const u8) ?usize {
        for (self.entries, 0..) |entry, index| {
            if (std.mem.eql(u8, entry, path)) return index;
        }

        return null;
    }
    fn fail(self: *Graph, owner: usize, node: dsl.ast.Node, attribute: []const u8, message: []const u8) dsl.Error {
        self.source_index.* = owner;

        return checks.fail(node, attribute, message, self.reporter);
    }
};

pub fn validate(allocator: std.mem.Allocator, sources: []const modules.Source, entries: []const []const u8, selection: ?*modules.Selection, source_index: *usize, reporter: *dsl.Reporter) dsl.Error![]const usize {
    const states = try allocator.alloc(State, sources.len);

    defer allocator.free(states);

    @memset(states, .unseen);

    var order: std.ArrayList(usize) = .empty;

    errdefer order.deinit(allocator);

    var graph = Graph{ .allocator = allocator, .sources = sources, .entries = entries, .states = states, .source_index = source_index, .reporter = reporter, .order = &order };

    for (sources, 0..) |_, index| try graph.visit(index);

    if (selection) |request| {
        if (graph.findModule(request.path)) |entry| {
            if (std.mem.eql(u8, sources[entry].path, request.path)) {
                @memset(states, .unseen);

                graph.order = null;

                try graph.visit(entry);

                const marks = try allocator.alloc(u32, sources.len);
                var count: usize = 0;

                for (states, marks) |state, *mark| {
                    mark.* = @intFromBool(state == .done);
                    count += mark.*;
                }

                request.marks = marks;
                request.count = count;
            }
        }
    }

    return order.toOwnedSlice(allocator);
}

pub const Paths = struct {
    const PathError = @import("../root.zig").Paths.Error;

    pub fn validateSource(allocator: std.mem.Allocator, path: []const u8, kind: @import("../root.zig").Paths.SourceKind) PathError!void {
        const normalized = try switch (kind) {
            .module => normalize(allocator, path),
            .store => normalizeStore(allocator, path),
        };

        allocator.free(normalized);
    }

    pub fn isModuleFile(path: []const u8) bool {
        const name = std.fs.path.basename(path);

        return path.len > 0 and path[0] != '/' and path[path.len - 1] != '/' and
            std.mem.indexOfAny(u8, path, "\\:\x00") == null and
            std.mem.endsWith(u8, name, ".rx") and name.len > 3 and
            !std.mem.eql(u8, name, "app.rx") and
            !std.mem.endsWith(u8, name, ".gateway.rx") and
            !std.mem.endsWith(u8, name, ".store.rx");
    }

    pub fn normalize(allocator: std.mem.Allocator, path: []const u8) PathError![]const u8 {
        if (!isModuleFile(path)) return error.InvalidPath;

        return normalizeSegments(allocator, path);
    }
    pub fn normalizeGateway(allocator: std.mem.Allocator, path: []const u8) PathError![]const u8 {
        return normalizeSpecial(allocator, path, ".gateway.rx");
    }
    pub fn normalizeStore(allocator: std.mem.Allocator, path: []const u8) PathError![]const u8 {
        return normalizeSpecial(allocator, path, ".store.rx");
    }
    fn normalizeSpecial(allocator: std.mem.Allocator, path: []const u8, suffix: []const u8) PathError![]const u8 {
        const name = std.fs.path.basename(path);

        if (path.len == 0 or path[0] == '/' or path[path.len - 1] == '/' or
            std.mem.indexOfAny(u8, path, "\\:\x00") != null or
            !std.mem.endsWith(u8, name, suffix) or name.len <= suffix.len) return error.InvalidPath;

        return normalizeSegments(allocator, path);
    }
    fn normalizeSegments(allocator: std.mem.Allocator, path: []const u8) PathError![]const u8 {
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
        if (std.mem.endsWith(u8, path, ".rx")) return isModuleFile(path);

        const name = std.fs.path.basename(path);

        return path.len > 0 and path[0] != '/' and path[path.len - 1] != '/' and
            std.mem.indexOfAny(u8, path, "\\:\x00") == null and
            name.len > 0 and !std.mem.eql(u8, name, ".") and !std.mem.eql(u8, name, "..") and
            !std.mem.eql(u8, name, "app") and
            !std.mem.endsWith(u8, name, ".gateway") and !std.mem.endsWith(u8, name, ".store");
    }
    pub fn resolve(allocator: std.mem.Allocator, owner: []const u8, reference: []const u8) PathError![]const u8 {
        const directory = std.fs.path.dirname(owner) orelse ".";

        if (!isModuleReference(reference)) return error.InvalidPath;

        const joined = try std.fmt.allocPrint(allocator, "{s}/{s}{s}", .{
            directory,
            reference,
            if (std.mem.endsWith(u8, reference, ".rx")) "" else ".rx",
        });

        defer allocator.free(joined);

        return normalize(allocator, joined);
    }
    pub fn resolveStore(allocator: std.mem.Allocator, owner: []const u8, reference: []const u8) PathError![]const u8 {
        const directory = std.fs.path.dirname(owner) orelse ".";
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
        return reference.len != 0 and reference[0] != '/' and
            std.mem.indexOfAny(u8, reference, "\\:\x00") == null and
            !std.mem.endsWith(u8, reference, ".rx");
    }
    pub fn resolveFunction(allocator: std.mem.Allocator, owner: []const u8, reference: []const u8) PathError![]const u8 {
        const directory = std.fs.path.dirname(owner) orelse ".";

        if (!isFunctionReference(reference)) return error.InvalidPath;

        const joined = try std.fmt.allocPrint(allocator, "{s}/{s}{s}", .{
            directory,
            reference,
            if (std.mem.endsWith(u8, reference, "/")) "index.zx" else if (std.mem.eql(u8, std.fs.path.basename(reference), ".") or std.mem.eql(u8, std.fs.path.basename(reference), "..")) "/index.zx" else if (std.mem.endsWith(u8, reference, ".zx")) "" else ".zx",
        });

        defer allocator.free(joined);

        return normalizeSpecial(allocator, joined, ".zx");
    }
};

pub const References = struct {
    const ast = dsl.ast;
    const Xml = @import("frontend").xml_references;
    const Target = Xml.Target;
    const Role = Xml.Role;

    pub fn indexed(entries: []const Xml.Entry, comptime graph_only: bool) ?usize {
        var end = entries.len;

        while (end != 0) {
            end -= 1;

            if (!graph_only or entries[end].graph) return end;
        }

        return null;
    }

    const Rule = struct {
        primary: []const u8 = "",
        fallback: []const u8 = "",
        target: Target = .Module,
        fallback_target: Target = .Module,
        role: Role = .Dependency,
        required: bool = false,
        package_allowed: bool = false,
        graph: bool = false,
    };
    const Selection = struct {
        attribute: *const ast.Attribute,
        target: @FieldType(Rule, "target"),
        role: @FieldType(Rule, "role"),
        package_allowed: bool,
        graph: bool,
    };

    const Result = union(enum) { skip, missing, selected: Selection };

    pub fn findSeed(node: *const ast.Node, comptime graph_only: bool) Result {
        if (node.attributes.len == 0 and graph_only) return .skip;

        const rule = select(node.name, graph_only);

        if (rule.primary.len == 0) return .skip;

        if (attribute(node, rule.primary)) |value| return .{ .selected = .{
            .attribute = value,
            .target = rule.target,
            .role = rule.role,
            .package_allowed = rule.package_allowed,
            .graph = rule.graph,
        } };

        if (rule.fallback.len != 0) {
            if (attribute(node, rule.fallback)) |value| return .{ .selected = .{
                .attribute = value,
                .target = rule.fallback_target,
                .role = rule.role,
                .package_allowed = false,
                .graph = false,
            } };
        }

        return if (rule.required) .missing else .skip;
    }
    fn attribute(node: *const ast.Node, name: []const u8) ?*const ast.Attribute {
        for (node.attributes) |*item| {
            if (std.mem.eql(u8, item.name, name)) return item;
        }

        return null;
    }

    fn select(tag: []const u8, comptime graph_only: bool) Rule {
        if (std.mem.eql(u8, tag, "Import")) return .{ .primary = "from", .required = true, .graph = true };

        if (std.mem.eql(u8, tag, "Call")) return .{
            .primary = "module",
            .fallback = if (graph_only) "" else "fn",
            .fallback_target = .Function,
            .role = .Call,
            .required = !graph_only,
            .package_allowed = true,
            .graph = true,
        };

        if (graph_only) return .{};
        if (std.mem.eql(u8, tag, "Module")) return .{ .primary = "fn", .target = .Function, .role = .Call };
        if (std.mem.eql(u8, tag, "Type")) return .{ .primary = "from", .target = .Function, .role = .TypeImport, .required = true, .package_allowed = true };
        if (std.mem.eql(u8, tag, "Store")) return .{ .primary = "from", .target = .Store };
        if (std.mem.eql(u8, tag, "Route")) return .{ .primary = "service", .required = true };

        return .{};
    }
    pub const Cursor = struct {
        const Self = @This();
        const Node = ast.Node;

        pending: []const Node = &.{},
        ancestors: std.ArrayList([]const Node) = .empty,
        pub fn reset(self: *Self, root: *const Node) void {
            std.debug.assert(self.ancestors.items.len == 0);

            self.pending = @as(*const [1]Node, @ptrCast(root));
        }

        pub fn deinit(self: *Self, allocator: std.mem.Allocator) void {
            self.ancestors.deinit(allocator);
        }
        pub fn next(self: *Self, allocator: std.mem.Allocator) std.mem.Allocator.Error!?*const Node {
            if (self.pending.len == 0) self.pending = self.ancestors.pop() orelse return null;

            const node = &self.pending[0];

            self.pending = self.pending[1..];

            if (node.children.len != 0) {
                if (self.pending.len != 0) try self.ancestors.append(allocator, self.pending);

                self.pending = node.children;
            }

            return node;
        }
    };
};
