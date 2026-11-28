const std = @import("std");
const dsl = @import("dsl");
const rx = @import("rx");
const target = @import("call/target.zig");
pub const Options = struct { owner: []const u8, node: rx.ast.Node, validated_attributes: ?Attributes = null };

pub const Definition = struct {
    source_path: []const u8,
    name: []const u8,
    protocol: ?rx.gateway.Protocol,
    listen: ?[]const u8,
    routes: []const Route,
    service_routes: []const u32,
    max_header_bytes: u32,
    max_body_bytes: u32,
};

pub const Value = union(enum) { definition: Definition, diagnostic: target.Diagnostic };
const Attributes = @FieldType(rx.gateway.Gateway.Data, "attributes");

pub const Result = struct {
    arena: std.heap.ArenaAllocator,
    value: Value,
    pub fn deinit(self: *Result) void {
        self.arena.deinit();

        self.* = undefined;
    }
};

pub fn analyze(allocator: std.mem.Allocator, options: Options) std.mem.Allocator.Error!Result {
    var arena = std.heap.ArenaAllocator.init(allocator);

    errdefer arena.deinit();

    const owned = arena.allocator();

    const value = if (options.validated_attributes) |attributes|
        try analyzeIn(owned, allocator, options, attributes)

    else value: {
        var checked = try dsl.validate(rx.gateway.Gateway, allocator, options.node, {});

        defer checked.deinit();

        if (checked.value == .diagnostic) break :value try failure(owned, options.owner, checked.value.diagnostic);

        break :value try analyzeIn(owned, allocator, options, checked.value.data.attributes);
    };

    return .{ .arena = arena, .value = value };
}

fn analyzeIn(allocator: std.mem.Allocator, backing: std.mem.Allocator, options: Options, attributes: Attributes) std.mem.Allocator.Error!Value {
    const owner = rx.normalizeGatewayPath(allocator, options.owner) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;

        return failure(allocator, options.owner, .{ .code = .context, .location = options.node.location, .element = options.node.name, .message = "Gateway must have a project-relative .gateway.rx path" });
    };

    if ((attributes.protocol orelse .http) != .http) return failure(allocator, owner, .{ .code = .context, .location = target.attribute(options.node, "protocol").value_location, .element = options.node.name, .message = "Gateway execution analysis currently supports HTTP only" });

    var reporter: dsl.Reporter = .{};

    const collected = collectRoutes(allocator, backing, owner, options.node, &reporter) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;

        return failure(allocator, owner, reporter.diagnostic.?);
    };

    if (checkLimits(attributes.max_header_bytes, attributes.listen orelse "127.0.0.1:8080")) |message| return failure(allocator, owner, .{ .code = .context, .location = options.node.location, .element = options.node.name, .message = message });

    return .{ .definition = .{
        .source_path = owner,
        .name = try allocator.dupe(u8, attributes.name),
        .protocol = attributes.protocol,
        .listen = if (attributes.listen) |listen| try allocator.dupe(u8, listen) else null,
        .routes = collected.routes,
        .service_routes = collected.service_routes,
        .max_header_bytes = attributes.max_header_bytes,
        .max_body_bytes = attributes.max_body_bytes,
    } };
}

fn failure(allocator: std.mem.Allocator, path: []const u8, issue: rx.Diagnostic) std.mem.Allocator.Error!Value {
    const failed = try target.failure(allocator, .{ .path = path, .location = issue.location, .code = @tagName(issue.code), .message = issue.message });

    return .{ .diagnostic = failed.diagnostic };
}

const header_limit_message = "max_header_bytes must be between 1 and 16777216";
const listen_message = "HTTP listen requires a numeric IP address and port";

fn checkLimits(header_bytes: u32, listen: []const u8) ?[]const u8 {
    if (comptime @import("rx_options").generated_graph) {
        var empty = std.heap.FixedBufferAllocator.init(&.{});
        const issue = @import("generated_rx_gateway_limits").executeValue(empty.allocator(), &.{ .header_bytes = header_bytes, .listen = listen }) catch unreachable;

        switch (issue) {
            .None => {},
            .Header => return header_limit_message,
            .Listen => return listen_message,
        }
    } else {
        if (header_bytes == 0 or header_bytes > 16 * 1024 * 1024) return header_limit_message;
        if (!seedPort(listen)) return listen_message;
    }

    _ = std.Io.net.IpAddress.parseLiteral(listen) catch return listen_message;

    return null;
}

fn seedPort(listen: []const u8) bool {
    const separator = if (std.mem.startsWith(u8, listen, "["))
        (std.mem.indexOf(u8, listen, "]:") orelse return false) + 1

    else
        std.mem.indexOfScalar(u8, listen, ':') orelse return false;

    const port = listen[separator + 1 ..];

    if (port.len == 0) return false;
    for (port) |byte| if (!std.ascii.isDigit(byte)) return false;

    return true;
}

