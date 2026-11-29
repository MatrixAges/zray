const Export = @import("../../library/root.zig").Export;
const Plan = @import("library.zig").PublicationPlan;

pub fn collect(exports: []const Export, target: anytype, regular: []u8) Plan {
    var roots: usize = 0;
    var members: usize = 0;

    for (exports, target.ends) |*exported, *end| {
        if (exported.function) |id| {
            target.roots[roots] = id;
            roots += 1;
        }

        for (exported.members) |*member| {
            if (member.intrinsic != null) continue;

            const id = member.id.?;

            target.roots[roots] = id;
            target.member_ids[members] = id;
            target.members[members] = .{ .name = member.name, .function = id };

            regular[@backingInt(id)] = 1;

            roots += 1;
            members += 1;
        }

        end.* = members;
    }

    return .{
        .roots = target.roots[0..roots],
        .member_ids = target.member_ids[0..members],
        .members = target.members[0..members],
        .ends = target.ends,
        .regular = regular,
    };
}
