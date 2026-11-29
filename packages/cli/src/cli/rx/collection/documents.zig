const std = @import("std");
const compiler = @import("compiler");
const rx = @import("rx");
const analysis = @import("rx_analysis");
const Text = @import("../../sources/text.zig");
const state = @import("state.zig");
const State = state.State;
const Error = state.effects.Error;
const abi = @import("cli_abi");
const CollectionDocument = abi.layouts.@"zig:rx_collection_host".CollectionDocument;
const XmlValidation = abi.native.@"zig:rx_collection_host".XmlValidation;
const GatewayRoutes = abi.layouts.@"zig:rx_collection_host".GatewayRoutes;

pub fn collectZxReferences(handle: *const anyopaque, file: *const CollectionDocument) Error![]const []const u8 {
    const self = State.get(handle);

    self.documents.items[@intCast(file.row)] = .{ .zx = .{ .path = file.relative, .source = file.source } };

    const parsed = self.cache.getModule(file.source, file.absolute) catch |err| return self.failure.save(err);

    if (parsed.diagnostic() == null) {
        var collector = self.collector(file.absolute);

        analysis.project.source_graph.references.collectZx(&collector, parsed) catch |err| return self.failure.save(err);
    }

    return self.references.items;
}

pub fn parseCollectionXml(handle: *const anyopaque, file: *const CollectionDocument) Error!bool {
    const self = State.get(handle);
    const cache = if (file.retained) self.options.texts else null;
    const text: Text.Read = .{ .bytes = file.source, .fresh = file.fresh };
    const document = Text.parseRx(self.allocator, cache, file.absolute, text) catch |err| return self.failure.save(err);
    const parsed = document.xml;

    if (parsed.value == .diagnostic) return diagnose(self, file.relative, parsed.value.diagnostic);

    const scope = compiler.project.ImportScope.init(self.project.package_scopes, file.absolute);
    const packages = scope.dependencies(self.project.packages);
    const module: rx.ModuleSource = .{ .path = file.relative, .node = parsed.value.node, .packages = packages, .references = document.references };

    self.documents.items[@intCast(file.row)] = .{ .xml = .{ .module = module, .bytes = file.source } };

    return true;
}

pub fn validateCollectionXml(handle: *const anyopaque, row: u64) Error!XmlValidation {
    const self = State.get(handle);
    const module = &self.documents.items[@intCast(row)].xml.module;
    self.checked = rx.validateSource(self.backing, module) catch |err| return self.failure.save(err);

    const checked = &self.checked.?;

    if (checked.value == .diagnostic) {
        _ = try diagnose(self, module.path, checked.value.diagnostic);

        return .Invalid;
    }

    const data = checked.value.data;

    if (data == .gateway and (data.gateway.attributes.protocol orelse .http) == .http) return .HttpGateway;

    return .Valid;
}

pub fn prepareCollectionGateway(allocator: std.mem.Allocator, handle: *const anyopaque, row: u64) (Error || std.mem.Allocator.Error)!?*const GatewayRoutes {
    const self = State.get(handle);
    const module = &self.documents.items[@intCast(row)].xml.module;
    const attrs = self.checked.?.value.data.gateway.attributes;

    self.result.gateway_analysis = analysis.gateway.analyze(self.backing, .{
        .owner = module.path,
        .node = module.node,
        .validated_attributes = attrs,
    }) catch |err| return self.failure.save(err);

    const value = &self.result.gateway_analysis.?.value;

    if (value.* != .diagnostic) {
        const definition = &value.definition;
        const route_services = try allocator.alloc([]const u8, definition.routes.len);

        for (definition.routes, route_services) |route, *service| service.* = route.service;

        const routes = try allocator.create(GatewayRoutes);

        routes.* = .{ .route_services = route_services, .service_routes = definition.service_routes };

        return routes;
    }

    const issue = value.diagnostic;

    self.options.writer.print("{s}:{d}:{d}: {s}: {s}\n", .{ issue.path, issue.location.line, issue.location.column, issue.code, issue.message }) catch |err| return self.failure.save(err);

    return null;
}

pub fn collectXmlReferences(handle: *const anyopaque, row: u64, absolute: []const u8) Error!?[]const []const u8 {
    const self = State.get(handle);
    var collector = self.collector(absolute);
    const module = self.documents.items[@intCast(row)].xml.module;

    analysis.project.source_graph.references.collect(&collector, module) catch |err| {
        if (err == error.InvalidSourceGraph) return null;

        return self.failure.save(err);
    };

    return self.references.items;
}

fn diagnose(self: *State, path: []const u8, issue: rx.Diagnostic) Error!bool {
    self.options.writer.print("{s}:{d}:{d}: {t}: {s}\n", .{ path, issue.location.line, issue.location.column, issue.code, issue.message }) catch |err| return self.failure.save(err);

    return false;
}
