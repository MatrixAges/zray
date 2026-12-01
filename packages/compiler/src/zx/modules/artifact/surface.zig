const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const Binding = @import("../function_import.zig");
const Nodes = @import("nodes.zig");
const names = ir.Export;
const memory = zx.memory;
const constant_value = @import("../../analysis/constants/input.zig");
const ConstantRows = @import("../../analysis/constants/input.zig").Rows;

pub fn ownConstants(allocator: std.mem.Allocator, rows: anytype) std.mem.Allocator.Error![]ir.Constant {
    const result = try allocator.alloc(ir.Constant, rows.len);
    var written: usize = 0;

    errdefer {
        releaseConstants(allocator, result[0..written]);
        allocator.free(result);
    }

    for (rows, result) |row, *slot| {
        const name = try allocator.dupe(u8, row.name);

        errdefer allocator.free(name);

        slot.* = .{
            .name = name,
            .type_id = @fromBackingInt(row.value.type_id),
            .value = try constant_value.own(allocator, row.value),
        };

        written += 1;
    }

    return result;
}

fn releaseConstants(allocator: std.mem.Allocator, rows: []const ir.Constant) void {
    for (rows) |row| {
        allocator.free(row.name);

        if (row.value == .string) allocator.free(row.value.string);
    }
}

pub fn Publication(comptime Input: type) type {
    const Exports = std.meta.Child(@FieldType(Input, "exports"));
    const Constants = std.meta.Child(@FieldType(Input, "constants"));

    return struct {
        const Self = @This();
        export_rows: names.NameRows,
        export_source: Exports,
        export_target: []ir.Export,
        export_count: usize,
        written: usize,
        constant_rows: ConstantRows,
        constant_source: Constants,
        constant_target: []const ir.Constant,
        mapping: std.meta.Child(@FieldType(Input, "types")),
        declaration_ids: memory.ReadColumn = undefined,
        input: Input,
        pub fn init(self: *Self, export_rows: []const ir.Export, constant_rows: []const ir.Constant, types: Nodes.TypeMap) void {
            self.export_rows = names.borrowNames(export_rows);
            self.export_source = names.viewNames(Exports, &self.export_rows);
            self.export_target = &.{};
            self.export_count = export_rows.len;
            self.written = 0;
            self.constant_rows = ConstantRows.borrow(constant_rows);
            self.constant_source = self.constant_rows.view(Constants);
            self.constant_target = &.{};
            self.mapping = Nodes.typeMapping(@TypeOf(self.mapping), types);

            self.input = .{
                .types = &self.mapping,
                .exports = &self.export_source,
                .constants = &self.constant_source,
            };
        }

        pub fn declarations(self: *Self, comptime Shape: type, exported: []const ir.Export, constant_rows: []const ir.Constant, types: Nodes.TypeMap, prefix: usize) Shape {
            self.init(exported, constant_rows, types);

            self.declaration_ids = memory.borrowReadColumn(ir.TypeId, "type_id", exported);

            return .{
                .rows = &self.input,
                .export_types = @ptrCast(&self.declaration_ids),
                .prefix = prefix,
            };
        }
        pub fn publishExport(self: *Self, allocator: std.mem.Allocator, entry: anytype) std.mem.Allocator.Error!void {
            if (entry.constants) |rows| {
                self.constant_target = try ownConstants(allocator, rows);

                return;
            }

            if (self.export_target.len == 0) self.export_target = try allocator.alloc(ir.Export, self.export_count);

            self.export_target[@intCast(entry.row)] = .{ .name = try allocator.dupe(u8, entry.name), .type_id = @fromBackingInt(entry.id) };

            self.written += 1;
        }

        const Host = struct {
            surface: *Self,
            allocator: std.mem.Allocator,
            functions: *ir.FunctionStorage,
            function_allocator: std.mem.Allocator,
            scratch: ?std.mem.Allocator = null,
            pub fn zxScratchBacking(self: *const Host) ?std.mem.Allocator {
                return self.scratch;
            }
            pub fn commit(self: *Host, pending: anytype) std.mem.Allocator.Error!void {
                const function_rows = @import("../artifact.zig").FunctionPublication;

                inline for (@typeInfo(@TypeOf(pending)).@"struct".field_names) |name| {
                    if (@field(pending, name)) |row| {
                        if (comptime function_rows.pendingType(@TypeOf(row))) {
                            try function_rows.commit(self.functions, self.function_allocator, row);
                        } else {
                            try self.surface.publishExport(self.allocator, row);
                        }
                    }
                }
            }
        };
        pub fn host(self: *Self, allocator: std.mem.Allocator, functions: *ir.FunctionStorage, function_allocator: std.mem.Allocator) Host {
            return .{ .surface = self, .allocator = allocator, .functions = functions, .function_allocator = function_allocator };
        }
        pub fn release(self: *const Self, allocator: std.mem.Allocator) void {
            for (self.export_target[0..self.written]) |item| allocator.free(item.name);

            allocator.free(self.export_target);
            releaseConstants(allocator, self.constant_target);
            allocator.free(self.constant_target);
        }

        pub fn exports(self: *const Self) []const ir.Export {
            return self.export_target;
        }
        pub fn constants(self: *const Self) []const ir.Constant {
            return self.constant_target;
        }
    };
}

pub fn BindingPublication(comptime Source: type) type {
    return struct {
        input: Source,
        columns: Binding.Columns,
        pub fn init(self: *@This(), source: []const Binding) void {
            self.columns = Binding.borrowColumns(source);
            self.input = self.columns.bind(Source);
        }
    };
}

pub fn RetainedEntry(comptime Entry: type) type {
    const Candidate = std.meta.Child(std.meta.Child(@FieldType(Entry, "candidate")));
    const Body = std.meta.Child(@FieldType(Candidate, "source"));
    const identity = @import("../artifact.zig").FunctionPublication.Descriptors.identity;

    return struct {
        current: Body,
        last: Body,
        candidate: Candidate,
        pub fn bind(self: *@This(), program: *const ir.Program, tail: *const ir.FunctionTable, prefix: usize, next: usize, mapping: @FieldType(Entry, "functions")) Entry {
            const count = tail.count();

            if (count != 0) {
                const row = count - 1;
                self.current = identity(Body, ir.FunctionView.borrow(program));
                self.last = identity(Body, ir.FunctionView.at(tail, row));
                self.candidate = .{ .source = &self.current, .last = &self.last, .calls = program.expressions.call_functions, .function = @intCast(prefix + row), .native = tail.native_modules[row] != null };
            }

            return .{ .candidate = if (count != 0) &self.candidate else null, .type_only = program.type_only, .next = next, .functions = mapping };
        }
    };
}
