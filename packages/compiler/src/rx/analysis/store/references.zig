const std = @import("std");
const zx = @import("zx");
const frontend = @import("frontend");
const rx = @import("rx");
const Store = @import("../store.zig");
const target = @import("../call/target.zig");
const Graph = @import("../project/source_graph/model.zig");
const Declarations = @import("../project/declarations.zig");
const generated = @import("rx_options").generated_graph;

const Row = struct {
    name: []const u8,
    path: []const u8,
    type_id: u32,
};

pub const Storage = std.MultiArrayList(Row);

/// The bindings and name descriptors are local to preparation. The strings themselves
/// are owned by the result so published getters and setters can keep using them.
pub const Scope = struct {
    names: []const []const u8 = &.{},
    paths: []const []const u8 = &.{},
    types: []const u32 = &.{},
    pub fn at(self: Scope, index: usize) Store.Binding {
        return .{
            .name = self.names[index],
            .path = self.paths[index],
            .type_id = @fromBackingInt(self.types[index]),
        };
    }
};

pub fn resolve(allocator: std.mem.Allocator, temporary: std.mem.Allocator, source: rx.ModuleSource, edges: []const Graph.Edge, sources: Graph.Sources, definitions: []const Store.Definition, issue: *?target.Diagnostic) Declarations.Error!Scope {
    if (definitions.len == 0 or edges.len == 0) return .{};

    var bindings: Storage = .empty;

    var work: Work = .{
        .allocator = allocator,
        .temporary = temporary,
        .owner = source.path,
        .references = .{ .edges = edges },
        .sources = sources,
        .definitions = definitions,
        .issue = issue,
        .bindings = &bindings,
    };

    defer if (!generated) work.namespaces.deinit(temporary);

    try Declarations.walk(source.node, .Store, &work);

    const rows = bindings.slice();

    return .{ .names = rows.items(.name), .paths = rows.items(.path), .types = rows.items(.type_id) };
}

const Work = struct {
    allocator: std.mem.Allocator,
    temporary: std.mem.Allocator,
    owner: []const u8,
    references: Graph.References,
    sources: Graph.Sources,
    definitions: []const Store.Definition,
    issue: *?target.Diagnostic,
    bindings: *Storage,
    namespaces: if (generated) void else std.StringHashMapUnmanaged(void) = if (generated) {} else .empty,
    pub fn append(self: *Work, attributes: Declarations.Attributes) Declarations.Error!void {
        const row = self.references.next(.store).row;
        const item = self.definition(row);
        const at = attributes.second orelse attributes.first;
        const name = if (attributes.second) |alias| alias.value else item.name;

        if (!seedIdentifier(name)) return self.fail(at.value_location, "Store namespace must be an identifier; use as for a different display name");
        if ((try self.namespaces.getOrPut(self.temporary, name)).found_existing) return self.fail(at.value_location, "Store namespace is already registered in this module");
        try self.publish(item, attributes.first, name);
    }
    fn definition(self: *const Work, row: usize) *const Store.Definition {
        const source = self.references.edges[row].target.source;

        return &self.definitions[self.sources.at(source).store];
    }
    pub fn publishDeclaration(self: *Work, row: usize, from: *const rx.ast.Attribute, namespace: []const u8) Declarations.Error!void {
        try self.publish(self.definition(row), from, namespace);
    }
    fn publish(self: *Work, item: *const Store.Definition, from: *const rx.ast.Attribute, namespace: []const u8) Declarations.Error!void {
        const published = if (comptime generated)
            try publishGenerated(self.allocator, self.temporary, namespace, item.objects, self.bindings)
        else
            try publishSeed(self.allocator, self.temporary, namespace, item.objects, self.bindings);

        if (!published) return self.fail(from.value_location, "Store Object names must be identifiers");
    }
    pub fn fail(self: *Work, location: rx.ast.Location, message: []const u8) Declarations.Error {
        const failed = try target.failure(self.allocator, .{ .path = self.owner, .location = location, .code = "capability", .message = message });

        self.issue.* = failed.diagnostic;

        return error.InvalidFlow;
    }
};

fn publishSeed(allocator: std.mem.Allocator, storage: std.mem.Allocator, scope: []const u8, objects: []const Store.Object, bindings: *Storage) std.mem.Allocator.Error!bool {
    for (objects) |*object| {
        if (!seedIdentifier(object.name)) return false;

        try bindings.append(storage, .{
            .name = try std.fmt.allocPrint(allocator, "$store.{s}.{s}", .{ scope, object.name }),
            .path = object.identity,
            .type_id = @backingInt(object.initial.output_type),
        });
    }

    return true;
}

fn seedIdentifier(name: []const u8) bool {
    return frontend.binding_path.valid(name) and std.mem.indexOfAny(u8, name, ".$") == null;
}

const memory = zx.memory;
const binding_rule = @import("generated_rx_store_reference_bindings");
const Input = std.meta.Child(binding_rule.Input);
const Object = Store.Object;

