const std = @import("std");
const zx = @import("zx");
pub const Slot = struct { index: u64, writable: bool };
pub const Service = struct { name: []const u8, module_name: []const u8, slots: []const Slot, requires_io: bool, requires_process: bool, input_type: @import("zx").ir.TypeId, output: @import("../host/root.zig").Output };
pub const Route = struct { method: ?[]const u8, path: []const u8, service: u64 };
pub const entry = @import("entry.zig");

pub const storage = struct {
    pub fn render(allocator: std.mem.Allocator, modules: []const []const u8) std.mem.Allocator.Error![]u8 {
        const renderer = zx.facade.OperationWith(@import("generated_genz_emit_facade"), "GatewayStorage", "gateway_storage", .{ .wrap_out = true });
        const Parameter = @typeInfo(@TypeOf(renderer.executeValue)).@"fn".param_types[1].?;
        const Input = if (@typeInfo(Parameter) == .pointer) std.meta.Child(Parameter) else Parameter;
        const input: Input = .{ .modules = modules };

        return @import("../render.zig").generatedChunks(allocator, allocator, renderer, &input, null);
    }
};
