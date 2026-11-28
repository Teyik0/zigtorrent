import type { Result } from "@zigtorrent/sdk";

export function unwrap<T>(result: Result<T>): T {
    if (result.error !== null) {
        throw new Error(result.error.message, { cause: result.error.cause });
    }
    return result.data;
}
