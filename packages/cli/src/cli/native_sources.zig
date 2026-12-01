const std = @import("std");
const scan = @import("cli_source").native_zig_builtins;
const rule = @import("cli_source").native_bundle;
const watch = @import("watch_inputs");
const Inputs = watch.Inputs;
const owned = @import("cli_source").native_bundle_output;
pub const Options = std.meta.Child(@FieldType(std.meta.Child(@import("cli_source").initial_native_bundle.Input), "options"));

fn initEmptyStore(comptime Pointer: type) std.meta.Child(Pointer) {
    const T = std.meta.Child(Pointer);

    if (comptime @hasField(T, "paths")) {
        return .{ .paths = &.{}, .sources = &.{}, .from_present = &.{}, .from_paths = &.{} };
    }

    return .{
        .relative_paths = &.{},
        .is_asset = &.{},
        .parsed = &.{},
        .contents = &.{},
        .from_present = &.{},
        .from_paths = &.{},
    };
}

pub fn write(io: std.Io, allocator: std.mem.Allocator, directory: []const u8, project_root: []const u8, options: Options, inputs: ?*Inputs) !owned.Output {
    const observation = if (inputs) |tracking| tracking.context() else undefined;
    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const execution = Inputs.executionAllocator(inputs, arena.allocator());
    var host = try Inputs.StoreHost(rule, initEmptyStore).init(execution, inputs);
    const Input = std.meta.Child(rule.Input);
    const Step = std.meta.Child(std.meta.Child(@FieldType(Input, "continuation")));
    const LoadedItem = std.meta.Child(std.meta.Child(@FieldType(Step, "loaded")));
    var continuation: Step = undefined;
    var loaded: LoadedItem = undefined;
    var input = (try @import("cli_source").initial_native_bundle.executeIn(arena.allocator(), &.{ .registration = if (inputs != null) &observation else null, .directory = directory, .project_root = project_root, .header_absolute = if (options.header) |header| std.fs.path.isAbsolute(header) else false, .options = &options })).*;

    const result = while (true) {
        const raw = try rule.executeIn(execution, &input, &host, io);
        const outcome = raw.*;

        if (outcome.status != .ReadSource) break raw;

        continuation = outcome.continuation.?.*;

        const pending = continuation.request.?;
        const temporary = arena.allocator();
        const content = pending.cached orelse try std.Io.Dir.cwd().readFileAllocOptions(io, pending.item.path, temporary, .unlimited, .of(u8), 0);
        const builtins: ?scan.Output = if (pending.action == .ReadAsset) &.{} else try readBuiltins(temporary, content);
        loaded = .{ .request = pending, .content = content, .builtins = builtins orelse &.{}, .parse_failed = builtins == null };
        continuation.loaded = &loaded;
        input.continuation = &continuation;
    };

    switch (result.status) {
        .Published => {},
        .ReadSource => unreachable,
        inline else => |failure| return @field(anyerror, @tagName(failure)),
    }

    return owned.executeIn(allocator, @import("zx").columns.pointer(owned.Input, result));
}

fn readBuiltins(allocator: std.mem.Allocator, bytes: []const u8) !?scan.Output {
    var tree = try std.zig.Ast.parse(allocator, bytes.ptr[0..bytes.len :0], .{});

    defer tree.deinit(allocator);

    if (tree.errors.len != 0) return null;

    const Node = std.zig.Ast.Node;
    const Pair = @FieldType(Node.Data, "opt_node_and_opt_node");

    comptime std.debug.assert(@sizeOf(Node.Tag) == 1 and @sizeOf(Node.Data) % @sizeOf(u32) == 0);

    const nodes = tree.nodes;

    const rows = try scan.executeIn(allocator, &.{
        .source = bytes,
        .node_tags = std.mem.sliceAsBytes(nodes.items(.tag)),
        .main_tokens = nodes.items(.main_token),
        .starts = tree.tokens.items(.start),
        .data = std.mem.bytesAsSlice(u32, std.mem.sliceAsBytes(nodes.items(.data))),
        .extra = tree.extra_data,
        .tags = &.{ .pair = @backingInt(Node.Tag.builtin_call_two), .pair_comma = @backingInt(Node.Tag.builtin_call_two_comma), .range = @backingInt(Node.Tag.builtin_call), .range_comma = @backingInt(Node.Tag.builtin_call_comma), .string_literal = @backingInt(Node.Tag.string_literal) },
        .layout = &.{ .stride = @sizeOf(Node.Data) / 4, .pair_first = @offsetOf(Pair, "0") / 4, .pair_second = @offsetOf(Pair, "1") / 4, .range_start = @offsetOf(Node.SubRange, "start") / 4, .range_end = @offsetOf(Node.SubRange, "end") / 4, .missing = @backingInt(Node.OptionalIndex.none) },
    });

    var replacements: ?[]std.meta.Elem(scan.Output) = null;

    for (rows, 0..) |row, index| {
        const literal = row.literal orelse continue;

        if (std.mem.indexOfScalar(u8, literal.raw, 92) == null) continue;
        if (replacements == null) replacements = try allocator.dupe(std.meta.Elem(scan.Output), rows);

        const decoded = try allocator.create(std.meta.Child(@TypeOf(literal)));

        decoded.* = literal.*;

        decoded.decoded = std.zig.string_literal.parseAlloc(allocator, literal.raw) catch |err| switch (err) {
            error.InvalidLiteral => null,
            error.OutOfMemory => return error.OutOfMemory,
        };

        decoded.invalid = decoded.decoded == null;

        const item = try allocator.create(std.meta.Child(@TypeOf(row)));

        item.* = row.*;
        item.literal = decoded;
        replacements.?[index] = item;
    }

    return if (replacements) |decoded| decoded else rows;
}
