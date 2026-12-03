const std = @import("std");
const zx = @import("zx");
const model = @import("root.zig");
pub const Options = struct { services: []const model.Service, service_modules: []const []const u8, routes: []const model.Route, listen: []const u8, max_header_bytes: u32, max_body_bytes: u32 };

pub const ServiceColumns = struct {
    indices: []const u64,
    writable: []const bool,
    ends: []const u64,
    requires_io: []const bool,
    requires_process: []const bool,
    types: zx.ir.TypeTable,
    input_types: []const u32,
    output_types: []const u32,
};

pub fn render(allocator: std.mem.Allocator, options: Options) std.mem.Allocator.Error![]u8 {
    return renderGenerated(allocator, options, null);
}

pub fn renderBound(allocator: std.mem.Allocator, options: Options, bound: ServiceColumns) std.mem.Allocator.Error![]u8 {
    return renderGenerated(allocator, options, bound);
}

fn renderGenerated(allocator: std.mem.Allocator, options: Options, bound: ?ServiceColumns) std.mem.Allocator.Error![]u8 {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const workspace = arena.allocator();
    const entry = zx.facade.Operation(@import("generated_genz_emit_facade"), "GatewayEntrySource", "gateway_entry_source");
    const Input = std.meta.Child(entry.Input);
    const Bound = std.meta.Child(@typeInfo(@FieldType(Input, "bound")).optional.child);
    const Types = std.meta.Child(@FieldType(Bound, "types"));
    var table: Types = undefined;
    var source: Bound = undefined;

    if (bound) |value| {
        table = zx.ir.TypeTable.borrow(Types, value.types);

        source = .{
            .slots = &.{ .indices = value.indices, .writable = value.writable },
            .ends = value.ends,
            .requires_io = value.requires_io,
            .requires_process = value.requires_process,
            .types = &table,
            .input_types = value.input_types,
            .output_types = value.output_types,
        };
    }

    const input: Input = .{
        .services = if (bound == null) try services(@FieldType(Input, "services"), workspace, options.services) else &.{},
        .bound = if (bound != null) &source else null,
        .routes = try zx.columns.pointers(@FieldType(Input, "routes"), workspace, options.routes),
        .service_modules = options.service_modules,
        .listen = options.listen,
        .max_header_bytes = options.max_header_bytes,
        .max_body_bytes = options.max_body_bytes,
    };

    const output = entry.executeIn(workspace, &input) catch |err| return failure(err);

    if (output.invalid_route) @panic("invalid Gateway method group");

    const batch = output.batch orelse return error.OutOfMemory;

    return @import("../render.zig").measuredBytes(allocator, batch.chunks, batch.size);
}

fn services(comptime Target: type, allocator: std.mem.Allocator, values: []const model.Service) std.mem.Allocator.Error!Target {
    const Pointer = std.meta.Child(Target);
    const Row = std.meta.Child(Pointer);
    const Types = std.meta.Child(@FieldType(Row, "types"));
    const Range = std.meta.Child(@FieldType(Row, "slots"));
    const Read = zx.memory.ReadColumn;
    const Rows = std.meta.Child(@typeInfo(@FieldType(Range, "rows")).optional.child);
    const Storage = struct { types: Types, indices: Read, writable: Read, rows: Rows, slots: Range, row: Row };
    const entries = try allocator.alloc(Storage, values.len);
    const pointers = try allocator.alloc(Pointer, values.len);

    for (values, entries, pointers) |value, *entry, *pointer| {
        entry.types = zx.ir.TypeTable.borrow(Types, value.output.types);
        entry.indices = zx.memory.borrowReadColumn(u64, "index", value.slots);
        entry.writable = zx.memory.borrowReadColumn(bool, "writable", value.slots);
        entry.rows = .{ .indices = @ptrCast(&entry.indices), .writable = @ptrCast(&entry.writable) };
        entry.slots = .{ .columns = null, .rows = &entry.rows, .first = 0, .count = value.slots.len };

        entry.row = .{
            .slots = &entry.slots,
            .requires_io = value.requires_io,
            .requires_process = value.requires_process,
            .types = &entry.types,
            .input_type = @backingInt(value.input_type),
            .output_type = @backingInt(value.output.id),
        };

        pointer.* = &entry.row;
    }

    return pointers;
}

fn failure(err: anyerror) std.mem.Allocator.Error {
    return switch (err) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
        else => @panic("invalid Gateway entry AST"),
    };
}
