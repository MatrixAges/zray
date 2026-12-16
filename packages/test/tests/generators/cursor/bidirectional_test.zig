const cursor = @import("cursor_test.zig");
const runGeneratedRunner = cursor.runGeneratedRunner;
const reject = cursor.reject;

const main =
    \\export type Input = u64
    \\
    \\export type Output = u64
    \\
    \\export default function (in: Input): Output {
    \\
;

test "cursor preserves a record result after exhaustion" {
    try runGeneratedRunner(main ++
        \\    const c = stats(in)
        \\
        \\    const [c1, a] = c.next()
        \\    const [c2, b] = c1.next()
        \\    const [c3, d] = c2.next()
        \\    const [c4, again] = c3.next()
        \\
        \\    const first = match a {
        \\        Yielded(v) => v,
        \\        Done(r) => 0
        \\    }
        \\
        \\    const second = match b {
        \\        Cursor.Yielded(v) => v,
        \\        Cursor.Done(r) => 0
        \\    }
        \\
        \\    const result = match d {
        \\        Yielded(v) => 0,
        \\        Done(r) => r.count * 100 + r.sum
        \\    }
        \\
        \\    const repeated = match again {
        \\        Cursor.Yielded(v) => 0,
        \\        Cursor.Done(r) => r.count * 100 + r.sum
        \\    }
        \\
        \\    if (result != repeated) {
        \\        return 0
        \\    }
        \\
        \\    return first * 10000 + second * 1000 + result
        \\}
        \\
        \\function stats(n: u64): Cursor<u64, { count: u64, sum: u64 }> {
        \\    yield n
        \\
        \\    yield n + 1
        \\
        \\    return { count: 2, sum: n + n + 1 }
        \\}
    ,
        \\test "zero allocations" {
        \\    try check(3, 34207);
        \\    try check(6, 67213);
        \\}
    );
}

test "cursor distinguishes scalar completion from unit Done" {
    try runGeneratedRunner(main ++
        \\    const c = count(in)
        \\
        \\    const [c1, a] = c.next()
        \\    const [c2, b] = c1.next()
        \\    const [c3, d] = c2.next()
        \\
        \\    const first = match a {
        \\        Yielded(v) => v,
        \\        Done(r) => 0
        \\    }
        \\
        \\    const second = match b {
        \\        Yielded(v) => v,
        \\        Done(r) => 0
        \\    }
        \\
        \\    const total = match d {
        \\        Yielded(v) => 0,
        \\        Done(r) => r
        \\    }
        \\
        \\    const unit = once(in)
        \\
        \\    const [u1, item] = unit.next()
        \\    const [u2, end] = u1.next()
        \\
        \\    const value = match item {
        \\        Yielded(v) => v,
        \\        Done => 0
        \\    }
        \\
        \\    return match end {
        \\        Yielded(v) => 0,
        \\        Done => first * 1000 + second * 100 + total * 10 + value
        \\    }
        \\}
        \\
        \\function count(n: u64): Cursor<u64, u64> {
        \\    yield n
        \\
        \\    yield n + 1
        \\
        \\    return n + n + 1
        \\}
        \\
        \\function once(n: u64): Cursor<u64, void> {
        \\    yield n
        \\}
    ,
        \\test "zero allocations" {
        \\    try check(3, 3473);
        \\}
    );
}

test "start yields the first request and next injects each reply" {
    try runGeneratedRunner(main ++
        \\    const c = ask(in)
        \\
        \\    const [c0, a] = c.start()
        \\    const [c1, b] = c0.next(in)
        \\    const [c2, d] = c1.next(37)
        \\
        \\    const first = match a {
        \\        Yielded(v) => v,
        \\        Done(r) => 0
        \\    }
        \\
        \\    const second = match b {
        \\        Yielded(v) => v,
        \\        Done(r) => 0
        \\    }
        \\
        \\    if (first != 10 || second != in + 5) {
        \\        return 0
        \\    }
        \\
        \\    return match d {
        \\        Cursor.Yielded(v) => 0,
        \\        Cursor.Done(r) => r
        \\    }
        \\}
        \\
        \\function ask(n: u64): Cursor<u64, u64, u64> {
        \\    if (n == 0) {
        \\        return 0
        \\    }
        \\
        \\    const a = yield 10
        \\    const b = yield (a + 5)
        \\
        \\    return a * 100 + b
        \\}
    ,
        \\test "zero allocations" {
        \\    try check(7, 737);
        \\    try check(19, 1937);
        \\}
    );
}

