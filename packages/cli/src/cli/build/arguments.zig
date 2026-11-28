const std = @import("std");
const builtin = @import("builtin");
const compiler = @import("compiler");
const Loaded = @import("../project.zig").Loaded;
const Options = @import("../options.zig").Options;
const Paths = @import("../toolchain.zig").Paths;
const entry = @import("cli_source").build_native_application;
const Settings = std.meta.Child(@FieldType(std.meta.Child(entry.Input), "command"));

pub fn settings(allocator: std.mem.Allocator, bundle: *const compiler.zig.ModuleBundle, project: *const Loaded, options: Options, toolchain: Paths) !Settings {
    const host = @tagName(builtin.cpu.arch) ++ "-" ++ @tagName(builtin.os.tag);

    const target = options.target orelse if (!std.mem.eql(u8, host, @import("bundle").zig_host))
        try builtin.target.zigTriple(allocator)
    else
        null;

    return .{
        .tool = toolchain.executable,
        .library = toolchain.library,
        .optimize = @tagName(options.optimize),
        .target = target,
        .cpu = options.cpu,
        .libraries = project.config.libraries,
        .state = bundle.state_module,
        .imports = bundle.entry.imports,
    };
}
