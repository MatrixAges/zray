pub const Implementation = struct { module: []const u8, member: []const u8, allocator_argument: bool = false, io_argument: bool = false, process_argument: bool = false, expand_tuple: bool = false, fallible: bool = false, errors: ?[]const []const u8 = null, concurrent: bool = false };

pub const External = struct {
    identity: ?[]const u8 = null,
    specifier: []const u8,
    export_name: ?[]const u8 = null,
    signature: []const u8,
    implementation: Implementation,
    pub fn key(self: External) []const u8 {
        return self.identity orelse self.specifier;
    }

    pub fn exportName(self: External) []const u8 {
        const member = self.implementation.member;
        const offset = if (@import("std").mem.lastIndexOfScalar(u8, member, '.')) |index| index + 1 else 0;

        return self.export_name orelse member[offset..];
    }
    pub fn jsonStringify(self: External, writer: anytype) !void {
        try writer.write(.{ .specifier = self.specifier, .export_name = self.export_name, .signature = self.signature, .implementation = self.implementation });
    }
};

pub const Native = struct {
    internal: bool = false,
    identity: ?[]const u8 = null,
    specifier: []const u8,
    path: []const u8,
    source: []const u8,
    module: []const u8,
    namespace: []const []const u8 = &.{},
    pub fn key(self: Native) []const u8 {
        return self.identity orelse self.specifier;
    }
};

fn isInternal(specifier: []const u8) bool {
    for (@import("standard_source_catalog").visibility.modules) |name| {
        if (@import("std").mem.eql(u8, specifier, name)) return true;
    }

    return false;
}

pub const standard = blk: {
    const catalog = @import("standard_interfaces").modules;

    @setEvalBranchQuota(10000);

    var modules: [catalog.len]Native = undefined;

    for (catalog, 0..) |module, index| modules[index] = .{ .internal = isInternal(module.specifier), .specifier = module.specifier, .path = module.path, .source = module.source, .module = module.module, .namespace = module.namespace };

    break :blk modules;
};
