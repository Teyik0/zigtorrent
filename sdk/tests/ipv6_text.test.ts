import { expect, test } from "bun:test";
import { ipv6_text } from "../src/codec.ts";

test("IPv6 text follows RFC 5952 compression and IPv4-mapped form", () => {
    expect(ipv6_text([0, 0, 0, 0, 0, 0, 0, 1])).toBe("::1");
    expect(ipv6_text([0, 0, 0, 0, 0, 0, 0, 0])).toBe("::");
    expect(ipv6_text([0x20_01, 0xd_b8, 0, 0, 0, 0, 2, 1])).toBe("2001:db8::2:1");
    expect(ipv6_text([0x20_01, 0xd_b8, 0, 1, 1, 1, 1, 1])).toBe("2001:db8:0:1:1:1:1:1");
    expect(ipv6_text([0x20_01, 0, 0, 1, 0, 0, 0, 1])).toBe("2001:0:0:1::1");
    expect(ipv6_text([0x20_01, 0xd_b8, 0, 0, 1, 0, 0, 1])).toBe("2001:db8::1:0:0:1");
    expect(ipv6_text([0xfe_80, 0, 0, 0, 0xab_cd, 0, 0, 0])).toBe("fe80::abcd:0:0:0");
    expect(ipv6_text([0, 0, 0, 0, 0, 0xff_ff, 0x7f_00, 1])).toBe("::ffff:127.0.0.1");
    expect(() => ipv6_text([0, 1])).toThrow("InvalidIpv6Address");
});
