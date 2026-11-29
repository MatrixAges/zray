const Digest = @import("../../history.zig").Digest;
const Source = @import("frontend").project.Source;
const bytes = @import("zx").bytes;

pub fn sameInput(latest: anytype, frame: *const [32]u8, shape: *const [32]u8, digests: []const Digest, sources: []const Source) bool {
    return bytes.equal(&latest.snapshot.frame, frame) and
        bytes.equal(&latest.snapshot.shape, shape) and
        samePaths(latest.rx_digests, digests) and
        sameSources(latest.snapshot.sources, sources);
}

fn samePaths(previous: []const Digest, current: []const Digest) bool {
    if (previous.len != current.len) return false;

    for (previous, current) |*before, *after| {
        if (!bytes.equal(before.path, after.path)) return false;
    }

    return true;
}

fn sameSources(previous: []const Source, current: []const Source) bool {
    if (previous.len != current.len) return false;

    for (previous, current) |*before, *after| {
        if (!bytes.equal(before.path, after.path) or !bytes.equal(before.source, after.source)) return false;
    }

    return true;
}

pub fn exact(epochs: anytype, fingerprint: *const [32]u8) usize {
    var count = epochs.len;

    while (count != 0 and !bytes.equal(&epochs[count - 1].fingerprint, fingerprint)) count -= 1;

    return count;
}
