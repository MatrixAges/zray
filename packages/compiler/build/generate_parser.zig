const std = @import("std");
const zx = @import("zx");
const compiler = @import("compiler");
const analysis = @import("rx_analysis");
const manifest = @import("generation_manifest.zig");
const Resident = @import("resident/state.zig");
const Files = @import("resident/files.zig");
const fingerprint = compiler.input_fingerprint;
const publication = compiler.input_generation;
const generation = @import("shared_generation.zig");

pub fn main(init: std.process.Init) !void {
    const allocator = init.arena.allocator();
    const args = try init.minimal.args.toSlice(allocator);
    const kind = compiler.resident_protocol.command(args);

    return switch (kind) {
        .Missing => error.MissingCommand,
        .Unknown => error.UnknownCommand,
        .Incomplete => error.OutputCountMismatch,
        .StandardAbi => @import("generate_types.zig").generate(init, args[2]),
        .Manifest, .Partitioned => @import("resident/service.zig").run(init, .{
            .manifest = args[2],
            .output = args[3],
            .cache = args[4],
            .partitions = if (kind == .Partitioned) try std.fmt.parseInt(u32, args[6], 10) else 0,
        }),
        .Serve, .Warm => @import("resident/service.zig").serve(init, args[2], if (kind == .Warm) .{
            .manifest = args[3],
            .output = args[4],
            .cache = args[2],
            .partitions = try std.fmt.parseInt(u32, args[5], 10),
            .write = false,
        } else null),
    };
}

/// One generation: the manifest naming the entries and source roots, the output tree, the cache directory and the
/// partition count. Without `write` it only analyzes, leaving the output as it is.
pub const Request = compiler.resident_protocol.Request;

