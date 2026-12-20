const std = @import("std");
const fast = @import("bytes_backend");
const Self = @This();
pub const SpawnArgs = Self;

fn abi() type {
    return @import("zxc_abi").native.@"std:sys/process";
}

allocator: std.mem.Allocator,
argv: []const []const u8,
environment: ?std.process.Environ.Map = null,
pub fn init(allocator: std.mem.Allocator, input: abi().Options) !Self {
    try validateText(input.command);

    if (input.command.len == 0) return error.EmptyCommand;
    if (input.cwd) |cwd_val| try validateText(cwd_val);
    for (input.args) |argument| try validateText(argument);

    const built_argv = try allocator.alloc([]const u8, try std.math.add(usize, input.args.len, 1));

    built_argv[0] = input.command;

    @memcpy(built_argv[1..], input.args);

    var self = Self{ .allocator = allocator, .argv = built_argv };

    errdefer self.deinit();

    if (input.env) |entries| {
        self.environment = std.process.Environ.Map.init(allocator);

        for (entries) |entry| {
            try validateText(entry.name);
            try validateText(entry.value);
            if (entry.name.len == 0 or std.mem.indexOfScalar(u8, entry.name, '=') != null) return error.InvalidEnvironmentName;
            try self.environment.?.put(entry.name, entry.value);
        }
    }

    return self;
}

pub fn deinit(self: *Self) void {
    if (self.environment) |*environment| environment.deinit();

    self.allocator.free(self.argv);
}

pub fn validateText(value: []const u8) error{ InvalidProcessArgument, InvalidUtf8 }!void {
    if (std.mem.indexOfScalar(u8, value, 0) != null) return error.InvalidProcessArgument;
    if (!fast.isValidUtf8(value)) return error.InvalidUtf8;
}

pub fn validateArgvBytes(args: []const []const u8) error{ EmptyCommand, InvalidProcessArgument }!void {
    if (args.len == 0) return error.EmptyCommand;

    for (args) |argument| {
        if (std.mem.indexOfScalar(u8, argument, 0) != null) return error.InvalidProcessArgument;
    }
}
