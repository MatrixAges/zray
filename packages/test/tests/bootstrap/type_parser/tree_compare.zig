const std = @import("std");

pub fn validate(source: []const u8, actual: anytype, index: u64) !void {
    try std.testing.expect(index < actual.tree.nodes.len);

    const node = actual.tree.nodes[index];

    switch (node.kind) {
        .Named => try validSpan(source, node.name),
        .Optional, .List, .Group => {
            try std.testing.expect(node.child < index);
            try validate(source, actual, node.child);
        },
        .Application => {
            try validSpan(source, node.name);
            try std.testing.expect(node.child < index);
            try validate(source, actual, node.child);
        },
        .Tuple => {
            try std.testing.expect(node.head + node.count <= actual.tree.extra_data.len);

            for (0..@as(usize, @intCast(node.count))) |offset| {
                const target: u64 = actual.tree.extra_data[@as(usize, @intCast(node.head)) + offset];

                try std.testing.expect(target < index);
                try validate(source, actual, target);
            }
        },
        .Object => {
            try std.testing.expect(node.head + node.count <= actual.tree.extra_data.len);

            for (0..@as(usize, @intCast(node.count))) |offset| {
                const row: usize = @intCast(actual.tree.extra_data[@as(usize, @intCast(node.head)) + offset]);

                try std.testing.expect(row < actual.tree.fields.len);

                const edge = actual.tree.fields[row];

                try std.testing.expect(edge.value < index);
                try validSpan(source, edge.name);
                try validate(source, actual, edge.value);
            }
        },
        .Selection => {
            try validSpan(source, node.name);
            try std.testing.expect(node.child < index);
            try validate(source, actual, node.child);
            try std.testing.expect(node.head + node.count <= actual.tree.extra_data.len);

            for (0..@as(usize, @intCast(node.count))) |offset| {
                const target: u64 = actual.tree.extra_data[@as(usize, @intCast(node.head)) + offset];

                try std.testing.expect(target < actual.tree.nodes.len);
                try validSpan(source, actual.tree.nodes[@intCast(target)].name);
            }
        },
        .Intersection => {
            try validSpan(source, node.name);
            try std.testing.expect(node.child < index);
            try std.testing.expect(node.head < index);
            try validate(source, actual, node.child);
            try validate(source, actual, node.head);
        },
    }
}

fn validSpan(source: []const u8, span: anytype) !void {
    try std.testing.expect(span.start <= span.end);
    try std.testing.expect(span.end <= source.len);
}
