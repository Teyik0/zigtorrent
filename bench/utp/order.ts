export function parse_order_offset(value: string | undefined): number {
    const offset = Number(value ?? "0");
    if (!Number.isInteger(offset) || offset < 0 || offset > 5)
        throw new Error("Expected BENCH_ORDER_OFFSET in 0..5");
    return offset;
}

export function trial_order(engines: readonly string[], round: number): string[] {
    if (engines.length < 1 || engines.length > 3 || !Number.isSafeInteger(round) || round < 0)
        throw new Error("Expected one to three engines and a nonnegative round");
    if (new Set(engines).size !== engines.length) throw new Error("Duplicate engines");
    if (engines.length < 3) return round % 2 ? [...engines].reverse() : [...engines];
    const permutations = [
        [0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0],
    ];
    return permutations[round % permutations.length].map((index) => engines[index]);
}
