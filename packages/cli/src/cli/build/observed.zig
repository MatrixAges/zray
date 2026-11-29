const std = @import("std");
const builtin = @import("builtin");
const Inputs = @import("watch_inputs").Inputs;
pub const Options = std.meta.Child(std.meta.Child(@import("cli_source").arguments.Output));
const layouts = @import("cli_abi").layouts.@"zig:native_build_host";
const source = @import("cli_source");
const NodeBindings = layouts.NodeBindings;
const constants = source.backend_cache_constants.@"zx.constants";

pub const artifact_name = constants.artifact_name;

comptime {
    const Prefix = std.zig.Server.Message.PathPrefix;

    if (@typeInfo(Prefix).@"enum".tag_type != u8 or
        @backingInt(Prefix.zig_lib) != constants.prefix_zig_lib or
        @backingInt(Prefix.local_cache) != constants.prefix_local_cache or
        @backingInt(Prefix.global_cache) != constants.prefix_global_cache)
    {
        @compileError("Unexpected Zig dependency prefix values");
    }
}

pub fn artifactName(io: std.Io, allocator: std.mem.Allocator, options: Options) ![]const u8 {
    const target = if (options.target) |triple|
        try std.zig.system.resolveTargetQuery(io, try std.Target.Query.parse(.{ .arch_os_abi = triple }))

    else
        builtin.target;

    return std.zig.binNameAlloc(allocator, .{
        .root_name = artifact_name,
        .cpu_arch = target.cpu.arch,
        .os_tag = target.os.tag,
        .ofmt = target.ofmt,
        .abi = target.abi,
        .output_mode = if (options.host == .node) .Lib else .Exe,
        .link_mode = if (options.host == .node) .dynamic else .static,
    });
}

pub fn publish(io: std.Io, allocator: std.mem.Allocator, inputs: *Inputs, options: Options, observation: anytype, bindings: ?*const NodeBindings) !bool {
    const read = @import("watch_inputs").observation.read;
    var retained = false;
    var snapshot = try inputs.observed(if (inputs.retain_versions) inputs.arena.child_allocator else allocator);

    defer if (!retained) snapshot.deinit();

    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const Entry = source.publish_observed;
    const Binding = std.meta.Child(std.meta.Child(@FieldType(std.meta.Child(Entry.Input), "bindings")));

    const binding: Binding = if (bindings) |files| .{
        .module = files.module,
        .declaration = files.declaration,
        .module_source = files.module_source,
        .declaration_source = files.declaration_source,
    } else undefined;

    const scratch = arena.allocator();
    const paths = try Inputs.collectPaths(scratch, inputs);

    const result = try Entry.executeIn(scratch, &.{
        .binary_source = observation.binary,
        .binary_target = options.output.?,
        .assembly_source = observation.assembly,
        .assembly_target = options.assembly,
        .snapshot = &.{ .rows = snapshot.entries, .consistent = snapshot.consistent },
        .inputs = &.{ .cwd = inputs.cwd, .logical_inputs = paths.logical, .physical_inputs = paths.physical },
        .versioned = inputs.retain_versions,
        .succeeded = observation.response.response.status != .BackendFailed,
        .complete = observation.dependencies.complete,
        .new_inputs = observation.dependencies.new_inputs,
        .bindings = if (bindings != null) &binding else null,
    }, io);

    if (result.scan) |scan| {
        if (scan.failure) |failure| return read.failure(failure);

        if (result.status == .Published and inputs.retain_versions) {
            snapshot.applyUpdates(scan.updates);
            std.debug.assert(inputs.published == null);

            inputs.published = snapshot;
            retained = true;
        }
    }

    return switch (result.status) {
        .Skipped => false,
        .ConflictingPaths => error.ConflictingOutputPaths,
        .ForeignFile => error.NodeBindingWouldOverwriteFile,
        .MissingParent => error.FileNotFound,
        .Overlap => error.OutputOverlapsInput,
        .Published => true,
    };
}