/// Runs `request` and returns its summary line, or nothing when the output is already current.
pub fn generate(io: std.Io, allocator: std.mem.Allocator, resident: *Resident, request: Request) ![]const u8 {
    const manifest_source = try std.Io.Dir.cwd().readFileAlloc(io, request.manifest, allocator, .unlimited);
    const project = try std.json.parseFromSliceLeaky(manifest.Project, allocator, manifest_source, .{});

    if (project.entries.len == 0) return error.EmptyEntrySet;

    const owned = resident.inputAllocator(allocator);
    const stamp_path = if (request.write) try std.fs.path.join(allocator, &.{ request.output, publication.stamp_name }) else "";
    const workflow = @import("generated_generation_request");
    const StepInput = std.meta.Child(workflow.Input);
    const Input = std.meta.Child(@FieldType(StepInput, "input"));
    const memory = zx.memory;
    const pkg_cols = memory.borrowReadFields(.{ .specifiers = "specifier", .entries = "entry" }, project.packages);
    const root_cols = memory.borrowReadFields(.{ .paths = "path", .prefixes = "prefix" }, project.roots);
    const iface_cols = memory.borrowReadFields(.{ .specifiers = "specifier", .paths = "path", .modules = "module", .resolve_members = "resolve_members" }, project.interfaces);
    const epoch_cols = memory.borrowReadFields(.{ .fingerprints = "fingerprint" }, resident.epochs.items);
    const packages = pkg_cols.bind(std.meta.Child(@FieldType(Input, "packages")));
    const roots = root_cols.bind(std.meta.Child(@FieldType(Input, "roots")));
    const interfaces = iface_cols.bind(std.meta.Child(@FieldType(Input, "interfaces")));
    const history = epoch_cols.bind(std.meta.Child(@FieldType(Input, "history")));
    var arena = std.heap.ArenaAllocator.init(if (@import("builtin").single_threaded) std.heap.page_allocator else std.heap.smp_allocator);

    defer arena.deinit();

    const scratch = arena.allocator();
    const now = compiler.input_snapshot.timestamp(std.Io.Timestamp.now(io, .real).nanoseconds);

    const input: Input = .{
        .packages = &packages,
        .history = &history,
        .write = request.write,
        .stamp_path = stamp_path,
        .roots = &roots,
        .interfaces = &interfaces,
        .generator = &resident.digest,
        .manifest = manifest_source,
        .partitions = request.partitions,
        .cache = request.cache,
        .cwd = if (request.write) try std.process.currentPathAlloc(io, scratch) else "",
        .now = &.{ .high = now.high, .low = now.low },
    };

    const CatalogStage = std.meta.Child(@typeInfo(@FieldType(StepInput, "catalog")).optional.child);
    const PlanStage = std.meta.Child(@typeInfo(@FieldType(StepInput, "plan")).optional.child);
    const ExternalReadField = @FieldType(PlanStage, "external_read");
    const ReadResult = if (comptime @typeInfo(ExternalReadField) == .pointer) std.meta.Child(ExternalReadField) else ExternalReadField;
    const Batch = std.meta.Elem(@FieldType(CatalogStage, "batches"));
    const stage1 = try workflow.executeIn(scratch, &.{ .input = &input, .catalog = null, .plan = null, .finalize = null }, io);

    if (stage1.phase == .Done) return try allocator.dupe(u8, stage1.text.?);

    const observed = stage1.observed.?;
    const root_reads = stage1.root_reads.?;
    const batches = try scratch.alloc(Batch, root_reads.len);

    for (root_reads, batches) |read_req, *batch| {
        batch.* = (try readRequestFiles(ReadResult, resident, request.write, scratch, io, read_req)).documents;
    }

    const stage2 = try workflow.executeIn(scratch, &.{ .input = &input, .catalog = &.{ .observed = observed, .batches = batches }, .plan = null, .finalize = null }, io);
    const ext_read = try readRequestFiles(ReadResult, resident, request.write, scratch, io, stage2.interface_read.?);

    const stage3 = try workflow.executeIn(scratch, &.{
        .input = &input,
        .catalog = null,
        .plan = &.{
            .observed = observed,
            .batches = batches,
            .catalog = stage2.catalog.?,
            .rows = stage2.interface_rows.?,
            .external_read = if (comptime @typeInfo(ExternalReadField) == .pointer) &ext_read else ext_read,
        },
        .finalize = null,
    }, io);

    const target: generation.Target = .{
        .io = io,
        .allocator = allocator,
        .resident = resident,
        .output = if (request.write) request.output else null,
        .cache_path = request.cache,
        .partitions = request.partitions,
    };

    const summary = switch (stage3.phase) {
        .Done => return try allocator.dupe(u8, stage3.text.?),
        .CompileFail => {
            _ = try prepareInputs(owned, resident, stage3.preparation.?);

            return @errorFromInt(stage3.failure.?);
        },
        .Restore => try generation.restore(target, resident.analysisAt(@intCast(stage3.cached.?)), project.entries.len),
        .Compile => blk: {
            const prepared = try prepareInputs(owned, resident, stage3.preparation.?);
            const emission = stage3.emission.?;
            const fp = emission.fingerprints;
            const width = @sizeOf(fingerprint.Digest);
            const digests = try owned.alloc(analysis.project.ModuleDigest, fp.digests.len);

            for (digests, fp.digests) |*slot, row| slot.* = .{ .path = row.path, .digest = row.digest[0..width].* };

            const reg = emission.registered;
            const bindings = try materializeInterfaces(owned, resident, reg);

            break :blk try generation.run(target, owned, project.entries, .{
                .modules = prepared.modules,
                .sources = prepared.sources,
                .interfaces = bindings[0..@intCast(reg.external)],
                .internal_modules = bindings[@intCast(reg.external)..],
                .packages = prepared.packages,
                .frame = fp.content[0..width].*,
                .shape = fp.shape[0..width].*,
                .rx_digests = digests,
                .fingerprint = fp.digest[0..width].*,
            });
        },
        else => unreachable,
    };

    if (observed.enabled or observed.snapshot != null) {
        _ = try workflow.executeIn(scratch, &.{
            .input = &input,
            .catalog = null,
            .plan = null,
            .finalize = &.{ .observed = observed, .batches = batches, .external = stage3.external.?, .digest = stage3.digest.? },
        }, io);
    }

    return summary;
}

const PreparedInputs = struct {
    sources: []const compiler.project.Source,
    modules: generation.PartitionedModules,
    packages: []const compiler.project.Package,
};

