export interface Sample {
    wall_s: number;
    cpu_s: number;
    phase: string;
    bytes: number;
}

export function analyze(samples: Sample[], require_window: boolean, allow_window = true) {
    if (!Array.isArray(samples) || samples.length < 2 || samples.length > 16384) {
        throw new Error("Invalid sample count");
    }
    const phases: Record<string, { wall_s: number; cpu_s: number }> = {};
    for (let index = 0; index < samples.length; index++) {
        const current = samples[index];
        if (![current.wall_s, current.cpu_s, current.bytes].every(Number.isFinite) ||
            current.wall_s < 0 || current.cpu_s < 0 || current.bytes < 0) {
            throw new Error("Invalid telemetry sample");
        }
        if (index === 0) continue;
        const previous = samples[index - 1];
        if (current.wall_s < previous.wall_s || current.cpu_s < previous.cpu_s) {
            throw new Error("Telemetry clock regressed");
        }
        const phase = phases[previous.phase] ??= { wall_s: 0, cpu_s: 0 };
        phase.wall_s += current.wall_s - previous.wall_s;
        phase.cpu_s += current.cpu_s - previous.cpu_s;
    }
    const transfer: Sample[] = [];
    for (const sample of samples) {
        if (!allow_window || sample.phase !== "transferring" || sample.bytes === 0) {
            if (transfer.length > 0) break;
            continue;
        }
        if (transfer.length > 0 && sample.bytes < transfer.at(-1)!.bytes) {
            throw new Error("Transfer counter regressed");
        }
        transfer.push(sample);
    }
    const first = transfer[0];
    const start = first && transfer.find(sample => sample.wall_s >= first.wall_s + 1);
    const end = start && transfer.find(sample => sample.wall_s >= start.wall_s + 3);
    if (require_window && (!start || !end)) throw new Error("Transfer window too short");
    let window = null;
    if (start && end) {
        const seconds = end.wall_s - start.wall_s;
        const bytes = end.bytes - start.bytes;
        if (bytes <= 0) throw new Error("Transfer counter did not advance");
        window = { wall_s: seconds, bytes, cpu_s: end.cpu_s - start.cpu_s,
            mib_s: bytes / 1048576 / seconds,
            cpu_s_per_gib: (end.cpu_s - start.cpu_s) / (bytes / 1073741824) };
    }
    return { phases, window, observation_interval_ms: 10, warmup_s: 1, window_s_min: 3 };
}
