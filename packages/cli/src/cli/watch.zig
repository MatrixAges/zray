const std = @import("std");
const Options = @import("compilation/state.zig").Options;
pub const driver = @import("watch/driver/storage.zig");
const rule = @import("cli_source").run;
const Exchange = std.meta.Child(rule.Input);
const Poll = std.meta.Child(std.meta.Child(@FieldType(Exchange, "poll")));
const Response = std.meta.Child(@FieldType(Exchange, "response"));
const Captured = std.meta.Child(std.meta.Child(@FieldType(Response, "snapshot")));

pub fn run(io: std.Io, allocator: std.mem.Allocator, options: Options, environment: *const std.process.Environ.Map, stdout: *std.Io.Writer, stderr: *std.Io.Writer) !void {
    var state = driver.State.init(io, allocator, options, environment, stdout, stderr);

    defer state.deinit();

    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    var settings_memory = std.heap.ArenaAllocator.init(allocator);
    var stores: @import("cli_source").@"run.State" = .{ .arena = &arena };

    defer settings_memory.deinit();
    defer stores.deinit();

    try stores.initialize();

    const initial = try @import("cli_source").initial_watch.executeIn(settings_memory.allocator(), &.{
        .options = &options,
        .output_basename = std.fs.path.basename(options.output.?),
        .output_directory = std.fs.path.dirname(options.output.?) orelse ".",
    });

    var input = initial.*;
    var response: Response = undefined;
    var first = stores.value_0.*;
    var second = stores.value_1.*;
    var saved_poll: Poll = undefined;
    var captured: Captured = undefined;
    var nonce: [16]u8 = undefined;

    while (true) {
        const step = try rule.execute(&arena, &input, &stores, io);

        input = step.*;

        const request = input.request orelse {
            if (input.canceled) return error.Canceled;

            return;
        };

        input.settings = initial.settings;
        input.request = null;
        response = initial.response.*;
        input.response = &response;

        switch (request.operation) {
            .Write => response.message = try driver.writeWatchMessage(&state, request.message.?, request.flush orelse false, request.key),
            .Interrupted => response.checked = @import("watch/interrupt.zig").requested(),
            .Delay => try std.Io.sleep(io, .fromMilliseconds(@intCast(request.milliseconds.?)), .awake),
            .Compile => response.compilation = try driver.compileTurn(arena.allocator(), &state, options.cache, request.previous, request.backend_paths.?),
            .ReadSnapshot => {
                const snapshot = &state.snapshotSlot(request.snapshot.?).*.?;

                captured = .{ .rows = snapshot.entries, .consistent = snapshot.consistent };
                response.snapshot = &captured;
            },
            .ApplyScan => {
                const snapshot = &state.snapshotSlot(input.poll.?.snapshot).*.?;
                const observation = request.scan.?;

                snapshot.applyUpdates(observation.updates);

                if (observation.failure) |tag| {
                    const err = @import("watch_inputs").observation.read.failure(tag);

                    if (err == error.OutOfMemory or err == error.Canceled) return err;

                    response.message = @errorName(err);
                }
            },
            .Reobserve => {
                const observation = request.observation.?;

                try driver.reobservePath(&state, observation.path, observation.directory);
            },
            .Capture => response.observed = try driver.captureSnapshot(&state, request.snapshot.?, request.published orelse false),
            .ApplicationFinished => response.checked = try driver.applicationFinished(&state),
            .Nonce => {
                std.Io.random(io, &nonce);

                response.nonce = &nonce;
            },
            .PrepareApplication => response.message = try driver.prepareApplication(&state, request.launch_path.?, request.argv.?),
            .StopApplication => response.message = try driver.stopApplication(arena.allocator(), &state, request.report_exit orelse false),
            .StartApplication => response.message = try driver.startApplication(&state),
            .Flush => try driver.flush(&state),
            .Release => driver.releaseTurn(&state),
        }

        if (request.operation == .Delay or request.operation == .Release) {
            if (input.poll) |poll| {
                saved_poll = poll.*;
                input.poll = &saved_poll;
            }

            first = stores.value_0.*;
            second = stores.value_1.*;
            stores.value_0 = &first;
            stores.value_1 = &second;
            _ = arena.reset(.retain_capacity);
        }
    }
}
