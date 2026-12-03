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
            var head = node.head;
            var remaining = node.count;

            while (remaining > 0) {
                remaining -= 1;

                try std.testing.expect(head > 0 and head <= actual.tree.items.len);

                const edge = actual.tree.items[head - 1];

                try std.testing.expect(edge.previous < head);
                try std.testing.expect(edge.value < index);
                try validate(source, actual, edge.value);

                head = edge.previous;
            }

            try std.testing.expectEqual(@as(u64, 0), head);
        },
        .Object => {
            var head = node.head;
            var remaining = node.count;

            while (remaining > 0) {
                remaining -= 1;

                try std.testing.expect(head > 0 and head <= actual.tree.fields.len);

                const edge = actual.tree.fields[head - 1];

                try std.testing.expect(edge.previous < head);
                try std.testing.expect(edge.value < index);
                try validSpan(source, edge.name);
                try validate(source, actual, edge.value);

                head = edge.previous;
            }

            try std.testing.expectEqual(@as(u64, 0), head);
        },
        .Selection => {
            try validSpan(source, node.name);
            try std.testing.expect(node.child < index);
            try validate(source, actual, node.child);

            var head = node.head;
            var remaining = node.count;

            while (remaining > 0) {
                remaining -= 1;

                try std.testing.expect(head > 0 and head <= actual.tree.items.len);

                const edge = actual.tree.items[head - 1];

                try std.testing.expect(edge.previous < head);
                try std.testing.expect(edge.value < actual.tree.nodes.len);
                try validSpan(source, actual.tree.nodes[edge.value].name);

                head = edge.previous;
            }

            try std.testing.expectEqual(@as(u64, 0), head);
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
