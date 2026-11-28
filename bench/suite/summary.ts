export function statistics(values: number[]) {
    if (values.length === 0 || values.some((value) => !Number.isFinite(value))) {
        throw new Error("Invalid benchmark sample");
    }
    const sorted = [...values].sort((a, b) => a - b);
    const middle = Math.floor(sorted.length / 2);
    const median = sorted.length % 2 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2;
    const mean = sorted.reduce((sum, value) => sum + value, 0) / sorted.length;
    const variance =
        sorted.length < 2
            ? null
            : sorted.reduce((sum, value) => sum + (value - mean) ** 2, 0) / (sorted.length - 1);
    return {
        samples: sorted.length,
        median,
        min: sorted[0],
        max: sorted.at(-1),
        mean,
        standard_deviation: variance === null ? null : Math.sqrt(variance),
    };
}
