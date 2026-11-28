const std = @import("std");
const zx = @import("zx");
const frontend = @import("frontend");
const ir = zx.ir;
const memory = zx.memory;
const model = @import("../root.zig");
const Member = frontend.project.FunctionImport;
const Nodes = frontend.ArtifactNodes;
const Error = frontend.project.artifact.Error || error{ConflictingInterface};
const generated = @import("parser_options").generated_parser;

pub fn publish(allocator: std.mem.Allocator, exports: []model.Export, index: usize, source: model.Input, entry: ?ir.FunctionId, nodes: *Nodes) Error!void {
    const program = &source.analysis.value.ir;

    if (comptime !generated) {
        const types = try completeSeedInterface(allocator, program.*, nodes.types);
        const constants = try nodes.constants(program.constant_exports);
        const bindings = try completeSeedMembers(allocator, source.analysis, program.file_name, nodes);

        exports[index] = .{
            .name = try allocator.dupe(u8, source.name),
            .path = try allocator.dupe(u8, program.file_name),
            .function = entry,
            .types = types,
            .constants = constants,
            .members = bindings,
        };

        return;
    }

    const rule = @import("generated_library_source_exports");
    const Input = std.meta.Child(rule.Input);
    const Types = std.meta.Child(@FieldType(Input, "types"));
    const Constants = std.meta.Child(@FieldType(Input, "constants"));
    const Mapping = std.meta.Child(@FieldType(Constants, "types"));
    const MemberInput = std.meta.Child(@FieldType(Input, "members"));
    const type_rows = memory.borrowNamedRows("type_id", program.exports);

    const types: Types = .{
        .source = @ptrCast(&type_rows),
        .count = type_rows.len,
        .mapping = @ptrCast(nodes.types.mapped),
        .input_type = @backingInt(program.input_type),
        .output_type = @backingInt(program.output_type),
        .executable = !program.type_only,
    };

    const values = frontend.ConstantRows.borrow(program.constant_exports);
    const constant_source = values.view(std.meta.Child(@FieldType(Constants, "source")));
    const mapping = Nodes.typeMapping(Mapping, nodes.types);

    const constants: Constants = .{
        .source = &constant_source,
        .types = &mapping,
    };

    var member_input: MemberView(MemberInput) = undefined;

    member_input.init(source.analysis, program.file_name, nodes);

    const input: Input = .{
        .types = &types,
        .constants = &constants,
        .members = &member_input.input,
        .row = &.{
            .name = source.name,
            .path = program.file_name,
        },
    };

    const result = rule.executeIn(allocator, &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidModule,
    };

    switch (result.status) {
        .Valid => {
            const public_types = try allocator.alloc(ir.Export, result.exports.len);

            for (result.exports, public_types) |item, *slot| {
                slot.* = .{ .name = item.name, .type_id = @fromBackingInt(item.type_id) };
            }

            exports[index] = .{
                .name = result.name,
                .path = result.path,
                .function = entry,
                .types = public_types,
                .constants = try ownConstants(allocator, result.constants),
                .members = try Member.takePublished(allocator, result.members),
            };
        },
        .ConflictingInterface => return error.ConflictingInterface,
        .InvalidModule => return error.InvalidModule,
    }
}

fn ownConstants(allocator: std.mem.Allocator, rows: anytype) std.mem.Allocator.Error![]const ir.Constant {
    const result = try allocator.alloc(ir.Constant, rows.len);

    for (rows, result) |row, *slot| {
        const value = row.value;

        slot.* = .{
            .name = try allocator.dupe(u8, row.name),
            .type_id = @fromBackingInt(value.type_id),
            .value = switch (value.kind) {
                .Integer => if (value.negative) .{ .negative_integer = value.integer } else .{ .integer = value.integer },
                .Float => .{ .float = value.floating },
                .String => .{ .string = try allocator.dupe(u8, value.text) },
                .Boolean => .{ .boolean = value.boolean },
                .EnumValue => .{ .enumeration = value.enumeration },
                else => unreachable,
            },
        };
    }

    return result;
}

