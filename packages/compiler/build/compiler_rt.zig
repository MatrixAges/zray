const std = @import("std");

pub fn buildObject(b: *std.Build, root: *std.Build.Module) ?*std.Build.Step.Compile {
    if (root.optimize != .small) return null;

    const object = b.addObject(.{
        .name = "host-compiler-rt",
        .root_module = b.createModule(.{
            .root_source_file = std.Build.LazyPath.zig_lib.path(b, "compiler_rt.zig"),
            .target = root.resolved_target.?,
            .optimize = .fast,
            .strip = true,
            .unwind_tables = .none,
            .omit_frame_pointer = true,
            .no_builtin = true,
            .link_libc = root.link_libc,
            .pic = root.pic,
        }),
        .use_llvm = true,
    });

    object.bundle_compiler_rt = false;

    return object;
}

pub fn configure(b: *std.Build, executable: *std.Build.Step.Compile) void {
    const object = buildObject(b, executable.root_module) orelse return;

    executable.bundle_compiler_rt = false;

    executable.root_module.addObject(object);
}
