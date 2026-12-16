const std = @import("std");
const zx = @import("zx");
const dsl = @import("dsl");
const rx = @import("rx");
const target = @import("call/target.zig");
const Flow = @import("project/flow.zig");
pub const Options = struct { owner: []const u8, node: rx.ast.Node, validated_attributes: ?Attributes = null };

pub const Definition = struct {
    source_path: []const u8,
    name: []const u8,
    protocol: ?rx.gateway.Protocol,
    security: ?rx.gateway.Security = null,
    listen: ?[]const u8,
    routes: []const Route,
    service_routes: []const u32,
    max_header_bytes: u32,
    max_body_bytes: u32,
    timeout_ms: u32 = 0,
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

pub fn analyze(allocator: std.mem.Allocator, options: Options) rx.HostError!Result {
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

fn analyzeIn(allocator: std.mem.Allocator, backing: std.mem.Allocator, options: Options, attributes: Attributes) rx.HostError!Value {
    var scratch = std.heap.ArenaAllocator.init(backing);

    defer scratch.deinit();

    const entry = zx.facade.Operation(@import("generated_execution_compiler_facade"), "RxGatewayRoutes", "rx_gateway_routes");
    const Input = entry.ValueInput;
    const LimitsField = @FieldType(Input, "limits");
    const LayoutField = @FieldType(Input, "layout");
    const limits_val: zx.facade.DerefOne(LimitsField) = .{ .header_bytes = attributes.max_header_bytes, .listen = attributes.listen };
    const layout_val = comptime rx.astLayout(zx.facade.DerefOne(LayoutField));

    const plan = entry.executeCanonical(scratch.allocator(), .{
        .owner = options.owner,
        .root = std.mem.asBytes(&options.node),
        .protocol = if (attributes.protocol) |protocol| @tagName(protocol) else null,
        .limits = limits_val,
        .methods = std.meta.fieldNames(rx.gateway.Method),
        .layout = layout_val,
    }) catch |err| return generatedError(err);

    if (plan.failure) |issue| {
        const diagnostic = try target.failure(allocator, .{
            .path = plan.owner,
            .location = Flow.borrow(rx.ast.Location, issue.location).*,
            .code = "context",
            .message = issue.message,
        });

        return .{ .diagnostic = diagnostic.diagnostic };
    }

    const routes = try allocator.alloc(Route, plan.routes.len);

    for (routes, plan.routes, 0..) |*route, row, index| {
        const first = plan.service_routes[row.service_index];

        const timeout_ms: u32 = if (row.timeout_raw) |raw|
            std.fmt.parseInt(u32, std.mem.trim(u8, raw, " \t\r\n"), 10) catch attributes.timeout_ms

        else
            attributes.timeout_ms;

        route.* = .{
            .path = try allocator.dupe(u8, row.path),
            .method = if (row.method) |method| @fromBackingInt(@intCast(method)) else null,
            .service = if (first == index) try allocator.dupe(u8, row.service) else routes[first].service,
            .service_index = row.service_index,
            .location = Flow.borrow(rx.ast.Location, row.location).*,
            .timeout_ms = timeout_ms,
        };
    }

    return .{ .definition = .{
        .source_path = try allocator.dupe(u8, plan.owner),
        .name = try allocator.dupe(u8, attributes.name),
        .protocol = attributes.protocol,
        .security = attributes.security,
        .listen = if (attributes.listen) |listen| try allocator.dupe(u8, listen) else null,
        .routes = routes,
        .service_routes = try allocator.dupe(u32, plan.service_routes),
        .max_header_bytes = attributes.max_header_bytes,
        .max_body_bytes = attributes.max_body_bytes,
        .timeout_ms = attributes.timeout_ms,
    } };
}

fn failure(allocator: std.mem.Allocator, path: []const u8, issue: rx.Diagnostic) std.mem.Allocator.Error!Value {
    const failed = try target.failure(allocator, .{ .path = path, .location = issue.location, .code = @tagName(issue.code), .message = issue.message });

    return .{ .diagnostic = failed.diagnostic };
}

pub const Route = struct {
    path: []const u8,
    method: ?rx.gateway.Method,
    service: []const u8,
    service_index: u32 = 0,
    location: rx.ast.Location,
    timeout_ms: u32 = 0,
};

fn generatedError(err: anyerror) rx.HostError {
    return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.Overflow, error.IntegerOverflow, error.TableFull => error.InternalOverflow,
        else => unreachable,
    };
}