fn completeSeedInterface(allocator: std.mem.Allocator, program: ir.Program, types: Nodes.TypeMap) Error![]const ir.Export {
    var exports: std.ArrayList(ir.Export) = .empty;

    for (program.exports) |item| try exports.append(allocator, .{ .name = try allocator.dupe(u8, item.name), .type_id = try types.include(item.type_id) });

    if (!program.type_only) {
        for ([_]ir.Export{ .{ .name = "Input", .type_id = program.input_type }, .{ .name = "Output", .type_id = program.output_type } }) |signature| {
            const type_id = try types.include(signature.type_id);
            var found = false;

            for (exports.items) |item| if (std.mem.eql(u8, item.name, signature.name)) {
                if (item.type_id != type_id) return error.ConflictingInterface;

                found = true;
            };

            if (!found) try exports.append(allocator, .{ .name = try allocator.dupe(u8, signature.name), .type_id = type_id });
        }
    }

    return exports.items;
}

const member_fields = .{
    .names = "name",
    .intrinsics = "intrinsic",
    .ids = "id",
    .inputs = "input_type",
    .outputs = "output_type",
};

fn MemberView(comptime Input: type) type {
    const Publication = std.meta.Child(@FieldType(Input, "public_members"));
    const Source = std.meta.Child(@FieldType(Publication, "source"));
    const Records = std.meta.Child(@FieldType(Input, "records"));
    const Members = std.meta.Child(@FieldType(Input, "members"));
    const Mapping = std.meta.Child(@FieldType(Publication, "functions"));

    return struct {
        const Self = @This();

        paths: memory.TextColumn,
        direct: memory.ReadFields(member_fields),
        lists: memory.ListFields(member_fields),
        source: Source,
        members: Members,
        records: Records,
        mapping: Mapping,
        publication: Publication,
        input: Input,
        pub fn init(self: *Self, analysis: *const frontend.AnalysisResult, entry_path: []const u8, nodes: *const Nodes) void {
            self.direct = memory.borrowReadFields(member_fields, analysis.public_functions);
            self.lists = memory.borrowListFields(&.{ "reexports", "functions" }, member_fields, analysis.modules);
            self.source = self.direct.bind(Source);
            self.members = self.lists.bind(Members);
            self.paths = memory.borrowTextColumn("path", analysis.modules);
            const range = nodes.functions.range;
            self.mapping = .{ .kind = .Range, .dense = &.{}, .sparse = &.{}, .planned = &.{}, .first = range.first, .prefix = range.prefix, .count = range.count };
            self.records = .{ .paths = @ptrCast(&self.paths), .count = analysis.modules.len, .entry_path = entry_path };

            self.publication = .{
                .source = &self.source,
                .selection = null,
                .type_ids = @ptrCast(nodes.types.mapped),
                .functions = &self.mapping,
                .anonymous = .Keep,
            };

            self.input = .{
                .public_members = &self.publication,
                .records = &self.records,
                .members = &self.members,
            };
        }
    };
}

fn completeSeedMembers(owned: std.mem.Allocator, analysis: *const frontend.AnalysisResult, entry_path: []const u8, nodes: *Nodes) Error![]const Member {
    var result: std.ArrayList(Member) = .empty;

    try appendSeedMembers(owned, &result, analysis.public_functions, false, nodes);

    for (analysis.modules) |record| {
        if (std.mem.eql(u8, record.path, entry_path)) try appendSeedMembers(owned, &result, record.reexports.functions, true, nodes);
    }

    return result.items;
}

fn appendSeedMembers(owned: std.mem.Allocator, result: *std.ArrayList(Member), source: []const Member, barrel: bool, nodes: *Nodes) Error!void {
    for (source) |item| {
        if (barrel and item.name.len == 0 and item.intrinsic == null) continue;

        var member = item;
        member.namespace = null;
        member.name = try owned.dupe(u8, item.name);
        member.id = if (item.id) |id| try nodes.functionId(id) else null;
        member.input_type = if (item.input_type) |id| try nodes.types.include(id) else null;
        member.output_type = if (item.output_type) |id| try nodes.types.include(id) else null;

        try result.append(owned, member);
    }
}
