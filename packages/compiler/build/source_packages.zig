const Package = @import("generation_manifest.zig").Package;

pub const entries: []const Package = &.{
    .{ .specifier = "genz/reference_imports", .entry = "genz/analysis/references/imports.rx" },
    .{ .specifier = "genz/reference_mark", .entry = "genz/analysis/references/mark.zx" },
    .{ .specifier = "genz/reference_model", .entry = "genz/analysis/references/model.zx" },
    .{ .specifier = "genz/reference_roots", .entry = "genz/analysis/references/roots.zx" },
    .{ .specifier = "genz/name_constants", .entry = "genz/analysis/names/const.zx" },
    .{ .specifier = "genz/partition_groups", .entry = "genz/analysis/partition/plan.rx" },
    .{ .specifier = "genz/abi/model", .entry = "genz/analysis/abi/view/model.zx" },
    .{ .specifier = "compiler/error_effects", .entry = "core/error_effects/analyze.zx" },
    .{ .specifier = "core/error_effects/functions", .entry = "core/error_effects/functions/analyze.rx" },
    .{ .specifier = "compiler/type_name", .entry = "zx/frontend/type_name/normalize.zx" },
    .{ .specifier = "lint/naming", .entry = "lint/naming/check.zx" },
};
