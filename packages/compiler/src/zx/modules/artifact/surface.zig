const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Binding = @import("../function_import.zig");
const Nodes = @import("nodes.zig");
const names = ir.Export;
const memory = zx.memory;
const constant_value = @import("../../analysis/constants/input.zig");
const ConstantRows = @import("../../analysis/constants/input.zig").Rows;

pub const Owned = struct {
    types: []ir.Export,
    constants: []ir.Constant,
    pub fn takeTypes(allocator: std.mem.Allocator, rows: anytype) std.mem.Allocator.Error![]ir.Export {
        const types = try allocator.alloc(ir.Export, rows.len);

        for (types, rows) |*slot, row| slot.* = .{ .name = row.name, .type_id = @fromBackingInt(row.type_id) };

        return types;
    }
    pub fn takeConstants(allocator: std.mem.Allocator, rows: anytype) std.mem.Allocator.Error![]ir.Constant {
        const constants = allocator.alloc(ir.Constant, rows.len) catch |err| {
            for (rows) |row| {
                allocator.free(row.name);

                if (row.value.kind == .String) allocator.free(row.value.text);
            }

            return err;
        };

        for (constants, rows) |*slot, row| slot.* = .{ .name = row.name, .type_id = @fromBackingInt(row.value.type_id), .value = constant_value.view(row.value) };

        return constants;
    }
    pub fn materialize(allocator: std.mem.Allocator, rows: anytype) std.mem.Allocator.Error!Owned {
        const types = try takeTypes(allocator, rows.types);

        errdefer allocator.free(types);

        return .{ .types = types, .constants = try takeConstants(allocator, rows.constants) };
    }
    pub fn artifact(allocator: std.mem.Allocator, digest: [32]u8, published: anytype) std.mem.Allocator.Error!@import("../artifact.zig").Module {
        const description = @import("../artifact.zig").FunctionPublication.Descriptors;
        const Record = @import("../module_record.zig");
        const Origins = @import("../nominal_origins.zig").Table;
        const exports = try materialize(allocator, published.surface.exported);
        const imported_rows = try materialize(allocator, published.surface.imported);

        return .{
            .path = published.path,
            .source_digest = digest,
            .dependencies = try Record.materializedImports(allocator, published.dependencies),
            .types = zx.columns.view(ir.TypeTable, published.table),
            .nominal_types = zx.columns.view(Origins, published.origins),
            .native_modules = zx.columns.view(ir.NativeModuleTable, published.natives),
            .functions = zx.columns.view(ir.SignatureTable, published.signatures),
            .exports = exports.types,
            .constant_exports = exports.constants,
            .constant_imports = imported_rows.constants,
            .type_imports = imported_rows.types,
            .function_imports = try Binding.takePublished(allocator, published.surface.function_imports),
            .members = try Binding.takePublished(allocator, published.surface.members),
            .function = if (published.function) |value| try description.function(allocator, value) else null,
            .stores = if (published.stores) |value| zx.columns.view(ir.StoreTable, value) else .{},
        };
    }
};

fn ptrOrVal(comptime T: type, value: anytype) T {
    return if (comptime @typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .one) value else value.*;
}

pub fn Publication(comptime Input: type) type {
    const Exports = zx.facade.DerefOne(@FieldType(Input, "exports"));
    const Constants = zx.facade.DerefOne(@FieldType(Input, "constants"));

    return struct {
        const Self = @This();
        export_rows: names.NameRows,
        export_source: Exports,
        constant_rows: ConstantRows,
        constant_source: Constants,
        mapping: zx.facade.DerefOne(@FieldType(Input, "types")),
        declaration_ids: memory.ReadColumn = undefined,
        input: Input,
        pub fn init(self: *Self, export_rows: []const ir.Export, constant_rows: []const ir.Constant, types: Nodes.TypeMap) void {
            self.export_rows = names.borrowNames(export_rows);
            self.export_source = names.viewNames(Exports, &self.export_rows);
            self.constant_rows = ConstantRows.borrow(constant_rows);
            self.constant_source = self.constant_rows.view(Constants);
            self.mapping = Nodes.typeMapping(@TypeOf(self.mapping), types);

            self.input = .{
                .types = ptrOrVal(@FieldType(Input, "types"), &self.mapping),
                .exports = ptrOrVal(@FieldType(Input, "exports"), &self.export_source),
                .export_type_ids = null,
                .constants = ptrOrVal(@FieldType(Input, "constants"), &self.constant_source),
                .constant_type_ids = null,
            };
        }

        pub fn declarations(self: *Self, comptime Shape: type, exported: []const ir.Export, constant_rows: []const ir.Constant, types: Nodes.TypeMap, prefix: usize) Shape {
            self.init(exported, constant_rows, types);

            self.declaration_ids = memory.borrowReadColumn(ir.TypeId, "type_id", exported);

            return .{
                .rows = ptrOrVal(@FieldType(Shape, "rows"), &self.input),
                .export_types = zx.columns.pointer(@FieldType(Shape, "export_types"), @as(*const memory.ReadColumn, &self.declaration_ids)),
                .prefix = prefix,
            };
        }
    };
}

pub fn RetainedEntry(comptime Entry: type) type {
    const Candidate = zx.facade.DerefOne(@typeInfo(@FieldType(Entry, "candidate")).optional.child);
    const Body = zx.facade.DerefOne(@FieldType(Candidate, "source"));
    const identity = @import("../artifact.zig").FunctionPublication.Descriptors.identity;

    return struct {
        current: Body,
        last: Body,
        candidate: Candidate,
        calls: zx.facade.DerefOne(@FieldType(Candidate, "call_rows")),
        pub fn bind(self: *@This(), program: *const ir.Program, tail: *const ir.FunctionTable, prefix: usize, next: usize, mapping: @FieldType(Entry, "functions")) Entry {
            const count = tail.count();

            if (count != 0) {
                const row = count - 1;
                self.current = identity(Body, ir.FunctionView.borrow(program));
                self.last = identity(Body, ir.FunctionView.at(tail, row));
                self.calls = zx.columns.view(@TypeOf(self.calls), program.expressions);

                self.candidate = .{
                    .source = ptrOrVal(@FieldType(Candidate, "source"), &self.current),
                    .last = ptrOrVal(@FieldType(Candidate, "last"), &self.last),
                    .call_rows = ptrOrVal(@FieldType(Candidate, "call_rows"), &self.calls),
                    .function = @intCast(prefix + row),
                    .native = tail.externals[row] != null,
                };
            }

            return .{
                .candidate = if (count != 0) ptrOrVal(@typeInfo(@FieldType(Entry, "candidate")).optional.child, &self.candidate) else null,
                .type_only = program.type_only,
                .next = next,
                .functions = mapping,
            };
        }
    };
}
