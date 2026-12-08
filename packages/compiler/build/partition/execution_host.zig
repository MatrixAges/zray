//! Typed indirect C-ABI dispatch table for execution host hooks, breaking the cycle between
//! precompiled `execution` partition objects and `genz`.
const std = @import("std");
const zxc_abi = @import("zxc_abi");
const bridge = @import("zxc_bridge");
const Ast = zxc_abi.layouts.@"zig:ast_rows";
const AstNative = zxc_abi.native.@"zig:ast_rows";
const Lowering = zxc_abi.native.@"zig:lowering_host";
const LoweringFrame = @FieldType(Lowering.materializeType.Input, "0");
pub const PublishAstRows = fn (AstNative.AstWriter, AstNative.AstPublication) std.mem.Allocator.Error![]const u8;
pub const ReadAstProjectionRows = fn (std.mem.Allocator, AstNative.AstWriter) std.mem.Allocator.Error!AstNative.AstProjectionRows;
pub const ReadAstAddressRows = fn (std.mem.Allocator, AstNative.AstWriter) std.mem.Allocator.Error!AstNative.AstAddressRows;
pub const ConvertStateValue = fn (std.mem.Allocator, AstNative.AstWriter, ?u32, u32, Ast.StateValueMode, bool, ?AstNative.OwnershipRequest) std.mem.Allocator.Error!AstNative.StateConversion;
pub const MaterializeType = fn (LoweringFrame, u32, Lowering.StoredType) std.mem.Allocator.Error!u32;

pub const Hooks = extern struct {
    publish_ast_rows: ?bridge.CallFn(PublishAstRows) = null,
    read_ast_projection_rows: ?bridge.CallFn(ReadAstProjectionRows) = null,
    read_ast_address_rows: ?bridge.CallFn(ReadAstAddressRows) = null,
    convert_state_value: ?bridge.CallFn(ConvertStateValue) = null,
    materialize_type: ?bridge.CallFn(MaterializeType) = null,
};

pub fn exportTable() void {
    const Storage = struct {
        var hooks: Hooks = .{};
    };

    @export(&Storage.hooks, .{ .name = "zxc_exec_host_hooks", .visibility = .hidden });
}

fn hookTable() *Hooks {
    return @extern(*Hooks, .{ .name = "zxc_exec_host_hooks", .visibility = .hidden });
}

pub fn register(comptime impl: type) void {
    const table = hookTable();

    if (@atomicLoad(?bridge.CallFn(MaterializeType), &table.materialize_type, .acquire) != null) return;

    @atomicStore(?bridge.CallFn(PublishAstRows), &table.publish_ast_rows, bridge.thunk(impl.publishAstRows), .monotonic);
    @atomicStore(?bridge.CallFn(ReadAstProjectionRows), &table.read_ast_projection_rows, bridge.thunk(impl.readAstProjectionRows), .monotonic);
    @atomicStore(?bridge.CallFn(ReadAstAddressRows), &table.read_ast_address_rows, bridge.thunk(impl.readAstAddressRows), .monotonic);
    @atomicStore(?bridge.CallFn(ConvertStateValue), &table.convert_state_value, bridge.thunk(impl.convertStateValue), .monotonic);
    @atomicStore(?bridge.CallFn(MaterializeType), &table.materialize_type, bridge.thunk(impl.materializeType), .release);
}

fn loadHook(comptime F: type, comptime field: []const u8) fn () bridge.CallFn(F) {
    return struct {
        fn load() bridge.CallFn(F) {
            return @atomicLoad(?bridge.CallFn(F), &@field(hookTable(), field), .acquire) orelse @panic("execution host hook not registered");
        }
    }.load;
}

pub const @"$zray" = struct {
    pub const publishAstRows = bridge.forwardIndirect(PublishAstRows, loadHook(PublishAstRows, "publish_ast_rows"));
    pub const readAstProjectionRows = bridge.forwardIndirect(ReadAstProjectionRows, loadHook(ReadAstProjectionRows, "read_ast_projection_rows"));
    pub const readAstAddressRows = bridge.forwardIndirect(ReadAstAddressRows, loadHook(ReadAstAddressRows, "read_ast_address_rows"));
    pub const convertStateValue = bridge.forwardIndirect(ConvertStateValue, loadHook(ConvertStateValue, "convert_state_value"));
    pub const materializeType = bridge.forwardIndirect(MaterializeType, loadHook(MaterializeType, "materialize_type"));
};
