pub const Root = struct { path: []const u8, prefix: []const u8 = "", alias_root: ?[]const u8 = null };
pub const Package = struct { specifier: []const u8, entry: []const u8 };
pub const Prefix = struct { name: []const u8, target: []const u8 };

// An interface without a specifier is visible only by its module name inside the bootstrap project.
pub const Interface = struct {
    specifier: ?[]const u8 = null,
    path: []const u8,
    module: []const u8,
    resolve_members: bool = false,
};

pub const Project = struct {
    roots: []const Root,
    entries: []const @import("entries.zig").Entry,
    packages: []const Package,
    interfaces: []const Interface,
    path_prefixes: []const Prefix = &.{},
};

pub const interfaces = [_]Interface{};
