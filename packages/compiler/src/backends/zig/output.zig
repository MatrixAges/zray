const std = @import("std");
const zx = @import("zx");
pub const available = @import("parser_options").generated_parser;
pub const manifest_read = if (available) @import("generated_output_manifest_read") else null;
pub const manifest_write = if (available) @import("generated_output_manifest_write") else null;
pub const inventory = assembly.Inventory;
pub const assembly = @import("output/assembly.zig");

pub const Input = struct {
    paths: []const []const u8,
    hashes: []const u64,
    previous_paths: []const []const u8,
    previous_hashes: []const u64,
    present: bool,
};

pub const Selection = struct { changed: []const u32, aligned: bool };

pub const Changes = struct {
    arena: std.heap.ArenaAllocator,
    value: Selection,
    pub fn deinit(self: *@This()) void {
        self.arena.deinit();

        self.* = undefined;
    }
};

pub fn changes(workspace: std.mem.Allocator, input: Input) std.mem.Allocator.Error!Changes {
    var arena = std.heap.ArenaAllocator.init(workspace);

    errdefer arena.deinit();

    const allocator = arena.allocator();

    if (comptime !available) return .{ .arena = arena, .value = try @import("output_seed.zig").changes(allocator, input) };

    const entry = @import("generated_output_changes");
    const Fields = std.meta.Child(entry.Input);

    const fields: Fields = .{
        .paths = input.paths,
        .hashes = input.hashes,
        .previous_paths = input.previous_paths,
        .previous_hashes = input.previous_hashes,
        .present = input.present,
    };

    const result = zx.columns.invoke(entry.executeValue, allocator, &fields) catch |err| return failure(err);

    return .{ .arena = arena, .value = .{ .changed = result.changed, .aligned = result.aligned } };
}

fn failure(err: anyerror) std.mem.Allocator.Error {
    return switch (err) {
        error.OutOfMemory, error.IntegerOverflow, error.Overflow => error.OutOfMemory,
        else => @panic("invalid generated file ledger"),
    };
}

pub const tree = struct {
    const genz = @import("genz");
    const partition = @import("partition.zig");
    const planning = @import("partition/build.zig");
    const Bundle = @import("library.zig").Bundle;
    const File = partition.File;

    pub fn write(io: std.Io, allocator: std.mem.Allocator, workspace: std.mem.Allocator, output: []const u8, bundle: Bundle, partitions: u32) !void {
        const groups = try inventory.group(allocator, bundle.modules);
        const prepared = try assembly.prepare(allocator, &bundle, groups, partitions != 0);
        var scratch = std.heap.ArenaAllocator.init(workspace);

        defer scratch.deinit();

        const functions = functions: {
            var frame: Frame = .{
                .io = io,
                .allocator = allocator,
                .workspace = workspace,
                .scratch = scratch.allocator(),
                .bundle = &bundle,
                .tree = prepared,
                .functions = groups.functions,
                .partitions = partitions,
            };

            if (comptime available) {
                const entry = @import("generated_bootstrap_tree");
                const input: std.meta.Child(entry.Input) = .{ .partitioned = partitions != 0 };
                const steps = try entry.executeIn(scratch.allocator(), &input);

                for (steps) |step| switch (step) {
                    .Adapters => for (0..bundle.public_modules.len) |index| try frame.adapter(index),
                    .Originals => try frame.originals(),
                    .Root => try frame.root(false),
                    .PartitionedRoot => try frame.root(true),
                    .Place => try frame.place(),
                };
            } else {
                for (0..bundle.public_modules.len) |index| try frame.adapter(index);
                if (partitions != 0) try frame.originals();
                try frame.root(partitions != 0);
                if (partitions != 0) try frame.place();
            }

            break :functions frame.functions;
        };

        try @import("output/mirror.zig").write(io, allocator, workspace, output, .{ .head = prepared.files, .functions = functions });
    }

    const Frame = struct {
        io: std.Io,
        allocator: std.mem.Allocator,
        workspace: std.mem.Allocator,
        scratch: std.mem.Allocator,
        bundle: *const Bundle,
        tree: assembly.Assembly,
        functions: []const File,
        partitions: u32,
        original: partition.layout.FunctionFiles = undefined,
        fn adapter(self: *const Frame, index: usize) !void {
            const module = &self.bundle.public_modules[index];

            self.tree.files[self.tree.sections.adapters + index].source = try genz.host.bootstrapReexports(self.allocator, self.workspace, .{
                .member = module.name,
                .value_entry = module.value_entry,
                .state_entry = module.state_entry,
                .allocator_entry = module.allocator_entry,
                .pending_entry = module.pending_entry,
                .constant_only = module.constant_only,
            });
        }
        fn originals(self: *Frame) !void {
            const slots = self.tree.sections;
            self.original = try inventory.originals(self.allocator, self.scratch, self.functions, self.tree.files[slots.originals..slots.original_root]);
            self.tree.files[slots.original_root].source = try partition.indexedRoot(self.allocator, self.workspace, self.original, null);
        }

        fn root(self: *const Frame, partitioned: bool) !void {
            self.tree.files[self.tree.sections.root].source = try partition.rootBacked(self.allocator, self.workspace, self.tree.modules, partitioned);
        }
        fn place(self: *Frame) !void {
            const slots = self.tree.sections;
            self.functions = try planning.plan(self.io, self.allocator, self.workspace, self.scratch, self.functions, self.original, self.tree.files[slots.support..slots.signatures], self.partitions);
        }
    };
};
