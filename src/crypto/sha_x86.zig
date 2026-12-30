const std = @import("std");
const round_constants = @import("sha256.zig").round_constants;

const block_bytes = 64;

const sha1_byte_order: [16]u8 align(16) = .{ 15, 14, 13, 12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1, 0 };
const sha256_byte_order: [16]u8 align(16) = .{
    3, 2, 1, 0, 7, 6, 5, 4, 11, 10, 9, 8, 15, 14, 13, 12,
};

pub fn sha1_rounds(state: *[5]u32, bytes: []const u8) void {
    std.debug.assert(bytes.len != 0 and bytes.len % block_bytes == 0);
    var source = bytes.ptr;
    var blocks_left = bytes.len / block_bytes;
    asm volatile (sha1_text
        : [source] "+r" (source),
          [blocks] "+r" (blocks_left),
        : [state] "r" (state),
          [order] "r" (&sha1_byte_order),
        : clobbers);
}

pub fn sha256_rounds(state: *[8]u32, bytes: []const u8) void {
    std.debug.assert(bytes.len != 0 and bytes.len % block_bytes == 0);
    var source = bytes.ptr;
    var blocks_left = bytes.len / block_bytes;
    asm volatile (sha256_text
        : [source] "+r" (source),
          [blocks] "+r" (blocks_left),
        : [state] "r" (state),
          [order] "r" (&sha256_byte_order),
          [constants] "r" (&round_constants),
        : clobbers);
}

const clobbers: std.builtin.assembly.Clobbers = .{
    .memory = true,
    .cc = true,
    .xmm0 = true,
    .xmm1 = true,
    .xmm2 = true,
    .xmm3 = true,
    .xmm4 = true,
    .xmm5 = true,
    .xmm6 = true,
    .xmm7 = true,
    .xmm8 = true,
    .xmm9 = true,
    .xmm10 = true,
};

const next_block =
    \\addq $64, %[source]
    \\decq %[blocks]
    \\jnz 1b
    \\
;

const sha1_text = text: {
    @setEvalBranchQuota(1_000_000);
    var text: []const u8 =
        \\movdqu (%[state]), %%xmm0
        \\movd 16(%[state]), %%xmm1
        \\pshufd $0x1b, %%xmm0, %%xmm0
        \\pslldq $12, %%xmm1
        \\movdqa (%[order]), %%xmm7
        \\1:
        \\movdqa %%xmm0, %%xmm8
        \\movdqa %%xmm1, %%xmm9
        \\
    ;
    for (0..20) |group| text = text ++ sha1_four_rounds(group);
    text = text ++
        \\sha1nexte %%xmm9, %%xmm1
        \\paddd %%xmm8, %%xmm0
        \\
    ;
    text = text ++ next_block;
    break :text text ++
        \\pshufd $0x1b, %%xmm0, %%xmm0
        \\psrldq $12, %%xmm1
        \\movdqu %%xmm0, (%[state])
        \\movd %%xmm1, 16(%[state])
    ;
};

fn sha1_four_rounds(comptime group: usize) []const u8 {
    const words = message_registers(group);
    const current = 1 + group % 2;
    const following = 1 + (group + 1) % 2;
    comptime var text: []const u8 = if (group < 4) load_words(group) else "";
    text = text ++ std.fmt.comptimePrint("{s} %%xmm{d}, %%xmm{d}\n", .{
        if (group == 0) "paddd" else "sha1nexte", words[0], current,
    });
    text = text ++ std.fmt.comptimePrint("movdqa %%xmm0, %%xmm{d}\n", .{following});
    if (group >= 3 and group < 19)
        text = text ++ sha1_schedule("sha1msg2", words[0], words[1]);
    text = text ++ std.fmt.comptimePrint(
        "sha1rnds4 ${d}, %%xmm{d}, %%xmm0\n",
        .{ group / 5, current },
    );
    if (group >= 1 and group < 17)
        text = text ++ sha1_schedule("sha1msg1", words[0], words[3]);
    if (group >= 2 and group < 18)
        text = text ++ sha1_schedule("pxor", words[0], words[2]);
    return text;
}

fn sha1_schedule(
    comptime operation: []const u8,
    comptime source: usize,
    comptime target: usize,
) []const u8 {
    return std.fmt.comptimePrint("{s} %%xmm{d}, %%xmm{d}\n", .{ operation, source, target });
}

const sha256_text = text: {
    @setEvalBranchQuota(1_000_000);
    var text: []const u8 =
        \\movdqu (%[state]), %%xmm7
        \\movdqu 16(%[state]), %%xmm2
        \\pshufd $0xb1, %%xmm7, %%xmm7
        \\pshufd $0x1b, %%xmm2, %%xmm2
        \\movdqa %%xmm7, %%xmm1
        \\palignr $8, %%xmm2, %%xmm1
        \\pblendw $0xf0, %%xmm7, %%xmm2
        \\movdqa (%[order]), %%xmm8
        \\1:
        \\movdqa %%xmm1, %%xmm9
        \\movdqa %%xmm2, %%xmm10
        \\
    ;
    for (0..16) |group| text = text ++ sha256_four_rounds(group);
    text = text ++
        \\paddd %%xmm9, %%xmm1
        \\paddd %%xmm10, %%xmm2
        \\
    ;
    text = text ++ next_block;
    break :text text ++
        \\pshufd $0x1b, %%xmm1, %%xmm7
        \\pshufd $0xb1, %%xmm2, %%xmm2
        \\movdqa %%xmm7, %%xmm1
        \\pblendw $0xf0, %%xmm2, %%xmm1
        \\palignr $8, %%xmm7, %%xmm2
        \\movdqu %%xmm1, (%[state])
        \\movdqu %%xmm2, 16(%[state])
    ;
};

fn sha256_four_rounds(comptime group: usize) []const u8 {
    const words = message_registers(group);
    comptime var text: []const u8 = if (group < 4) load_words_with(group, 8) else "";
    text = text ++ std.fmt.comptimePrint(
        "movdqa %%xmm{d}, %%xmm0\npaddd {d}(%[constants]), %%xmm0\nsha256rnds2 %%xmm1, %%xmm2\n",
        .{ words[0], group * 16 },
    );
    if (group >= 3 and group < 15) text = text ++ std.fmt.comptimePrint(
        "movdqa %%xmm{d}, %%xmm7\npalignr $4, %%xmm{d}, %%xmm7\n" ++
            "paddd %%xmm7, %%xmm{d}\nsha256msg2 %%xmm{d}, %%xmm{d}\n",
        .{ words[0], words[3], words[1], words[0], words[1] },
    );
    text = text ++ "pshufd $0x0e, %%xmm0, %%xmm0\nsha256rnds2 %%xmm2, %%xmm1\n";
    if (group >= 1 and group < 13) text = text ++ std.fmt.comptimePrint(
        "sha256msg1 %%xmm{d}, %%xmm{d}\n",
        .{ words[0], words[3] },
    );
    return text;
}

fn message_registers(comptime group: usize) [4]usize {
    return .{
        3 + group % 4,
        3 + (group + 1) % 4,
        3 + (group + 2) % 4,
        3 + (group + 3) % 4,
    };
}

fn load_words(comptime group: usize) []const u8 {
    return load_words_with(group, 7);
}

fn load_words_with(comptime group: usize, comptime order_register: usize) []const u8 {
    return std.fmt.comptimePrint(
        "movdqu {d}(%[source]), %%xmm{d}\npshufb %%xmm{d}, %%xmm{d}\n",
        .{ group * 16, 3 + group, order_register, 3 + group },
    );
}
