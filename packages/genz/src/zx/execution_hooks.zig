const std = @import("std");
const publication = @import("construction/publication.zig");
const conversion = @import("state_value/conversion.zig");
const types = @import("types.zig");
const Lowering = @import("execution_abi").native.@"zig:lowering_host";
const LoweringFrame = @FieldType(Lowering.materializeType.Input, "0");

pub const Hooks = struct {
    pub const publishAstRows = publication.publishAstRows;
    pub const readAstProjectionRows = publication.readAstProjectionRows;
    pub const readAstAddressRows = publication.readAstAddressRows;
    pub const convertStateValue = conversion.convertStateValue;

    pub fn materializeType(frame: LoweringFrame, id: u32, representation: Lowering.StoredType) std.mem.Allocator.Error!u32 {
        return types.materializeType(frame, id, representation);
    }
};

pub inline fn ensureRegistered() void {
    @import("execution_host_bridge").register(Hooks);
}
