const std = @import("std");
const zx = @import("zx");
const memory = zx.memory;
const Alias = @import("../../../package/manifest/model.zig").AbiAlias;
const ScopeLoad = std.meta.Child(@import("cli_source").native_scope_load.Input);
const Workspace = std.meta.Child(@FieldType(ScopeLoad, "workspace"));
pub const RowsView = std.meta.Child(@FieldType(Workspace, "aliases"));
pub const Compiled = std.meta.Child(@FieldType(Workspace, "library"));
pub const Modules = std.meta.Child(@FieldType(Compiled, "modules"));
pub const Declarations = std.meta.Child(@FieldType(RowsView, "source"));
const Views = @FieldType(RowsView, "configured");
const Configured = std.meta.Child(@typeInfo(std.meta.Elem(Views)).optional.child);
const declared_fields = .{ .names = "specifier", .identities = "identity" };
const configured_fields = .{ .names = "name", .requests = "specifier" };

pub const Rows = struct {
    columns: memory.ReadFields(declared_fields),
    view: std.meta.Child(@FieldType(Declarations, "interfaces")),
    pub fn init(self: *Rows, rows: anytype) void {
        self.columns = memory.borrowReadFields(declared_fields, rows);
        self.view = self.columns.bind(@TypeOf(self.view));
    }
};

const Configuration = struct {
    columns: memory.ReadFields(configured_fields),
    view: Configured,
    fn init(self: *Configuration, entries: []const Alias) void {
        self.columns = memory.borrowReadFields(configured_fields, entries);
        self.view = self.columns.bind(Configured);
    }
};

pub fn configured(allocator: std.mem.Allocator, modules: []const @import("../../../package/manifest/model.zig").NativeModule) std.mem.Allocator.Error!Views {
    const views = try allocator.alloc(std.meta.Elem(Views), modules.len);
    var configured_count: usize = 0;

    for (modules) |module| {
        if (module.abi_aliases != null) configured_count += 1;
    }

    const values = try allocator.alloc(Configuration, configured_count);
    var ordinal: usize = 0;

    for (modules, views) |module, *view| {
        view.* = if (module.abi_aliases) |entries| present: {
            const storage = &values[ordinal];

            ordinal += 1;

            storage.init(entries);

            break :present &storage.view;
        } else null;
    }

    return views;
}
