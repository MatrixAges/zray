const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const strings = @import("../../native/members.zig").copyStrings;
const publication = @import("../../artifact/materializing/publication/host.zig");
const Input = std.meta.Child(@FieldType(@import("root.zig").Layout, "functions"));
const Source = std.meta.Child(@FieldType(Input, "source"));

pub const View = struct {
    source: Source,
    input: Input,
    pub fn init(self: *View, source: ir.FunctionTable, first: usize, instance: []const u8) void {
        self.source = publication.viewColumns(Source, source);

        self.input = .{
            .source = &self.source,
            .first = first,
            .instance = instance,
        };
    }
};

pub fn copyExternalDetails(allocator: std.mem.Allocator, source: ir.External) std.mem.Allocator.Error!ir.External {
    var result = source;
    result.errors = if (source.errors) |errors| try strings(allocator, errors) else null;

    if (source.input) |input| {
        const names = try allocator.alloc(?[]const u8, input.names.len);

        for (input.names, names) |name, *owned| owned.* = if (name) |text| try allocator.dupe(u8, text) else null;

        result.input = .{ .names = names };
    }

    return result;
}
