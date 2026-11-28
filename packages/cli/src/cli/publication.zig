pub const directory = @import("publication/directory.zig");
pub const effects = @import("publication/effects.zig");
pub const Failure = effects.Failure;
pub const output = @import("watch/output.zig");
pub const resources = @import("native_sources/resources.zig");
pub const retirement = @import("library/retirement/storage.zig");

pub const resolveNative = @import("zx").native_lookup.Resolver(&.{
    @This(),
    directory,
    output,
    resources,
    retirement,
}).resolve;
