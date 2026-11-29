pub const Inputs = @import("cli/watch/inputs.zig");
pub const Snapshot = Inputs.Snapshot;

pub const observation = struct {
    pub const registration = @import("cli/watch/observation/registration.zig");
    pub const read = @import("cli/watch/observation/read.zig");
};

pub const resolveNative = @import("zx").native_lookup.Resolver(&.{
    observation.registration,
    observation.read,
}).resolve;