pub const Route = struct {
    path: []const u8,
    method: ?rx.gateway.Method,
    service: []const u8,
    service_index: u32 = 0,
    location: rx.ast.Location,
};

pub const Collected = struct { routes: []const Route = &.{}, service_routes: []const u32 = &.{} };

const Row = struct {
    node: *const rx.ast.Node,
    parent: ?u32,
    group: bool,
    part: []const u8,
    method: ?u32,
};

fn collectRoutes(allocator: std.mem.Allocator, backing: std.mem.Allocator, owner: []const u8, node: rx.ast.Node, reporter: *dsl.Reporter) dsl.Error!Collected {
    if (node.children.len == 0) return .{};

    var scratch = std.heap.ArenaAllocator.init(backing);

    defer scratch.deinit();

    const temporary = scratch.allocator();
    var rows: std.MultiArrayList(Row) = .empty;

    try flatten(temporary, &rows, node.children, null);

    const nodes = rows.items(.node);
    const parents = rows.items(.parent);
    const groups = rows.items(.group);
    const parts = rows.items(.part);
    const methods = rows.items(.method);
    const layout = @import("generated_rx_gateway_layout").executeValue(temporary, &.{ .parts = parts, .groups = groups, .parents = parents }) catch |err| return generatedError(err);
    const paths = layout.paths;
    const services = try temporary.alloc(?[]const u8, layout.lengths.len);

    for (services, 0..) |*service, row| {
        service.* = null;

        if (groups[row]) continue;

        service.* = rx.resolveModulePath(temporary, owner, target.attribute(nodes[row].*, "service").value) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;

            continue;
        };
    }

    const conflicts = @import("generated_rx_gateway_conflicts").executeValue(temporary, &.{
        .paths = paths,
        .groups = groups,
        .methods = methods,
        .services = services,
    }) catch |err| return generatedError(err);

    switch (conflicts.issue) {
        .None => {},
        .Overlap => return fail(nodes[@intCast(conflicts.row)].*, "path", "Gateway routes overlap after Group prefix expansion", reporter),
        .Service => return fail(nodes[@intCast(conflicts.row)].*, "service", "Gateway service must resolve to an ordinary module inside the project", reporter),
    }

    if (layout.lengths.len != rows.len) {
        const key = if (groups[layout.lengths.len]) "prefix" else "path";

        return fail(nodes[layout.lengths.len].*, key, "Gateway paths must be absolute literal paths without query, fragment, parameters or wildcards", reporter);
    }

    const routes = try allocator.alloc(Route, @intCast(layout.routes));
    var next: usize = 0;

    for (nodes, paths, services, groups, methods) |source, path, service, group, method| {
        if (group) continue;

        const service_index = conflicts.route_services[next];
        const first = conflicts.service_routes[service_index];
        const name = if (first == next) try allocator.dupe(u8, service.?) else routes[first].service;

        routes[next] = .{
            .path = try allocator.dupe(u8, path),
            .method = if (method) |tag| @as(rx.gateway.Method, @fromBackingInt(@intCast(tag))) else null,
            .service = name,
            .service_index = service_index,
            .location = source.location,
        };

        next += 1;
    }

    return .{ .routes = routes, .service_routes = try allocator.dupe(u32, conflicts.service_routes) };
}

fn flatten(allocator: std.mem.Allocator, rows: *std.MultiArrayList(Row), nodes: []const rx.ast.Node, parent: ?u32) std.mem.Allocator.Error!void {
    for (nodes) |*node| {
        const group = std.mem.eql(u8, node.name, "Group");
        const key = if (group) "prefix" else "path";
        const method = if (target.optionalAttribute(node.*, "method")) |value| std.meta.stringToEnum(rx.gateway.Method, value.value).? else null;
        const row = std.math.cast(u32, rows.len) orelse return error.OutOfMemory;

        try rows.append(allocator, .{
            .node = node,
            .parent = parent,
            .group = group,
            .part = target.attribute(node.*, key).value,
            .method = if (method) |value| @backingInt(value) else null,
        });

        if (group) try flatten(allocator, rows, node.children, row);
    }
}

fn generatedError(err: anyerror) std.mem.Allocator.Error {
    return switch (err) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => error.OutOfMemory,
        else => unreachable,
    };
}

fn fail(node: rx.ast.Node, key: []const u8, message: []const u8, reporter: *dsl.Reporter) dsl.Error {
    return reporter.fail(.{ .code = .context, .location = target.attribute(node, key).value_location, .element = node.name, .attribute = key, .message = message });
}
