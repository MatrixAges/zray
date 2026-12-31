const std = @import("std");
const compiler = @import("compiler");
const sources = @import("sources.zig");
const std_bundle = @import("std_bundle/root.zig");
const Tier = @FieldType(@import("cli_source").test_cache_check.Input, "tier");

pub const Output = struct { ok: bool = false, tier: Tier = .Uncacheable, cacheable: bool = false, ir_digest: []const u8 = "", pb_digest: []const u8 = "", capabilities: []const []const u8 = &.{}, has_os: bool = false, has_state: bool = false, has_ffi: bool = false, diagnostic: []const u8 = "" };

pub fn classify(io: std.Io, allocator: std.mem.Allocator, backing: std.mem.Allocator, path: []const u8, project_path: ?[]const u8) !Output {
    const loaded = @import("project.zig").load(io, allocator, path, project_path) catch |err| return .{ .diagnostic = @errorName(err) };

    if (loaded.diagnostic) |msg| return .{ .diagnostic = msg };

    var opts = loaded.project;

    _ = try std_bundle.apply(io, allocator, &opts, true, null);
    opts.entry = try std.fs.path.resolve(allocator, &.{ try std.Io.Dir.cwd().realPathFileAlloc(io, ".", allocator), path });

    if (std.mem.endsWith(u8, path, ".gateway.rx")) return if (sources.readText(io, allocator, opts.entry, null)) |_| .{ .ok = true } else |err| .{ .diagnostic = @errorName(err) };

    var cache = compiler.project.ParseCache{ .allocator = allocator };

    defer cache.deinit();

    var diag: std.Io.Writer.Allocating = .init(allocator);
    const prep = if (std.mem.endsWith(u8, path, ".rx")) (@import("rx/preparation/project.zig").run(allocator, .{ .io = io, .project = opts, .writer = &diag.writer, .parse_cache = &cache }) catch |err| return .{ .diagnostic = @errorName(err) }) orelse return .{ .diagnostic = diag.written() } else null;

    var res = if (prep) |p| p.analysis else blk: {
        var libs: @import("library/inputs.zig") = .{ .allocator = allocator };

        defer libs.deinit();

        const text = (sources.readText(io, allocator, opts.entry, null) catch |err| return .{ .diagnostic = @errorName(err) }).source;
        const det = sources.readDetectingRx(io, allocator, text, opts, &cache, null, &libs) catch |err| return .{ .diagnostic = @errorName(err) };

        try std_bundle.ensureLoaded(io, &libs, opts, det.sources, &.{});

        opts.compiled_libraries = libs.libraries.items;

        break :blk try compiler.analyzeProjectWithCache(allocator, det.sources, opts, &cache);
    };

    defer res.deinit();

    if (res.value == .diagnostic) return .{ .diagnostic = try allocator.dupe(u8, res.value.diagnostic.message) };

    const r = try compiler.project.test_tier.classify(allocator, backing, res.value.ir.functions, res.value.ir.types, res.value.ir.native_modules, &res.value.ir, if (res.entry_function) |id| &.{@backingInt(id)} else &.{}, if (prep) |p| p.provider_bindings else &.{}, false);

    return .{ .ok = true, .tier = switch (r.tier) { inline else => |t| @field(Tier, @tagName(t)) }, .cacheable = r.cacheable, .ir_digest = r.transitive_ir_digest, .pb_digest = r.provider_bindings_digest, .capabilities = r.capabilities, .has_os = r.has_os, .has_state = r.has_state, .has_ffi = r.has_ffi };
}
