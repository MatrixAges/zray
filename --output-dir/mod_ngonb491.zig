const std = @import("std");
const zx_abi = @import("zxc_abi");

pub noinline fn callValue(allocator: ((std).mem).Allocator, in: (zx_abi).typ_5f4wz0ap) error{ IndexOutOfBounds, OutOfMemory, Overflow, }!(zx_abi).val_cta3ixly {
    @setRuntimeSafety(true);

    const value_1: (zx_abi).val_ux8gia6d = ((zx_abi).val_ux8gia6d).fromSlice(@as([]const u64, (comptime (&[_]u64{}))), 0);

    const value_8: (zx_abi).val_ux8gia6d = block_47: {
        const value_6: (zx_abi).val_ux8gia6d = value_1;
        const value_7: (zx_abi).typ_5f4wz0ap = in;

        break :block_47 block_46: {
            const operand_30 = value_6;
            var state_29: (zx_abi).val_ux8gia6d = operand_30;
            var state_changed_32 = false;

            while (block_33: {
                const value_3: (zx_abi).typ_5f4wz0ap = value_7;

                break :block_33 (@as(u64, ((state_29).view()).len) < (value_3).n);
            }) {
                const operand_41 = block_40: {
                    const value_5: (zx_abi).val_ux8gia6d = (block_39: {
                        const operand_34 = state_29;
                        const operand_35 = @as(u64, 0);
                        const operand_36 = (try ((std).math).add(usize, ((operand_34).view()).len, 1));

                        break :block_39 @as((zx_abi).val_g0ynukga, .{ block_38: {
                            const operand_37 = (try ((zx_abi).zx).reserveExclusive(u64, allocator, operand_34, operand_36, true, 0));
                            (((operand_37).ptr)[0..operand_36])[((operand_34).view()).len] = operand_35;

                            break :block_38 operand_37;
                        }, {}, });
                    }).@"0";

                    break :block_40 value_5;
                };

                const operand_42 = (operand_41).ptr;
                const operand_43 = (operand_41).len;
                const operand_44 = (operand_41).cap;

                (state_29).ptr = operand_42;
                (state_29).len = operand_43;
                (state_29).cap = operand_44;
                state_changed_32 = true;
            }

            break :block_46 (if (state_changed_32) state_29 else operand_30);
        };
    };

    return block_28: {
        const value_17: (zx_abi).val_s4e8fqt0 = @as((zx_abi).val_s4e8fqt0, (zx_abi).val_s4e8fqt0{ .row = @as(u64, 0), .first = value_8, .next = value_8, });
        const value_18: (zx_abi).typ_5f4wz0ap = in;

        break :block_28 block_27: {
            const value_16: (zx_abi).val_s4e8fqt0 = block_26: {
                const operand_3 = value_17;
                var state_2: (zx_abi).val_s4e8fqt0 = operand_3;
                var state_changed_5 = false;

                while (block_6: {
                    const value_10: (zx_abi).typ_5f4wz0ap = value_18;

                    break :block_6 ((state_2).row < (value_10).n);
                }) {
                    _ = block_24: {
                        const index_23 = block_22: {
                            const operand_16 = (state_2).next;
                            const operand_17 = (state_2).row;

                            if ((operand_17 >= ((operand_16).view()).len)) {
                                @branchHint(.cold);

                                return error.IndexOutOfBounds;
                            }

                            const operand_18 = (@as(u64, 100) + (state_2).row);

                            const operand_21 = (if (((operand_16).cap != 0)) @constCast((operand_16).view()) else block_20: {
                                const operand_19 = (try ((zx_abi).zx).allocate(u64, allocator, (operand_16).view(), ((operand_16).view()).len, true, 0));

                                break :block_20 operand_19;
                            });

                            (operand_21)[@intCast(operand_17)] = operand_18;

                            break :block_22 (zx_abi).val_ux8gia6d{ .ptr = (operand_21).ptr, .len = (operand_21).len, .cap = (if (((operand_21).ptr == (operand_16).ptr)) (operand_16).cap else (operand_21).len), };
                        };

                        (state_2).next = index_23;

                        const index_15 = block_14: {
                            const operand_8 = (state_2).first;
                            const operand_9 = (state_2).row;

                            if ((operand_9 >= ((operand_8).view()).len)) {
                                @branchHint(.cold);

                                return error.IndexOutOfBounds;
                            }

                            const operand_10 = (@as(u64, 200) + (state_2).row);

                            const operand_13 = (if (((operand_8).cap != 0)) @constCast((operand_8).view()) else block_12: {
                                const operand_11 = (try ((zx_abi).zx).allocate(u64, allocator, (operand_8).view(), ((operand_8).view()).len, true, 0));

                                break :block_12 operand_11;
                            });

                            (operand_13)[@intCast(operand_9)] = operand_10;

                            break :block_14 (zx_abi).val_ux8gia6d{ .ptr = (operand_13).ptr, .len = (operand_13).len, .cap = (if (((operand_13).ptr == (operand_8).ptr)) (operand_8).cap else (operand_13).len), };
                        };

                        (state_2).first = index_15;
                        const value_14: u64 = (state_2).row;
                        const index_7 = (value_14 + @as(u64, 1));

                        (state_2).row = index_7;

                        break :block_24 state_2;
                    };

                    state_changed_5 = true;
                }

                break :block_26 (if (state_changed_5) state_2 else operand_3);
            };

            break :block_27 @as((zx_abi).val_cta3ixly, (zx_abi).val_cta3ixly{ .first = (value_16).first, .next = (value_16).next, });
        };
    };
}

