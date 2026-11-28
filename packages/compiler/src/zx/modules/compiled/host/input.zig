const std = @import("std");
const ir = @import("zx").ir;
const memory = @import("zx").memory;
const model = @import("../../compiled.zig");
const load = @import("../load.zig");
const Origins = @import("../../nominal_origins.zig");
const borrow = @import("../../../ir/canonical/borrow.zig");
const generated = @import("generated_compiled_library");
const Request = std.meta.Child(generated.Input);
const Input = std.meta.Child(@FieldType(Request, "plan"));
const Graph = std.meta.Child(@FieldType(Input, "graph"));
const Destination = std.meta.Child(@FieldType(Input, "destination"));
const Selection = std.meta.Child(@typeInfo(@FieldType(Input, "selection")).optional.child);
const selection_fields = .{ .names = "name", .modules = "module" };
const Self = @This();

graph: GraphView.View(Graph),
types: std.meta.Child(@FieldType(Destination, "types")),
base_origins: std.meta.Child(@FieldType(Destination, "origins")),
natives: std.meta.Child(@FieldType(Destination, "natives")),
destination: Destination,
selection: Selection,
selection_rows: memory.ReadFields(selection_fields),
input: Input,
pub fn init(self: *Self, allocator: std.mem.Allocator, graph: *const model.Graph, instance: []const u8, artifact: []const u8, destination: load.Destination, seed: bool, selected: ?[]const model.PublicReference, export_buckets: ?[]u64) void {
    self.graph.init(allocator, graph);

    const origins = destination.origins.items.view();

    self.types = ir.TypeTable.borrow(@TypeOf(self.types), destination.types.view());
    self.base_origins = Origins.Table.borrow(@TypeOf(self.base_origins), origins);
    self.natives = borrow.columns(@TypeOf(self.natives), destination.native_modules.view());
    self.destination = .{ .types = &self.types, .origins = &self.base_origins, .origin_names = origins.names, .natives = &self.natives, .function_count = destination.functions.count() };

    if (selected) |values| {
        self.selection_rows = memory.borrowReadFields(selection_fields, values);
        self.selection = self.selection_rows.bind(Selection);
    }

    self.input = .{
        .graph = &self.graph.input,
        .index_capacity = if (export_buckets) |buckets| buckets.len else 0,
        .instance = instance,
        .artifact = artifact,
        .seed = seed,
        .destination = &self.destination,
        .selection = if (selected != null) &self.selection else null,
    };
}

pub const GraphView = struct {
    const initializer_fields = .{ .identities = "identity", .versions = "schema_version", .functions = "function" };

    pub fn View(comptime GraphShape: type) type {
        return struct {
            program: @import("../../../ir/canonical/validation/input.zig").Storage(std.meta.Child(@FieldType(GraphShape, "program"))),
            origins: std.meta.Child(@FieldType(GraphShape, "origins")),
            exports: ExportView(std.meta.Child(@FieldType(GraphShape, "exports"))),
            initializer_rows: memory.ReadFields(initializer_fields),
            initializers: std.meta.Child(@FieldType(GraphShape, "initializers")),
            input: GraphShape,
            pub fn init(self: *@This(), allocator: std.mem.Allocator, graph: *const model.Graph) void {
                self.program.init(allocator, &graph.program, .{});

                self.origins = Origins.Table.borrow(@TypeOf(self.origins), graph.nominal_types);

                self.exports.init(graph.exports, allocator);

                self.initializer_rows = memory.borrowReadFields(initializer_fields, graph.store_initializers);
                self.initializers = self.initializer_rows.bind(@TypeOf(self.initializers));

                self.input = .{
                    .program = &self.program.input,
                    .origins = &self.origins,
                    .origin_names = graph.nominal_types.names,
                    .exports = &self.exports.input,
                    .initializers = &self.initializers,
                };
            }
        };
    }

    const member_fields = @import("../../function_import.zig").member_fields;
    const header_fields = .{ .names = "name", .paths = "path", .functions = "function" };
    const type_fields = .{ .type_names = "name", .type_ids = "type_id" };
    const constant_fields = .{ .names = "name", .types = "type_id", .values = "value" };

    fn ExportView(comptime Target: type) type {
        const Constants = std.meta.Child(@FieldType(Target, "constants"));

        return struct {
            header: memory.ReadFields(header_fields),
            types: memory.ListFields(type_fields),
            members: std.meta.Child(@FieldType(Target, "members")),
            member_lists: memory.ListFields(member_fields),
            constant_lists: memory.ListFields(constant_fields),
            constants: Constants,
            scratch: std.mem.Allocator,
            input: Target,
            pub fn init(self: *@This(), exports: []const model.Export, scratch: std.mem.Allocator) void {
                self.header = memory.borrowReadFields(header_fields, exports);
                self.types = memory.borrowListFields(&.{"types"}, type_fields, exports);
                self.member_lists = memory.borrowListFields(&.{"members"}, member_fields, exports);
                self.members = self.member_lists.bind(@TypeOf(self.members));
                self.constant_lists = memory.borrowListFields(&.{"constants"}, constant_fields, exports);
                self.scratch = scratch;

                self.constants = .{
                    .names = @ptrCast(self.constant_lists.column("names")),
                    .types = @ptrCast(self.constant_lists.column("types")),
                    .values = @ptrCast(self.constant_lists.column("values")),
                    .scratch = @ptrCast(&self.scratch),
                };

                self.header.fill(&self.input);
                self.types.fill(&self.input);

                self.input.members = &self.members;
                self.input.constants = &self.constants;
            }
        };
    }
};
