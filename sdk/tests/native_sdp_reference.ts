import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import { writeFile } from "node:fs/promises";
import { promisify } from "node:util";

const execute = promisify(execFile);
type Parsed = {
    candidates: number;
    description_bytes: number;
    fingerprint: string;
    ice_lite: boolean;
    max_message_size: number;
    mid: string;
    password: string;
    sctp_port: number;
    setup: string;
    trickle: boolean;
    ufrag: string;
};
type Local = {
    address: string;
    fingerprint: string;
    kind: "host" | "server_reflexive" | "relay";
    password: string;
    related: string;
    setup: "active" | "passive";
    ufrag: string;
};

export class SdpReference {
    private readonly binary: string;
    private readonly prefix: string;
    private readonly offer: string;

    constructor(options: { binary: string; prefix: string; offer: string }) {
        this.binary = options.binary;
        this.prefix = options.prefix;
        this.offer = options.offer;
    }

    private run(args: string[]): Promise<string> {
        return sdp_command(this.binary, args);
    }

    async inspect(): Promise<Parsed> {
        await writeFile(`${this.prefix}.offer.sdp`, this.offer);
        const output = await this.run(["parse", "offer", this.offer]);
        await writeFile(`${this.prefix}.offer.json`, output);
        const result = JSON.parse(output) as Parsed;
        assert.equal(result.setup, "actpass");
        assert.equal(result.sctp_port, 5000);
        assert(result.max_message_size === 0 || result.max_message_size >= 65_536);
        return result;
    }

    async answer(local: Local): Promise<string> {
        const result = await this.run([
            "answer",
            this.offer,
            local.ufrag,
            local.password,
            local.fingerprint,
            local.setup,
            local.address,
            local.kind,
            local.related,
        ]);
        await writeFile(`${this.prefix}.answer.sdp`, result);
        const output = await this.run(["parse", "answer", result]);
        await writeFile(`${this.prefix}.answer.json`, output);
        const parsed = JSON.parse(output) as Parsed;
        assert.equal(parsed.setup, local.setup);
        assert.equal(parsed.fingerprint, local.fingerprint);
        assert.equal(parsed.ufrag, local.ufrag);
        assert.equal(parsed.password, local.password);
        assert.equal(parsed.candidates, 1);
        const checked = await this.run(["check", this.offer, result]);
        await writeFile(`${this.prefix}.negotiation.json`, checked);
        assert.equal(JSON.parse(checked).validated, true);
        return result;
    }
}

export async function sdp_command(binary: string, args: string[]): Promise<string> {
    const { stderr, stdout } = await execute(binary, args, {
        encoding: "utf8",
        maxBuffer: 65_536,
        timeout: 5000,
    });
    assert.equal(stderr, "");
    assert(stdout.length > 0 && stdout.length <= 32_768);
    return stdout;
}
