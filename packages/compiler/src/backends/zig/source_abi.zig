const std = @import("std");
const zx = @import("zx");
const ir = zx.ir;
const project = @import("frontend").project;
const view = @import("genz").zx.modules.abi_view;

pub fn render(allocator: std.mem.Allocator, modules: ir.NativeModuleTable, options: project.Options) ![]u8 {
    if (@import("parser_options").generated_parser) return renderGenerated(allocator, modules, options);

    var arena = std.heap.ArenaAllocator.init(allocator);

    defer arena.deinit();

    const temporary = arena.allocator();
    var aliases: std.ArrayList(view.Alias) = .empty;
    var scoped = false;

    for (0..modules.count()) |index| {
        const module = modules.at(index);

        if (module.identity != null) scoped = true;
    }

    if (!scoped) return allocator.dupe(u8, "");

    for (0..modules.count()) |index| {
        const module = modules.at(index);

        if (module.identity == null) try aliases.append(temporary, .{ .name = module.specifier, .identity = module.key() });
    }

    var interfaces = options.native_interfaces;
    var externals = options.externals;

    for (options.package_scopes) |scope| {
        if (!std.mem.eql(u8, scope.root, options.root_dir)) continue;

        interfaces = scope.native_interfaces;
        externals = scope.externals;

        break;
    }

    for (interfaces) |entry| {
        if (contains(modules, entry.key())) try aliases.append(temporary, .{ .name = entry.specifier, .identity = entry.key() });
    }

    for (externals) |entry| {
        if (contains(modules, entry.key())) try aliases.append(temporary, .{ .name = entry.specifier, .identity = entry.key() });
    }

    var unique: std.ArrayList(view.Alias) = .empty;

    for (aliases.items, 0..) |alias, index| {
        var repeated = false;
        var conflicting = false;

        for (aliases.items, 0..) |other, other_index| {
            if (!std.mem.eql(u8, alias.name, other.name)) continue;
            if (!std.mem.eql(u8, alias.identity, other.identity)) conflicting = true;
            if (other_index < index) repeated = true;
        }

        if (!repeated and !conflicting) try unique.append(temporary, alias);
    }

    return view.render(allocator, &.{}, unique.items, false);
}

fn contains(modules: ir.NativeModuleTable, identity: []const u8) bool {
    for (0..modules.count()) |index| {
        const module = modules.at(index);

        if (std.mem.eql(u8, module.key(), identity)) return true;
    }

    return false;
}

fn renderGenerated(allocator: std.mem.Allocator, modules: ir.NativeModuleTable, options: project.Options) ![]u8 {
    const memory = zx.memory;
    const generated = @import("generated_source_abi");
    const Input = std.meta.Child(generated.Input);
    const Bindings = std.meta.Child(@FieldType(Input, "modules"));
    const Sources = std.meta.Child(@FieldType(Input, "fallback"));
    const Scopes = std.meta.Child(@FieldType(Input, "scopes"));
    const Lists = std.meta.Child(@FieldType(Sources, "interfaces"));
    const fields = .{ .specifiers = "specifier", .identities = "identity" };
    var arena = std.heap.ArenaAllocator.init(allocator);
    var buffer: [std.heap.page_size_min]u8 = undefined;
    var buffered = std.heap.BufferFirstAllocator.init(&buffer, arena.allocator());

    defer arena.deinit();

    const temporary = buffered.allocator();
    const scopes = options.package_scopes;
    const roots = memory.borrowTextColumn("root", scopes);
    const interfaces = memory.borrowListFields(&.{"native_interfaces"}, fields, scopes);
    const externals = memory.borrowListFields(&.{"externals"}, fields, scopes);

    const defaults: []const project.PackageScope = &.{.{
        .root = options.root_dir,
        .packages = &.{},
        .native_interfaces = options.native_interfaces,
        .externals = options.externals,
    }};

    const default_interfaces = memory.borrowListFields(&.{"native_interfaces"}, fields, defaults);
    const default_externals = memory.borrowListFields(&.{"externals"}, fields, defaults);

    const input: Input = .{
        .modules = &Bindings{ .specifiers = modules.specifiers, .identities = modules.identities },
        .scopes = &Scopes{
            .count = scopes.len,
            .roots = @ptrCast(&roots),
            .interfaces = &interfaces.bind(Lists),
            .externals = &externals.bind(Lists),
        },
        .fallback = &Sources{ .interfaces = &default_interfaces.bind(Lists), .externals = &default_externals.bind(Lists) },
        .root = options.root_dir,
    };

    const output = generated.executeIn(temporary, &input) catch |err| switch (@as(anyerror, err)) {
        error.OutOfMemory, error.Overflow, error.IntegerOverflow => return error.OutOfMemory,
        else => unreachable,
    };

    return if (output) |aliases| view.renderBorrowed(allocator, &.{}, aliases, false) else allocator.dupe(u8, "");
}