test "immediate completion ignores later replies" {
    try runGeneratedRunner(main ++
        \\    const c = finish(in)
        \\
        \\    const [c0, a] = c.start()
        \\    const [c1, b] = c0.next(99)
        \\
        \\    const first = match a {
        \\        Yielded(v) => 0,
        \\        Done(r) => r
        \\    }
        \\
        \\    return match b {
        \\        Yielded(v) => 0,
        \\        Done(r) => r == first ? r : 0
        \\    }
        \\}
        \\
        \\function finish(n: u64): Cursor<u64, u64, u64> {
        \\    return n + 1
        \\}
    ,
        \\test "zero allocations" {
        \\    try check(8, 9);
        \\}
    );
}

test "null is a reply distinct from starting an optional cursor" {
    try runGeneratedRunner(main ++
        \\    const c = optional(in)
        \\
        \\    const [c0, a] = c.start()
        \\    const [c1, b] = c0.next(null)
        \\    const [c2, d] = c1.next(42)
        \\
        \\    const first = match a {
        \\        Yielded(v) => v,
        \\        Done(r) => 0
        \\    }
        \\
        \\    const second = match b {
        \\        Yielded(v) => v,
        \\        Done(r) => 0
        \\    }
        \\
        \\    return match d {
        \\        Yielded(v) => 0,
        \\        Done(r) => first * 1000 + second * 100 + r
        \\    }
        \\}
        \\
        \\function optional(n: u64): Cursor<u64, u64, u64?> {
        \\    const a = yield n
        \\    const b = yield (a ?? 7)
        \\
        \\    return b ?? 0
        \\}
    ,
        \\test "zero allocations" {
        \\    try check(3, 3742);
        \\}
    );
}

// Feed consecutive replies and encode each request and the terminal value in base 100.
const trace = main ++
    \\    const c = sequence(in)
    \\
    \\    const [c0, first] = c.start()
    \\
    \\    const initial = {
    \\        cursor: c0,
    \\        step: first,
    \\        reply: in,
    \\        digits: 0,
    \\        done: false
    \\    }
    \\
    \\    const result = loop(initial, {
    \\        while: s => !s.done && s.reply < 20,
    \\        next: s => {
    \\            const value = match s.step {
    \\                Yielded(v) => v,
    \\                Done(r) => r
    \\            }
    \\            const finished = match s.step {
    \\                Yielded(v) => false,
    \\                Done(r) => true
    \\            }
    \\
    \\            s.digits = s.digits * 100 + value
    \\
    \\            if (finished) {
    \\                s.done = true
    \\            } else {
    \\                const [next_cursor, next_step] = s.cursor.next(s.reply)
    \\
    \\                s.cursor = next_cursor
    \\                s.step = next_step
    \\                s.reply += 1
    \\            }
    \\        }
    \\    })
    \\
    \\    return result.done ? result.digits : 0
    \\}
    \\
    \\function sequence(n: u64): Cursor<u64, u64, u64> {
    \\
;

test "yield operands resume left to right and nested yield forwards the reply" {
    try runGeneratedRunner(trace ++
        \\    const total = (yield 1) + (yield 2)
        \\    const v = yield (yield 1)
        \\
        \\    return total + v + n
        \\}
    ,
        \\test "zero allocations" {
        \\    try check(3, 1_02_01_05_16);
        \\    try check(7, 1_02_01_09_32);
        \\}
    );
}

test "yield in a condition, discarded reply and return expression" {
    try runGeneratedRunner(trace ++
        \\    if ((yield 1) == 1) {
        \\        yield 9
        \\
        \\        return yield 1
        \\    }
        \\
        \\    return n + 5
        \\}
    ,
        \\test "zero allocations" {
        \\    try check(1, 1_09_01_03);
        \\    try check(2, 1_07);
        \\}
    );
}

test "branch and switch preserve live locals and nested loop state" {
    try runGeneratedRunner(trace ++
        \\    const offset = n + 1
        \\    const pair = { left: n, right: offset }
        \\    const label = n == 2 ? "two" : "other"
        \\
        \\    if (n == 2) {
        \\        yield pair.left
        \\    } else {
        \\        yield pair.right
        \\    }
        \\
        \\    loop({ i: 0, sum: 0 }, {
        \\        while: outer => outer.i < 2,
        \\        next: outer => {
        \\            switch (outer.i) {
        \\                case 0:
        \\                    yield offset
        \\                default:
        \\                    yield outer.sum + pair.right
        \\            }
        \\
        \\            loop({ j: 0, x: outer.i + pair.left }, {
        \\                while: s => s.j < 2,
        \\                next: s => {
        \\                    s.x = yield s.x
        \\                    s.j += 1
        \\                }
        \\            })
        \\
        \\            outer.sum += offset + outer.i
        \\            outer.i += 1
        \\        }
        \\    })
        \\
        \\    return label.length + pair.left + offset
        \\}
    ,
        \\test "zero allocations" {
        \\    for ([_]u64{ 2, 4 }) |n| {
        \\        const offset = n + 1;
        \\        var digits = if (n == 2) n else offset;
        \\        var reply = n + 1;
        \\        var sum: u64 = 0;
        \\
        \\        for (0..2) |i| {
        \\            digits = digits * 100 + sum + offset;
        \\            reply += 1;
        \\
        \\            var x = i + n;
        \\            for (0..2) |_| {
        \\                digits = digits * 100 + x;
        \\                x = reply;
        \\                reply += 1;
        \\            }
        \\
        \\            sum += offset + i;
        \\        }
        \\
        \\        const len: u64 = if (n == 2) 3 else 5;
        \\        try check(n, digits * 100 + len + n + offset);
        \\    }
        \\}
    );
}

