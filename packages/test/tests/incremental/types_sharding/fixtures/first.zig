const zxc_signatures = @import("zxc_signatures");
const Node = @import("zxc_abi").Node;

export fn first(weight: u32) u32 {
    const node: Node = .{ .next = null, .weight = weight };
    const call: *const (zxc_signatures).used.call = &read;

    return call(node);
}

fn read(node: Node) u32 {
    return node.weight + 1;
}
