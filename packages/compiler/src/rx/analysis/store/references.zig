const std = @import("std");
const zx = @import("zx");
const frontend = @import("frontend");
const rx = @import("rx");
const Store = @import("../store.zig");
const target = @import("../call/target.zig");
const Graph = @import("../project/source_graph/model.zig");
const Declarations = @import("../project/prepare.zig").Declarations;
const generated = @import("rx_options").generated_graph;
const scope_rule = if (generated) @import("generated_rx_store_scope_bindings") else void;
const ScopeInput = if (generated) std.meta.Child(scope_rule.Input) else void;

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

    var work: Work = .{
        .allocator = allocator,
        .temporary = temporary,
        .owner = source.path,
        .references = .{ .edges = edges },
        .sources = sources,
        .definitions = definitions,
        .issue = issue,
    };

    defer if (!generated) work.namespaces.deinit(temporary);

    try Declarations.walk(source.node, .Store, &work);

    const rows = work.bindings.slice();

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
    bindings: Storage = .empty,
    namespaces: if (generated) void else std.StringHashMapUnmanaged(void) = if (generated) {} else .empty,
    pub fn append(self: *Work, attributes: Declarations.Attributes) Declarations.Error!void {
        const row = self.references.next(.store).row;
        const item = self.definition(row);
        const at = attributes.second orelse attributes.first;
        const name = if (attributes.second) |alias| alias.value else item.name;

        if (!seedIdentifier(name)) return self.fail(at.value_location, "Store namespace must be an identifier; use as for a different display name");
        if ((try self.namespaces.getOrPut(self.temporary, name)).found_existing) return self.fail(at.value_location, "Store namespace is already registered in this module");

        if (!try publishSeed(self.allocator, self.temporary, name, item.objects, &self.bindings)) {
            return self.fail(attributes.first.value_location, "Store Object names must be identifiers");
        }
    }
    fn definition(self: *const Work, row: usize) *const Store.Definition {
        const source = self.references.edges[row].target.source;

        return &self.definitions[self.sources.at(source).store];
    }
    pub fn publishDeclaration(self: *Work, row: usize, from: *const rx.ast.Attribute, namespace: []const u8) Declarations.Error!void {
        const objects = self.definition(row).objects;

        if (objects.len == 0) return;

        const identities = zx.memory.borrowTextColumn("identity", objects);
        const columns: Bindings.Columns = .{ .names = zx.memory.borrowTextColumn("name", objects), .types = zx.memory.borrowNestedColumn(zx.ir.TypeId, &.{ "initial", "output_type" }, objects), .count = objects.len };
        const Publication = std.meta.Child(std.meta.Child(@FieldType(ScopeInput, "publication")));
        const publication = zx.columns.view(Publication, .{ .scope = namespace, .identities = &identities });
        const result = try executeScope(self.temporary, &.{ .getters = &columns.view(std.meta.Child(@FieldType(ScopeInput, "getters"))), .known = null, .publication = &publication });
        const published = result.publication.?;

        if (!published.valid) return self.fail(from.value_location, "Store Object names must be identifiers");
        try self.bindings.ensureUnusedCapacity(self.temporary, published.rows.len);

        for (published.rows) |object| {
            self.bindings.appendAssumeCapacity(.{ .name = try self.allocator.dupe(u8, object.name), .path = object.path, .type_id = object.type_id });
        }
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

        try write(allocator, &Columns.init(getters), .{ .graph = graph, .span = span }, rows.items(.name)[first..], @ptrCast(rows.items(.value)[first..]));

        @memset(rows.items(.span)[first..], .{ .start = 0, .end = 0 });

        scope.len = rows.len;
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

        try write(allocator, &Columns.init(getters), null, rows.items(.name)[first..], @ptrCast(rows.items(.type_id)[first..]));

        scope.len = rows.len;
    }
    fn write(allocator: std.mem.Allocator, columns: *const Columns, inference: anytype, names: [][]const u8, values: []u32) !void {
        var buffer: [1024]u8 align(@alignOf(u64)) = undefined;
        var backing = std.heap.BufferFirstAllocator.init(&buffer, allocator);
        var arena = std.heap.ArenaAllocator.init(backing.allocator());

        defer arena.deinit();

        const Known = std.meta.Child(@typeInfo(@FieldType(ScopeInput, "known")).optional.child);
        const infer_types = @TypeOf(inference) != @TypeOf(null);
        var known = if (infer_types) inference.graph.knownView(Known) else {};

        const input: ScopeInput = .{
            .getters = &columns.view(std.meta.Child(@FieldType(ScopeInput, "getters"))),
            .known = if (infer_types) &known else null,
            .publication = null,
        };

        var result = try executeScope(arena.allocator(), &input);

        if (infer_types and result.missing.len != 0) {
            _ = try inference.graph.registerKnown(result.missing, null, inference.span);
            known = inference.graph.knownView(Known);
            result = try executeScope(arena.allocator(), &input);
        }

        for (result.rows, names, values) |row, *name, *value| {
            name.* = row.name;
            value.* = row.value;
        }
    }
};

fn executeScope(allocator: std.mem.Allocator, input: scope_rule.Input) std.mem.Allocator.Error!scope_rule.Output {
    return scope_rule.executeIn(allocator, input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
        else => unreachable,
    };
}
