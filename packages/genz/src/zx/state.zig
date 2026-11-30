const std = @import("std");
const zx = @import("zx");
pub const generated = @import("genz_options").generated_analysis;
pub const Requirements = struct { io: bool = false, process: bool = false };
pub const Object = struct { independent: bool = false, module_name: []const u8, writable: bool };

const memory = zx.memory;

pub fn render(allocator: std.mem.Allocator, objects: []const Object) std.mem.Allocator.Error![]u8 {
    return renderWithIo(allocator, objects, false);
}

pub fn renderWithIo(allocator: std.mem.Allocator, objects: []const Object, needs_io: bool) std.mem.Allocator.Error![]u8 {
    return renderWithCapabilities(allocator, objects, .{ .io = needs_io });
}

pub fn renderWithCapabilities(allocator: std.mem.Allocator, objects: []const Object, requirements: Requirements) std.mem.Allocator.Error![]u8 {
    return renderConfigured(allocator, objects, requirements, true);
}

pub fn renderStorage(allocator: std.mem.Allocator, objects: []const Object) std.mem.Allocator.Error![]u8 {
    return renderConfigured(allocator, objects, .{}, false);
}

fn renderConfigured(allocator: std.mem.Allocator, objects: []const Object, requirements: Requirements, execute: bool) std.mem.Allocator.Error![]u8 {
    if (generated) return renderColumns(allocator, ObjectColumns.fromRows(objects), requirements, execute);

    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const temporary = arena.allocator();
    const builder = try @import("../builder.zig").init(temporary);
    var declarations: std.ArrayList(@import("../node.zig").Declaration) = .empty;

    try @import("state/storage_seed.zig").lower(builder, &declarations, objects);
    try @import("state/lifecycle_seed.zig").lower(builder, &declarations, objects);
    try @import("state/request_seed.zig").lower(builder, &declarations, objects, requirements, execute);

    return @import("../render.zig").render(allocator, builder.nodes, declarations.items);
}

pub fn renderColumns(allocator: std.mem.Allocator, objects: ObjectColumns, requirements: Requirements, execute: bool) std.mem.Allocator.Error![]u8 {
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    var writer: zx.memory.ByteWriter = .{ .allocator = allocator };

    defer writer.deinit();

    const entry = @import("generated_store_state");
    const Input = std.meta.Child(entry.Input);
    const view = objects.bind(std.meta.Child(@FieldType(Input, "objects")));

    const input: Input = .{
        .objects = &view,
        .application = objects.application,
        .execute = execute,
        .io = requirements.io,
        .process = requirements.process,
    };

    const result = entry.executeIn(arena.allocator(), &input) catch |err| return failure(err);

    try @import("../render.zig").Generated.writeGroups(&writer, result orelse return error.OutOfMemory);

    return writer.finish();
}

fn failure(err: anyerror) std.mem.Allocator.Error {
    return switch (err) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
        else => @panic("invalid State module AST"),
    };
}

pub const ObjectColumns = struct {
    const Self = @This();

    modules: memory.TextColumn,
    writable: memory.ReadColumn,
    independent: ?memory.ReadColumn = null,
    uniform_independent: bool = false,
    count: usize,
    application: []const u8 = "application",
    pub fn fromRows(objects: []const Object) Self {
        return .{
            .modules = memory.borrowTextColumn("module_name", objects),
            .writable = memory.borrowReadColumn(bool, "writable", objects),
            .independent = memory.borrowReadColumn(bool, "independent", objects),
            .count = objects.len,
        };
    }

    pub fn fromBindings(modules: []const []const u8, writable: []const bool, independent: bool) Self {
        std.debug.assert(modules.len == writable.len);

        return .{
            .modules = memory.borrowTextSlice(modules),
            .writable = .{ .bytes = std.mem.sliceAsBytes(writable), .count = writable.len, .stride = @sizeOf(bool), .offset = 0 },
            .uniform_independent = independent,
            .count = modules.len,
        };
    }

    pub fn bind(self: *const Self, comptime View: type) View {
        return .{
            .modules = @ptrCast(&self.modules),
            .writable = @ptrCast(&self.writable),
            .independent = if (self.independent) |*column| @ptrCast(column) else null,
            .uniform_independent = self.uniform_independent,
            .count = self.count,
        };
    }
};
