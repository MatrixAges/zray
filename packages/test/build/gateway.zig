const std = @import("std");
const consolidate = @import("consolidate.zig");

pub fn add(b: *std.Build, cli: *std.Build.Dependency, compiler: *std.Build.Dependency, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Step {
    const reactor_step = b.step("test-gateway-reactor", "Validate cross-platform gateway Reactor and HTTP/1.1 protocol handler");

    reactor_step.dependOn(consolidate.addTestRun(b, "gateway-reactor", optimize, b.createModule(.{
        .root_source_file = b.path("tests/standard/gateway/reactor_test.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "standard", .module = compiler.module("standard") }},
    })));

    const step = b.step("test-gateway", "Validate Gateway routes HTTP boundaries and shared application state");

    step.dependOn(reactor_step);

    for ([_][]const u8{ "routes", "validation", "allocations" }) |name| {
        const tests = consolidate.addTestExecutable(b, b.fmt("gateway-{s}", .{name}), optimize, b.createModule(.{
            .root_source_file = b.path(b.fmt("tests/rx/inference/gateway/{s}.zig", .{name})),
            .target = target,
            .optimize = optimize,
            .imports = &.{ .{ .name = "rx", .module = compiler.module("rx") }, .{ .name = "rx_analysis", .module = compiler.module("rx_analysis") } },
        }));

        tests.root_module.addAnonymousImport("allocation_testing", .{ .root_source_file = b.path("tests/support/allocation_testing.zig"), .target = target, .optimize = optimize });
        step.dependOn(&b.addRunArtifact(tests).step);
    }

    const run = b.addSystemCommand(&.{"node"});

    run.addFileArg(b.path("tests/runtime/gateway/run_test.ts"));
    run.addFileInput(b.path("tests/runtime/gateway/application.ts"));
    run.addFileInput(b.path("tests/runtime/gateway/request.ts"));
    run.addFileInput(b.path("tests/runtime/gateway/types.ts"));
    run.addFileInput(b.path("tests/runtime/gateway/routing.ts"));
    run.addFileInput(b.path("tests/runtime/gateway/state.ts"));
    run.addFileInput(b.path("tests/runtime/gateway/body.ts"));
    run.addFileInput(b.path("tests/runtime/gateway/concurrency.ts"));
    run.addFileInput(b.path("tests/runtime/gateway/websocket.ts"));
    run.addFileInput(b.path("tests/runtime/gateway/tcp.ts"));
    run.addFileInput(b.path("tests/runtime/gateway/mqtt.ts"));
    run.addFileInput(b.path("tests/runtime/gateway/grpc.ts"));
    run.addFileInput(b.path("tests/runtime/gateway/datagram.ts"));
    run.addFileArg(cli.namedLazyPath("zxc"));
    run.addDirectoryArg(b.path("tests/runtime/gateway/fixtures"));
    run.addArg(@tagName(optimize));
    step.dependOn(&run.step);

    return step;
}