fn readRequestFiles(comptime ReadResult: type, resident: *Resident, write: bool, allocator: std.mem.Allocator, io: std.Io, input: anytype) !ReadResult {
    const directory = if (input.root) |root| try std.Io.Dir.cwd().openDir(io, root, .{}) else std.Io.Dir.cwd();

    defer if (input.root != null) directory.close(io);

    const Document = std.meta.Elem(@FieldType(ReadResult, "documents"));
    const Version = std.meta.Child(@typeInfo(@FieldType(std.meta.Child(Document), "version")).optional.child);
    const fields = try allocator.alloc(std.meta.Child(Document), input.files.len);
    const documents = try allocator.alloc(Document, input.files.len);
    const digests = try allocator.alloc(fingerprint.Digest, if (input.root != null) input.files.len else 0);
    const versions = try allocator.alloc(Version, if (write) input.files.len else 0);
    const files = &resident.files;
    var failure: ?u16 = null;

    for (input.files, fields, documents, 0..) |item, *field, *document, row| {
        const key = if (input.root != null) item.path else try std.fs.path.resolve(allocator, &.{item.path});

        const meta: ?Files.Metadata = if (item.inode != null and item.size != null and item.mtime_ns != null and item.ctime_ns != null)
            .{ .inode = item.inode.?, .size = item.size.?, .mtime = nanoseconds(item.mtime_ns.?), .ctime = nanoseconds(item.ctime_ns.?) }

        else
            null;

        const read = files.readObserved(io, directory, item.relative, key, item.retain, meta) catch |err| read: {
            if (!input.optional) return err;
            if (failure == null) failure = @intFromError(err);

            break :read null;
        };

        const source = if (read) |value| value.text else "";
        const path = if (read) |value| value.key else key;

        const digest: []const u8 = if (input.root != null) blk: {
            digests[row] = files.digest(key, source);

            break :blk &digests[row];
        } else &.{};

        const version: ?*const Version = if (write and read != null) blk: {
            const v = read.?.version;
            const ts = compiler.input_snapshot.timestamp;
            const m, const c, const r = .{ ts(v.metadata.mtime), ts(v.metadata.ctime), ts(v.read) };

            versions[row] = .{ .inode = v.metadata.inode, .size = v.metadata.size, .mtime_low = m.low, .ctime_low = c.low, .read_low = r.low, .mtime_high = m.high, .ctime_high = c.high, .read_high = r.high };

            break :blk &versions[row];
        } else null;

        field.* = .{ .path = path, .source = source, .digest = digest, .version = version };
        document.* = field;
    }

    return .{ .documents = documents, .failure = failure };
}

fn nanoseconds(time: anytype) i96 {
    return (@as(i96, @as(i32, @bitCast(time.high ^ (1 << 31)))) << 64) | time.low;
}

fn prepareInputs(owned: std.mem.Allocator, resident: *Resident, plan: anytype) !PreparedInputs {
    const catalog = plan.catalog;
    const templates = try owned.alloc(compiler.project.Resource, catalog.templates.len);
    const sources = try owned.alloc(compiler.project.Source, catalog.sources.len);

    for (templates, catalog.templates) |*slot, doc| slot.* = .{ .path = doc.path, .source = doc.source };
    for (sources, catalog.sources) |*slot, doc| slot.* = .{ .path = doc.path, .source = doc.source, .templates = templates };

    for (plan.template_rows) |row| {
        const source = &sources[@intCast(row)];
        var reporter: zx.Reporter = .{};

        source.* = compiler.project.resources.expand(owned, source.*, .{ .entry = "" }, &reporter) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;

            std.debug.print("{s}: {s}\n", .{ source.path, reporter.diagnostic.?.message });

            return error.InvalidTemplateResource;
        };
    }

    const packages = try owned.alloc(compiler.project.Package, catalog.packages.len);

    for (catalog.packages, packages) |row, *slot| {
        slot.* = .{ .specifier = try resident.retainText(owned, row.specifier), .entry = try resident.retainText(owned, row.entry) };
    }

    const input = try owned.alloc(@import("rx").TextSource, catalog.modules.len);

    for (input, catalog.modules) |*slot, doc| slot.* = .{ .path = doc.path, .source = doc.source, .packages = packages };

    const digest = plan.package_digest[0..@sizeOf(fingerprint.Digest)].*;

    return .{ .sources = sources, .modules = try resident.modules.prepare(owned, input, digest), .packages = packages };
}

fn materializeInterfaces(owned: std.mem.Allocator, resident: *Resident, typed: anytype) ![]const compiler.project.NativeInterface {
    const bindings = try owned.alloc(compiler.project.NativeInterface, typed.bindings.len);

    for (bindings, typed.bindings, 0..) |*slot, binding, row| {
        slot.* = .{
            .specifier = if (row < typed.external) try resident.retainText(owned, binding.name) else try owned.dupe(u8, binding.name),
            .path = try resident.retainText(owned, binding.path),
            .source = binding.source,
            .namespace = if (binding.resolve_members) &.{compiler.native_lookup.marker} else &.{},
            .module = try resident.retainText(owned, binding.module),
        };
    }

    return bindings;
}