const lookup =
    \\export type Input = { items: u64[], index: u64, reply: u64 }
    \\
    \\export type Output = u64
    \\
    \\export default function (in: Input): Output {
    \\    const c = lookup(in.items, in.index)
    \\
    \\    const [c0, first] = c.start()
    \\    const [c1, last] = c0.next(in.reply)
    \\
    \\    const request = match first {
    \\        Yielded(v) => v,
    \\        Done(r) => 0
    \\    }
    \\
    \\    return match last {
    \\        Yielded(v) => 0,
    \\        Done(r) => request * 100 + r
    \\    }
    \\}
    \\
    \\function lookup(items: u64[], index: u64): Cursor<u64, u64, u64> {
    \\
;

const check_lookup =
    \\fn checkLookup(index: u64, reply: u64, expected: ?u64) !void {
    \\    const items = [_]u64{ 11, 23 };
    \\    var meter = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = 0 });
    \\    const actual = gen.executeIn(meter.allocator(), .{
    \\        .items = &items,
    \\        .index = index,
    \\        .reply = reply,
    \\    });
    \\
    \\    try expect(meter.allocations == 0);
    \\    try expect(!meter.has_induced_failure);
    \\
    \\    if (expected) |value| {
    \\        try std.testing.expectEqual(value, try actual);
    \\    } else {
    \\        try std.testing.expectError(error.IndexOutOfBounds, actual);
    \\    }
    \\}
    \\
    \\
;

test "cursor catches a failed lookup after resuming" {
    try runGeneratedRunner(lookup ++
        \\    const idx = yield items[index]
        \\
        \\    const [err, picked] = try items[idx]
        \\
        \\    if (err != null) {
        \\        return err == error.IndexOutOfBounds ? 99 : 0
        \\    }
        \\
        \\    return picked ?? 0
        \\}
    , check_lookup ++
        \\test "caught bounds error" {
        \\    try checkLookup(0, 1, 1123);
        \\    try checkLookup(1, 2, 2399);
        \\}
    );
}

test "cursor propagates bounds errors from start and next to executeIn" {
    try runGeneratedRunner(lookup ++
        \\    const idx = yield items[index]
        \\
        \\    return items[idx]
        \\}
    , check_lookup ++
        \\test "uncaught bounds errors" {
        \\    try checkLookup(1, 0, 2311);
        \\    try checkLookup(2, 0, null);
        \\    try checkLookup(0, 2, null);
        \\}
    );
}

test "pure mock interpreter drives syncConfig and stops on unexpected replies" {
    try runGeneratedRunner(
        \\export enum Cmd {
        \\    Read(u64),
        \\    Write({ key: u64, val: u64 })
        \\}
        \\
        \\export enum Reply {
        \\    Data(u64),
        \\    Ok(bool)
        \\}
        \\
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const c = syncConfig(7)
        \\
        \\    const [c0, first] = c.start()
        \\
        \\    const initial = {
        \\        cursor: c0,
        \\        step: first,
        \\        calls: 0,
        \\        done: false,
        \\        ok: false
        \\    }
        \\
        \\    const result = loop(initial, {
        \\        while: s => !s.done && s.calls < 3,
        \\        next: s => {
        \\            const answer: bool? = match s.step {
        \\                Yielded(cmd) => null,
        \\                Done(ok) => ok
        \\            }
        \\
        \\            if (answer != null) {
        \\                s.done = true
        \\                s.ok = answer ?? false
        \\            } else {
        \\                const reply = match s.step {
        \\                    Yielded(cmd) => mock(cmd, in),
        \\                    Done(ok) => Reply.Ok(false)
        \\                }
        \\                const [next_cursor, next_step] = s.cursor.next(reply)
        \\
        \\                s.cursor = next_cursor
        \\                s.step = next_step
        \\                s.calls += 1
        \\            }
        \\        }
        \\    })
        \\
        \\    if (!result.done) {
        \\        return 0
        \\    }
        \\
        \\    return result.calls * 10 + (result.ok ? 1 : 0)
        \\}
        \\
        \\function syncConfig(key: u64): Cursor<Cmd, bool, Reply> {
        \\    const read = yield Cmd.Read(key)
        \\
        \\    const data: u64? = match read {
        \\        Reply.Data(v) => v,
        \\        Reply.Ok(ok) => null
        \\    }
        \\
        \\    if (data == null) {
        \\        return false
        \\    }
        \\
        \\    const write = yield Cmd.Write({ key: key + 1, val: data ?? 0 })
        \\
        \\    return match write {
        \\        Reply.Ok(ok) => ok,
        \\        Reply.Data(v) => false
        \\    }
        \\}
        \\
        \\function mock(cmd: Cmd, mode: u64): Reply {
        \\    return match cmd {
        \\        Cmd.Read(key) => mode == 1 ? Reply.Ok(true) : Reply.Data(key + 35),
        \\        Cmd.Write(pair) => Reply.Ok(validWrite(pair.key, pair.val, mode))
        \\    }
        \\}
        \\
        \\function validWrite(key: u64, val: u64, mode: u64): bool {
        \\    if (key != 8 || val != 42) {
        \\        return false
        \\    }
        \\
        \\    return mode == 0
        \\}
    ,
        \\test "zero allocations" {
        \\    try check(0, 21);
        \\    try check(1, 10);
        \\    try check(2, 20);
        \\}
    );
}

