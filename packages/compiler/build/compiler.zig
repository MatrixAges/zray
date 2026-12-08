const std = @import("std");
const entries = @import("entries.zig");
pub const ModuleBinding = struct { metadata: entries.ModuleEntry, module: *std.Build.Module };

pub const ParserModules = struct {
    host_metadata: *std.Build.Step.Compile,
    standard: *std.Build.Module,
    type_views: *std.Build.Module,
    nominal_data: *std.Build.Module,
    bindings: []const ModuleBinding,
    execution: *std.Build.Module,
    io: *std.Build.Module,
    execution_host_bridge: *std.Build.Module,
    pub fn get(self: @This(), name: []const u8) *std.Build.Module {
        for (self.bindings) |binding| {
            if (std.mem.eql(u8, binding.metadata.entry.name, name)) return binding.module;
        }

        unreachable;
    }
};

pub const Modules = struct { frontend: *std.Build.Module, compiler: *std.Build.Module };

pub fn create(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, core: *std.Build.Module, lexer: *std.Build.Module, parser: ParserModules, lint: *std.Build.Module) Modules {
    const frontend = b.createModule(.{
        .root_source_file = b.path("src/zx/frontend.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "lexer", .module = lexer },
            .{ .name = "zx", .module = core },
            .{ .name = "dsl", .module = b.dependency("dsl", .{ .target = target, .optimize = optimize }).module("dsl") },
            .{ .name = "lint", .module = lint },
            .{ .name = "standard_interfaces", .module = @import("standard.zig").create(b, parser.host_metadata) },
        },
    });

    frontend.addImport("type_views", parser.type_views);
    frontend.addImport("nominal_data", parser.nominal_data);

    frontend.addImport("xml_adapter", b.createModule(.{
        .root_source_file = b.path("src/rx/syntax_adapter/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "dsl", .module = b.dependency("dsl", .{ .target = target, .optimize = optimize }).module("dsl") },
            .{ .name = "zx", .module = core },
        },
    }));

    frontend.addImport("zxc_standard", parser.standard);
    frontend.addImport("project_execution_abi", parser.execution.import_table.get("zxc_abi").?);
    parser.execution.addImport("project_host", frontend);

    for (parser.bindings) |binding| {
        if (binding.metadata.entry.owner == .frontend) frontend.addImport(binding.metadata.import_name, binding.module);
    }

    const genz_dependency = b.dependency("genz", .{ .target = target, .optimize = optimize });

    const genz = b.createModule(.{
        .root_source_file = genz_dependency.module("genz").root_source_file,
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "zx", .module = core }},
    });

    const module = b.createModule(.{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "frontend", .module = frontend },
            .{ .name = "dsl", .module = b.dependency("dsl", .{ .target = target, .optimize = optimize }).module("dsl") },
            .{ .name = "zx", .module = core },
            .{ .name = "genz", .module = genz },
            .{ .name = "lint", .module = lint },
        },
    });

    genz.addImport("zxc_standard", parser.standard);
    genz.addImport("execution_host_bridge", parser.execution_host_bridge);
    module.addImport("zxc_standard", parser.standard);
    module.addImport("generated_bootstrap_constants", parser.get("bootstrap_constants"));
    module.addImport("output_execution_abi", parser.execution.import_table.get("zxc_abi").?);
    parser.execution.addImport("output_host", module);
    parser.execution.addImport("hardware_graph_host", module);
    genz.addImport("execution_abi", parser.execution.import_table.get("zxc_abi").?);
    parser.execution.addImport("lowering_host", genz);
    parser.execution.addImport("ast_rows", genz);

    for (parser.bindings) |binding| {
        if (binding.metadata.entry.owner == .compiler) module.addImport(binding.metadata.import_name, binding.module);
        if (binding.metadata.entry.owner == .genz) genz.addImport(binding.metadata.import_name, binding.module);
    }

    return .{ .frontend = frontend, .compiler = module };
}

pub fn nominalData(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, core: *std.Build.Module) *std.Build.Module {
    return b.createModule(.{
        .root_source_file = b.path("src/zx/modules/nominal_origins/root.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "zx", .module = core }},
    });
}

pub fn typeViews(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, core: *std.Build.Module) *std.Build.Module {
    return b.createModule(.{
        .root_source_file = b.path("src/zx/analysis/types/view.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "zx", .module = core }},
    });
}