fn publishGenerated(allocator: std.mem.Allocator, storage: std.mem.Allocator, scope: []const u8, objects: []const Object, bindings: *Storage) std.mem.Allocator.Error!bool {
    if (objects.len == 0) return true;

    const names = memory.borrowTextColumn("name", objects);
    const identities = memory.borrowTextColumn("identity", objects);
    const ids = memory.borrowNestedColumn(zx.ir.TypeId, &.{ "initial", "output_type" }, objects);

    const input: Input = .{
        .scope = scope,
        .objects = &.{ .names = @ptrCast(&names), .identities = @ptrCast(&identities), .ids = @ptrCast(&ids), .count = objects.len },
    };

    const result = zx.columns.invoke(binding_rule.executeValue, allocator, &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
        else => unreachable,
    };

    defer if (result.rows.len != 0) allocator.free(result.rows);

    if (!result.valid) {
        for (result.rows) |row| allocator.free(row.name);

        return false;
    }

    try bindings.ensureUnusedCapacity(storage, result.rows.len);

    for (result.rows) |row| {
        bindings.appendAssumeCapacity(.{
            .name = row.name,
            .path = row.path,
            .type_id = row.type_id,
        });
    }

    return true;
}

pub const Bindings = struct {
    const InferenceGraph = @import("../inference/types.zig");
    const InferenceScope = @import("../inference/scope.zig");
    const Typed = @import("frontend").expressions.BindingStorage;
    const Binding = @import("../store.zig").Binding;

    pub const Columns = struct {
        names: zx.memory.TextColumn,
        types: zx.memory.ReadColumn,
        count: usize,
        pub fn init(getters: []const Binding) Columns {
            return .{
                .names = zx.memory.borrowTextColumn("name", getters),
                .types = zx.memory.borrowReadColumn(zx.ir.TypeId, "type_id", getters),
                .count = getters.len,
            };
        }
        pub fn view(self: *const Columns, comptime Target: type) Target {
            return .{ .names = @ptrCast(&self.names), .types = @ptrCast(&self.types), .count = self.count };
        }
    };
    pub fn infer(graph: *InferenceGraph, scope: *InferenceScope.Storage, allocator: std.mem.Allocator, getters: []const Binding, span: zx.Span) zx.Error!void {
        if (getters.len == 0) return;

        if (comptime !generated) {
            for (getters) |getter| {
                try scope.append(allocator, .{ .name = getter.name, .value = try graph.known(getter.type_id, span) });
            }

            return;
        }

        const first = scope.len;

        try scope.ensureUnusedCapacity(allocator, getters.len);

        var rows = scope.slice();

        rows.len = first + getters.len;

        const names = rows.items(.name)[first..];
        const values: []u32 = @ptrCast(rows.items(.value)[first..]);
        const spans = rows.items(.span)[first..];
        const columns = Columns.init(getters);
        var next: usize = 0;

        while (next < getters.len) {
            const end = try write(allocator, &columns, graph, next, names, values);

            @memset(spans[next..end], .{ .start = 0, .end = 0 });

            scope.len = first + end;

            if (end == getters.len) return;
            try @import("../inference/known.zig").registerMembers(graph, &.{@backingInt(getters[end].type_id)}, span);

            next = end;
        }
    }
    pub fn typed(scope: *Typed, allocator: std.mem.Allocator, getters: []const Binding) std.mem.Allocator.Error!void {
        if (getters.len == 0) return;

        if (comptime !generated) {
            for (getters) |getter| try scope.append(allocator, .{ .name = getter.name, .type_id = getter.type_id });

            return;
        }

        const first = scope.len;

        try scope.ensureUnusedCapacity(allocator, getters.len);

        var rows = scope.slice();
        rows.len = first + getters.len;

        const written = try write(allocator, &Columns.init(getters), null, 0, rows.items(.name)[first..], @ptrCast(rows.items(.type_id)[first..]));

        std.debug.assert(written == getters.len);

        scope.len = rows.len;
    }
    fn write(allocator: std.mem.Allocator, columns: *const Columns, graph: ?*InferenceGraph, first: usize, names: [][]const u8, values: []u32) std.mem.Allocator.Error!usize {
        var buffer: [1024]u8 align(@alignOf(u64)) = undefined;
        var backing = std.heap.BufferFirstAllocator.init(&buffer, allocator);
        var arena = std.heap.ArenaAllocator.init(backing.allocator());

        defer arena.deinit();

        const rule = @import("generated_rx_store_scope_bindings");
        const ScopeInput = std.meta.Child(rule.Input);
        const Known = std.meta.Child(@typeInfo(@FieldType(ScopeInput, "known")).optional.child);
        const known = if (graph) |g| g.pending.known_types.borrow(Known) else undefined;

        const input: ScopeInput = .{
            .getters = &columns.view(std.meta.Child(@FieldType(ScopeInput, "getters"))),
            .known = if (graph != null) &known else null,
            .first = first,
        };

        const result = zx.columns.invoke(rule.executeValue, arena.allocator(), &input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.IntegerOverflow, error.Overflow => return error.OutOfMemory,
            else => unreachable,
        };

        for (result.rows, 0..) |row, offset| {
            names[first + offset] = row.name;
            values[first + offset] = row.value;
        }

        return @intCast(result.next);
    }
};
