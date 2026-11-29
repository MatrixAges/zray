const std = @import("std");
const kinds = @import("../../schema.zig").attribute_roles;
const paths = @import("../../root.zig").Paths;
const dsl = @import("dsl");
const checks = @import("../../checks.zig");
const Policy = checks.Policy;

const Issue = enum {
    None,
    Expression,
    Static,
    Empty,
    EmptyField,
    CallTarget,
    CallSetter,
    CallModule,
    ModuleChildren,
    ModuleFunction,
    ImportModule,
    TypeSource,
    TypeAlias,
    FieldName,
    RouteService,
};

pub const Finding = struct { issue: Issue, index: usize = 0 };

fn inspect(comptime policy: Policy, attributes: anytype, node: anytype) Finding {
    var finding: Finding = .{ .issue = .None };

    for (0..node.attributeCount()) |index| {
        const item = node.schemaAttribute(index);
        const role = kinds.role(node.name(), item.name);
        const braced = role == .Expression or role == .Type;

        if (role != .Value and (item.kind == .expression) != braced) {
            return .{ .issue = if (braced) .Expression else .Static, .index = index };
        }

        if (policy == .StoreField and std.mem.eql(u8, item.name, "value")) continue;
        if (item.kind == .string and role == .Value) continue;
        if (finding.issue != .None and (policy != .StoreField or !std.mem.eql(u8, item.name, "name"))) continue;

        if (std.mem.trim(u8, item.value, " \t\r\n").len == 0) {
            finding = .{ .issue = if (policy == .StoreField) .EmptyField else .Empty, .index = index };
        }
    }

    if (finding.issue != .None) return finding;

    switch (policy) {
        .Common, .StoreField => {},
        .Module => if (attributes.@"fn") |reference| {
            if (node.childCount() != 0) return .{ .issue = .ModuleChildren };
            if (!paths.isFunctionReference(reference)) return .{ .issue = .ModuleFunction };
        },
        .Call => {
            if ((attributes.@"fn" == null) == (attributes.module == null)) return .{ .issue = .CallTarget };

            if (attributes.module) |reference| {
                if (attributes.setter != null) return .{ .issue = .CallSetter };
                if (!paths.isModuleReference(reference)) return .{ .issue = .CallModule };
            }
        },
        .Import => if (!paths.isModuleReference(attributes.from)) return .{ .issue = .ImportModule },
        .Route => if (!paths.isModuleReference(attributes.service)) return .{ .issue = .RouteService },
        .Type => {
            if (!paths.isFunctionReference(attributes.from)) return .{ .issue = .TypeSource };
            if (!identifier(attributes.as)) return .{ .issue = .TypeAlias };
        },
        .Field => if (!identifier(attributes.name)) return .{ .issue = .FieldName },
    }

    return finding;
}

fn identifier(name: []const u8) bool {
    return @import("frontend").binding_path.valid(name) and std.mem.indexOfScalar(u8, name, '.') == null;
}

pub fn validate(comptime policy: Policy, attributes: anytype, node: anytype, reporter: *dsl.Reporter) dsl.Error!void {
    const result = inspect(policy, attributes, node);

    switch (result.issue) {
        .None => {},
        .Expression, .Static, .Empty, .EmptyField => {
            const attribute = node.schemaAttribute(result.index);

            return reporter.fail(.{
                .code = if (result.issue == .Expression or result.issue == .Static) .invalid_attribute else .context,
                .location = attribute.value_location,
                .element = node.name(),
                .attribute = attribute.name,
                .message = switch (result.issue) {
                    .Expression => "This attribute requires a braced expression",
                    .Static => "This attribute requires a quoted static string",
                    .Empty => "RX attribute must not be empty",
                    .EmptyField => "Field name and type must not be empty",
                    else => unreachable,
                },
            });
        },
        .CallTarget => return checks.fail(node, "module", "Call requires exactly one of fn or module", reporter),
        .CallSetter => return checks.fail(node, "setter", "Store authorization belongs inside the called RX module", reporter),
        .CallModule => return checks.fail(node, "module", "Module must reference a local RX path or a declared package module", reporter),
        .ModuleChildren => return checks.fail(node, "fn", "Module.fn cannot be combined with child declarations or steps", reporter),
        .ModuleFunction => return checks.fail(node, "fn", "Module.fn must reference a ZX source file", reporter),
        .ImportModule => return checks.fail(node, "from", "Import must reference a relative module file path", reporter),
        .TypeSource => return checks.fail(node, "from", "Type must reference a ZX source file", reporter),
        .TypeAlias => return checks.fail(node, "as", "Type alias must be one ZX identifier", reporter),
        .FieldName => return checks.fail(node, "name", "Field name must be one ZX identifier", reporter),
        .RouteService => return checks.fail(node, "service", "Route service must reference a relative module file path", reporter),
    }
}
