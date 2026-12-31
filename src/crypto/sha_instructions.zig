const std = @import("std");
const builtin = @import("builtin");

const built_in = switch (builtin.cpu.arch) {
    .x86_64 => builtin.cpu.hasAll(.x86, &.{ .sha, .ssse3, .sse4_1 }),
    .aarch64 => builtin.cpu.has(.aarch64, .sha2),
    else => false,
};

pub const supported = builtin.zig_backend == .stage2_llvm and switch (builtin.cpu.arch) {
    .x86_64 => true,
    .aarch64 => built_in or builtin.os.tag == .linux,
    else => false,
};

const Support = enum(u8) { unknown, absent, present };

var detected: std.atomic.Value(Support) = .init(.unknown);

pub fn available() bool {
    if (!supported or @inComptime()) return false;
    if (built_in) return true;
    return switch (detected.load(.monotonic)) {
        .unknown => detect(),
        .absent => false,
        .present => true,
    };
}

fn detect() bool {
    const present = switch (builtin.cpu.arch) {
        .x86_64 => detect_x86(),
        .aarch64 => detect_aarch64_linux(),
        else => comptime unreachable,
    };
    detected.store(if (present) .present else .absent, .monotonic);
    return present;
}

fn detect_aarch64_linux() bool {
    const linux = std.os.linux;
    const capabilities = if (builtin.link_libc)
        std.c.getauxval(std.elf.AT.HWCAP)
    else
        linux.getauxval(std.elf.AT.HWCAP);
    const required = linux.HWCAP.SHA1 | linux.HWCAP.SHA2;
    return capabilities & required == required;
}

const Leaf = struct { eax: u32, ebx: u32, ecx: u32 };

fn detect_x86() bool {
    if (cpuid(0).eax < 7) return false;
    const ssse3 = 1 << 9;
    const sse4_1 = 1 << 19;
    const sha = 1 << 29;
    const features = cpuid(1).ecx;
    return features & ssse3 != 0 and features & sse4_1 != 0 and cpuid(7).ebx & sha != 0;
}

fn cpuid(leaf: u32) Leaf {
    var eax: u32 = undefined;
    var ebx: u32 = undefined;
    var ecx: u32 = undefined;
    var edx: u32 = undefined;
    asm volatile ("cpuid"
        : [_] "={eax}" (eax),
          [_] "={ebx}" (ebx),
          [_] "={ecx}" (ecx),
          [_] "={edx}" (edx),
        : [_] "{eax}" (leaf),
          [_] "{ecx}" (@as(u32, 0)),
    );
    return .{ .eax = eax, .ebx = ebx, .ecx = ecx };
}

test "SHA instructions: repeated detection returns the same answer" {
    const first = available();
    try std.testing.expectEqual(first, available());
    if (built_in and supported) try std.testing.expect(first);
}
