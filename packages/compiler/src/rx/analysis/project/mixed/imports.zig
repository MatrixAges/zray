const std = @import("std");
const frontend = @import("frontend");
const zx = @import("zx");
const State = @import("state.zig");
const Edge = @import("../source_graph/model.zig").Edge;
const Binding = std.meta.Child(@FieldType(frontend.ResolvedImports, "imports"));
const Signature = frontend.project.signature_project.Module;
const Selection = frontend.project.import_binding;
const Parse = frontend.project.ParseCache.ModuleResult;
const rule = zx.facade.Operation(@import("generated_execution_rx_facade"), "RxMixedImportBindings", "rx_mixed_import_bindings");
const Input = std.meta.Child(rule.Input);
const Rows = std.meta.Child(@FieldType(Input, "rows"));
const PublishedMembers = std.meta.Child(@FieldType(Rows, "members"));
const FunctionRow = std.meta.Elem(@FieldType(Input, "functions"));

pub const Result = struct { functions: []const Binding, published: []const Binding };

pub fn collect(state: *State, allocator: std.mem.Allocator, parsed: *const Parse, index: usize, signature: *const Signature, source_text: []const u8) State.Error!Result {
    const edges = state.graph.modules.items(.dependencies)[index];

    const count = switch (parsed.*) {
        .native => |parsed_source| nativeHeader(parsed_source).importCount(),
        .indexed => |*indexed| indexed.header().importCount(),
    };

    if (edges.len != count) return state.fail(.{ .offset = 0, .line = 1, .column = 1 }, "source import declarations do not match the dependency graph");
    if (count == 0) return .{ .functions = signature.function_imports, .published = signature.reexport_functions };

    var bindings: Bindings = .{
        .state = state,
        .parsed = parsed,
        .edges = edges,
        .source_text = source_text,
    };

    return collectSource(&bindings, allocator, signature);
}

const Bindings = struct {
    state: *State,
    parsed: *const Parse,
    edges: []const Edge,
    source_text: []const u8,
    default_member: ?Binding = null,
    members: Selection.Members = undefined,
    request: Selection.Request.Storage = undefined,
    rows: Rows = undefined,
    readable: Binding.Readable = undefined,
    namespaces: std.meta.Child(@FieldType(Rows, "namespaces")) = undefined,
    fallback: std.meta.Child(std.meta.Child(@FieldType(PublishedMembers, "fallback"))) = undefined,
    published_members: PublishedMembers = undefined,
    named: std.meta.Child(@FieldType(PublishedMembers, "named")) = undefined,
    fn dependency(self: *Bindings, index: usize) State.Error!?Selection.Symbols {
        const state = self.state;
        const edge = self.edges[index];

        const function, const types, const constants, const members = switch (edge.target) {
            .native => return null,
            .source => |source| source_block: {
                const loaded = state.finished.get(source) orelse return state.fail(edge.locate(self.source_text), "source function dependency has not been analyzed in its required context");

                break :source_block .{ state.finished.function(source), loaded.exports, loaded.constant_exports, loaded.members };
            },
            .compiled => |target| compiled_block: {
                const loaded = try state.loadLibrary(target, edge.location, self.source_text);

                break :compiled_block .{ loaded.function, loaded.types, loaded.constants, loaded.members };
            },
        };

        self.default_member = if (function) |id| own: {
            const row = @backingInt(id);

            break :own .{ .name = "", .id = id, .input_type = @fromBackingInt(state.functions.input_types.items[row]), .output_type = @fromBackingInt(state.functions.output_types.items[row]) };
        } else null;

        self.members = .{ .default = if (self.default_member) |*value| value else null, .named = members };

        return .{ .target = if (edge.target == .source) .source else .compiled, .types = state.types.items.view(), .exports = types, .constants = constants, .functions = self.members.names() };
    }
    fn reject(self: *Bindings, row: usize, message: []const u8) State.Error {
        return self.state.fail(self.edges[row].locate(self.source_text), message);
    }
    fn open(self: *Bindings, header: anytype, row: usize) State.Error!?*const Rows {
        const item = frontend.project.import_view.get(header, row);

        if (item.kind == .type_only) return null;

        const symbols = try self.dependency(row) orelse return null;

        _ = self.request.init(item, &symbols);
        self.readable = Binding.Readable.borrowRows(self.members.named);
        self.namespaces = zx.columns.view(@TypeOf(self.namespaces), zx.memory.borrowReadColumn(?[]const u8, "namespace", self.members.named));
        self.named = self.readable.view(@TypeOf(self.named));

        self.published_members = .{
            .named = &self.named,
            .fallback = if (self.members.default) |member| bound: {
                self.fallback = member.borrow(@TypeOf(self.fallback));

                break :bound &self.fallback;
            } else null,
        };

        self.rows = .{ .members = &self.published_members, .namespaces = &self.namespaces, .exported = item.exported };

        return &self.rows;
    }
};

fn collectSource(bindings: *Bindings, allocator: std.mem.Allocator, signature: *const Signature) State.Error!Result {
    const scratch = &bindings.state.import_scratch;
    defer _ = scratch.reset(.{ .retain_with_limit = 256 << 10 });
    const temporary = scratch.allocator();
    const symbols: *const @TypeOf(bindings.request.input) = &bindings.request.input;
    var functions: []const FunctionRow = &.{};
    var published: []const FunctionRow = &.{};

    for (0..bindings.edges.len) |row| {
        const rows = switch (bindings.parsed.*) {
            .native => |parsed| try bindings.open(nativeHeader(parsed), row),
            .indexed => |*indexed| try bindings.open(indexed.header(), row),
        } orelse continue;

        const input: Input = .{
            .functions = functions,
            .published = published,
            .rows = rows,
            .symbols = zx.columns.pointer(@FieldType(Input, "symbols"), symbols),
        };

        const outcome = rule.executeIn(temporary, &input) catch |err| switch (@as(anyerror, err)) {
            error.OutOfMemory, error.Overflow => return error.OutOfMemory,
            else => unreachable,
        };

        if (outcome.message) |message| return bindings.reject(row, message);

        functions = outcome.functions;
        published = outcome.published;
    }

    return .{
        .functions = try retain(allocator, signature.function_imports, functions),
        .published = try retain(allocator, signature.reexport_functions, published),
    };
}

fn retain(allocator: std.mem.Allocator, prefix: []const Binding, rows: anytype) std.mem.Allocator.Error![]const Binding {
    if (rows.len == 0) return prefix;

    const count = std.math.add(usize, prefix.len, rows.len) catch return error.OutOfMemory;
    const result = try allocator.alloc(Binding, count);

    @memcpy(result[0..prefix.len], prefix);

    for (result[prefix.len..], rows) |*slot, row| {
        slot.* = try zx.columns.bridge(Binding, allocator, row);
        slot.name = try allocator.dupe(u8, row.name);
    }

    return result;
}

fn nativeHeader(parsed: @FieldType(Parse, "native")) zx.syntax.header.Native {
    return .{ .program = parsed.value.parsed.ast };
}
