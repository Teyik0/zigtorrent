export interface Case {
    id: string;
    runner: "v1" | "v2" | "utp" | "handoff" | "sdk" | "phases" | "cached";
    size_mib: number;
    piece_kib: number;
    mode: string;
    seeder?: string;
    variant?: string;
    source_usage?: boolean;
    utp?: boolean;
    ipv6?: boolean;
    relay?: "control" | "delay" | "loss";
}

const bulk: Case[] = [];
for (const seeder of ["zig", "libtorrent"]) {
    bulk.push({
        id: `v1-${seeder}`,
        runner: "v1",
        size_mib: 64,
        piece_kib: 256,
        mode: "fresh",
        seeder,
        source_usage: true,
    });
    for (const variant of ["v2", "hybrid"]) {
        for (const mode of ["fresh", "half", "complete"]) {
            bulk.push({
                id: `${variant}-${mode}-${seeder}`,
                runner: "v2",
                size_mib: 64,
                piece_kib: 256,
                mode,
                seeder,
                variant,
            });
        }
    }
}
for (const variant of ["v2", "hybrid"]) {
    for (const seeder of ["zig", "libtorrent"]) {
        for (const mode of ["fresh", "half"]) {
            bulk.push({
                id: `${variant}-${mode}-${seeder}-utp`,
                runner: "v2",
                size_mib: 16,
                piece_kib: 256,
                mode,
                seeder,
                variant,
                utp: true,
            });
        }
    }
}
export const cases: readonly Case[] = [
    ...bulk,
    { id: "utp-ipv6", runner: "utp", size_mib: 16, piece_kib: 256, mode: "fresh", ipv6: true },
    ...["half", "complete", "corrupt-one", "corrupt-many", "multi64"].map((mode) => ({
        id: `v1-${mode}`,
        runner: "v1" as const,
        size_mib: 64,
        piece_kib: 256,
        mode,
        seeder: "libtorrent",
    })),
    ...[16, 1024].map((piece_kib) => ({
        id: `v1-piece-${piece_kib}`,
        runner: "v1" as const,
        size_mib: 64,
        piece_kib,
        mode: "fresh",
        seeder: "libtorrent",
    })),
    ...["fresh", "half"].map((mode) => ({
        id: `utp-${mode}`,
        runner: "utp" as const,
        size_mib: 64,
        piece_kib: 256,
        mode,
    })),
    ...(["control", "delay", "loss"] as const).map((relay) => ({
        id: `utp-relay-${relay}`,
        runner: "utp" as const,
        size_mib: 16,
        piece_kib: 256,
        mode: "fresh",
        relay,
    })),
    {
        id: "steady-verified",
        runner: "phases",
        size_mib: 1024,
        piece_kib: 1024,
        mode: "fresh",
        seeder: "libtorrent",
    },
    ...["fresh", "half", "complete"].map((mode) => ({
        id: `engine-v1-${mode}`,
        runner: "phases" as const,
        variant: "engine",
        size_mib: 64,
        piece_kib: 256,
        mode,
        seeder: "libtorrent",
    })),
    {
        id: "engine-steady-verified",
        runner: "phases",
        variant: "engine",
        size_mib: 1024,
        piece_kib: 1024,
        mode: "fresh",
        seeder: "libtorrent",
    },
    { id: "sdk-handoff", runner: "handoff", size_mib: 64, piece_kib: 256, mode: "fresh" },
    ...["bun", "node"].flatMap((runtime) =>
        ["stream", "concurrent", "control", "v2-stream", "hybrid-stream"].map((mode) => ({
            id: `sdk-${runtime}-${mode}`,
            runner: "sdk" as const,
            size_mib: 64,
            piece_kib: 256,
            mode: `${runtime}:${mode}`,
        })),
    ),
    ...["bun", "node"].flatMap((runtime) =>
        ["v2", "hybrid"].map((variant) => ({
            id: `sdk-${runtime}-${variant}-cached`,
            runner: "cached" as const,
            size_mib: 64,
            piece_kib: 256,
            mode: `${runtime}:${variant}`,
        })),
    ),
];

export const coverage = [
    { family: "v1/v2/hybrid TCP bulk, resume, revalidation", status: "implemented" },
    { family: "corruption, multi-file, piece sizes", status: "implemented" },
    { family: "native seeding lifecycle CPU/RSS", status: "implemented" },
    { family: "v1 uTP/TCP comparison and uTP resume", status: "implemented" },
    { family: "SDK handoff", status: "implemented" },
    { family: "sustained transfer and phase CPU", status: "separate instrumented runner" },
    { family: "Bencode and piece-picking algorithms", status: "existing Zig microbenchmarks" },
    { family: "SDK first verified read and concurrent slots", status: "implemented" },
    {
        family: "SDK complete-cache revalidation and metadata export/reimport",
        status: "implemented",
    },
    { family: "uTP controlled relay delay/loss", status: "implemented; not a WAN model" },
    { family: "WAN fairness", status: "requires a controlled network; no WAN claim" },
    {
        family: "browser WebRTC performance",
        status: "interop tests available; no fair perf baseline",
    },
    { family: "private/dirty memory", status: "not measured by RSS; separate memory profiling" },
];
