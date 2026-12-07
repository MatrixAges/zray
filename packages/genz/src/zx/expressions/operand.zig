const zx = @import("zx");
const Lower = @import("../lower.zig");
const node = @import("../../node.zig");
const evaluation = @import("evaluate.zig");

pub fn lower(self: *Lower, request: anytype) Lower.Error!node.ExpressionId {
    const id: zx.ir.ExprId = @fromBackingInt(request.id);

    if (request.discard orelse false) return @import("../iteration.zig").discard(self, id);
    if (request.tuple orelse false) return evaluation.tuple(self, id);
    if (request.object orelse false) return evaluation.objectValue(self, id);
    if (request.forced_capture orelse false) return evaluation.capture(self, id);
    if (request.checked_regular orelse false) return self.regularWithCache(id, .{ .checked = true, .value = null });

    if (request.thread_return orelse false) {
        const previous = self.thread_return;

        self.thread_return = true;
        defer self.thread_return = previous;

        return evaluation.value(self, id);
    }

    const previous_pointer = self.allow_borrowed_pointer;
    const allow_pointer = @hasField(zx.facade.DerefOne(@TypeOf(request)), "allow_pointer") and (request.allow_pointer orelse false);

    self.allow_borrowed_pointer = allow_pointer;
    defer self.allow_borrowed_pointer = previous_pointer;

    if (request.layout) return evaluation.value(self, id);
    if (request.boundary) |boundary| return captured(self, id, boundary, .{});
    if (@hasField(zx.facade.DerefOne(@TypeOf(request)), "probe")) if (request.probe) |probe| return self.exprWithCache(id, .{ .checked = probe.checked, .value = probe.value });

    return self.expr(id);
}

pub fn captured(self: *Lower, id: zx.ir.ExprId, boundary: anytype, probe: @import("../expression_map.zig").Probe) Lower.Error!node.ExpressionId {
    const prior = self.capture;

    self.capture = .{
        .name = boundary.name,
        .label = boundary.label,
        .failure = @fromBackingInt(boundary.failure),
    };

    defer self.capture = prior;

    return self.exprWithCache(id, probe);
}
