pub const directory = @import("publication/directory.zig");
pub const effects = @import("publication/effects.zig");
pub const Failure = effects.Failure;
pub const output = @import("watch_inputs").observation.read;
pub const retirement = @import("library/retirement/storage.zig");

pub const resolveNative = @import("zx").native_lookup.Resolver(&.{
    @This(),
    directory,
    output,
    retirement,
}).resolve;
