const std = @import("std");
const Options = @import("compilation/state.zig").Options;
pub const driver = @import("watch/driver/storage.zig");
const rule = @import("cli_source").run;
const Exchange = std.meta.Child(rule.Input);
const Poll = std.meta.Child(std.meta.Child(@FieldType(Exchange, "poll")));
const Response = std.meta.Child(@FieldType(Exchange, "response"));
const Captured = std.meta.Child(std.meta.Child(@FieldType(Response, "snapshot")));
const Store0 = std.meta.Child(@FieldType(rule.zx_pending, "store_0"));
const Store1 = std.meta.Child(@FieldType(rule.zx_pending, "store_1"));

const StoreHost = struct {
    store_0: *Store0,
    store_1: *Store1,
    value_0: *std.meta.Child(Store0),
    value_1: *std.meta.Child(Store1),
    pub fn commit(self: *StoreHost, pending: rule.zx_pending) error{}!void {
        if (pending.store_0) |next| self.value_0.* = next.*;
        if (pending.store_1) |next| self.value_1.* = next.*;
    }
};

fn initialStore(comptime T: type) T {
    if (@hasField(T, "has_last")) return .{ .has_last = false, .last = "" };

    return .{ .has_success = false, .has_failure = false, .observed = &.{}, .backend_paths = &.{} };
}

pub fn run(io: std.Io, allocator: std.mem.Allocator, options: Options, environment: *const std.process.Environ.Map, stdout: *std.Io.Writer, stderr: *std.Io.Writer) !void {
    var state = driver.State.init(io, allocator, options, environment, stdout, stderr);

    defer state.deinit();

    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    var first = initialStore(std.meta.Child(Store0));
    var second = initialStore(std.meta.Child(Store1));
    var store_0: Store0 = &first;
    var store_1: Store1 = &second;

    var host: StoreHost = .{
        .store_0 = &store_0,
        .store_1 = &store_1,
        .value_0 = &first,
        .value_1 = &second,
    };

    const settings: std.meta.Child(@FieldType(Exchange, "settings")) = .{
        .cache = options.cache,
        .run_application = options.run,
        .windows = @import("builtin").os.tag == .windows,
        .input_path = options.input,
        .output_path = options.output.?,
        .output_basename = std.fs.path.basename(options.output.?),
        .output_directory = std.fs.path.dirname(options.output.?) orelse ".",
        .run_args = options.run_args,
    };

    var response = empty_response;

    var input: Exchange = .{
        .settings = &settings,
        .phase = .Start,
        .status = .Initial,
        .canceled = false,
        .request = null,
        .response = &response,
        .poll = null,
        .has_published_snapshot = false,
        .restore_index = 0,
    };

    var saved_poll: Poll = undefined;
    var scan: driver.ScanResult = undefined;
    var captured: Captured = undefined;
    var nonce: [16]u8 = undefined;

    while (true) {
        const step = try rule.execute(&arena, &input, &host, io);

        input = step.*;

        const request = input.request orelse {
            if (input.canceled) return error.Canceled;

            return;
        };

        input.settings = &settings;
        input.request = null;
        response = empty_response;
        input.response = &response;

        switch (request.operation) {
            .Write => response.message = try driver.writeWatchMessage(&state, request.message.?, request.flush orelse false, request.key),
            .Interrupted => response.checked = @import("watch/interrupt.zig").requested(),
            .Delay => {
                try std.Io.sleep(io, .fromMilliseconds(@intCast(request.milliseconds.?)), .awake);

                if (input.poll) |poll| {
                    saved_poll = poll.*;
                    input.poll = &saved_poll;
                }

                _ = arena.reset(.retain_capacity);
            },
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

                scan = .{ .changed = !observation.same, .error_name = null };

                if (observation.failure) |tag| {
                    const err = @import("watch_inputs").observation.read.failure(tag);

                    if (err == error.OutOfMemory or err == error.Canceled) return err;

                    scan = .{ .changed = false, .error_name = @errorName(err) };
                }

                response.scan = &scan;
            },
            .Reobserve => {
                const observation = request.observation.?;

                try driver.reobservePath(&state, observation.path, observation.directory);
            },
            .Capture => {
                const slot = request.snapshot.?;
                const observed = try driver.captureSnapshot(&state, slot, request.published orelse false);

                response.observed = if (slot == .Success) observed else null;
            },
            .ApplicationFinished => response.checked = try driver.applicationFinished(&state),
            .Nonce => {
                std.Io.random(io, &nonce);

                response.nonce = &nonce;
            },
            .PrepareApplication => response.message = try driver.prepareApplication(&state, request.launch_path.?, request.argv.?),
            .StopApplication => response.message = try driver.stopApplication(&state, request.report_exit orelse false),
            .StartApplication => response.message = try driver.startApplication(&state),
            .Flush => try driver.flush(&state),
            .Release => {
                driver.releaseTurn(&state);

                input.poll = null;
                _ = arena.reset(.retain_capacity);
            },
        }
    }
}

const empty_response: Response = .{
    .checked = null,
    .message = null,
    .compilation = null,
    .observed = null,
    .scan = null,
    .snapshot = null,
    .nonce = null,
};