const create = main ++
    \\    const c = ask(in)
    \\
;

const started = create ++ "\n" ++
    \\    const [c0, first] = c.start()
    \\
;

const finish_consumer = "\n\n" ++
    \\    return in
    \\}
++ "\n\n";

const ask = finish_consumer ++
    \\function ask(n: u64): Cursor<u64, u64, u64> {
    \\    return yield n
    \\}
;

test "bidirectional cursor requires one start and one argument per next" {
    try reject(create ++ "\n" ++
        \\    const [c1, step] = c.next(1)
    ++ ask, &.{.type_mismatch});

    try reject(started ++
        \\    const [c1, step] = c0.start()
    ++ ask, &.{.type_mismatch});

    try reject(started ++
        \\    const [c1, step] = c0.next()
    ++ ask, &.{.type_mismatch});
}

test "both fresh and started cursors have a single owner" {
    try reject(create ++
        \\    const duplicate = copy(c)
    ++ ask, &.{.ownership});

    try reject(started ++
        \\    const [c1, again] = c.start()
    ++ ask, &.{.ownership});

    try reject(started ++ "\n" ++
        \\    const duplicate = copy(c0)
    ++ ask, &.{.ownership});

    try reject(started ++
        \\    const [c1, a] = c0.next(1)
        \\    const [c2, b] = c0.next(2)
    ++ ask, &.{.ownership});
}

const pull = create ++ "\n" ++
    \\    const [c1, step] = c.next()
++ finish_consumer;

test "cursor result and reply contracts are independent" {
    try reject(pull ++
        \\function ask(n: u64): Cursor<u64, u64> {
        \\    const x = yield 1
        \\
        \\    return n
        \\}
    , &.{.contract});

    try reject(pull ++
        \\function ask(n: u64): Cursor<u64, u64> {
        \\    yield n
        \\}
    , &.{.return_path});

    try reject(pull ++
        \\function ask(n: u64): Cursor<u64, u64> {
        \\    yield n
        \\
        \\    return
        \\}
    , &.{.return_path});

    try reject(pull ++
        \\function ask(n: u64): Cursor<u64, void> {
        \\    yield n
        \\
        \\    return 1
        \\}
    , &.{.return_path});
}

test "cursor cannot suspend in a callback or conditional operand" {
    try reject(
        \\export type Input = u64[]
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const c = ask(in)
        \\
        \\    const [c0, first] = c.start()
        \\
        \\    return in.length
        \\}
        \\
        \\function ask(items: u64[]): Cursor<u64, u64, u64> {
        \\    const values = items.map(v => {
        \\        const reply = yield v
        \\
        \\        return reply
        \\    })
        \\
        \\    return values.length
        \\}
    , &.{.unsupported});

    try reject(started ++ "\n" ++
        \\    return in
        \\}
        \\
        \\function ask(n: u64): Cursor<u64, u64, u64> {
        \\    const value = match n {
        \\        0 => yield 1,
        \\        _ => 2
        \\    }
        \\
        \\    return value
        \\}
    , &.{.unsupported});

    try reject(started ++ "\n" ++
        \\    return in
        \\}
        \\
        \\function ask(n: u64): Cursor<u64, u64, u64> {
        \\    const accepted = n > 0 && (yield 1) == 1
        \\
        \\    return accepted ? 1 : 0
        \\}
    , &.{.unsupported});
}
