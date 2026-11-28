const std = @import("std");
const memory = @import("zx").memory;
const model = @import("../../compiled.zig");
const Origins = @import("../../nominal_origins.zig");
const initializer_fields = .{ .identities = "identity", .versions = "schema_version", .functions = "function" };

pub fn View(comptime Graph: type) type {
    return struct {
        program: @import("../../../ir/canonical/validation/input.zig").Storage(std.meta.Child(@FieldType(Graph, "program"))),
        origins: std.meta.Child(@FieldType(Graph, "origins")),
        exports: ExportView(std.meta.Child(@FieldType(Graph, "exports"))),
        initializer_rows: memory.ReadFields(initializer_fields),
        initializers: std.meta.Child(@FieldType(Graph, "initializers")),
        input: Graph,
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
