import { renameSync } from "node:fs";

const attempts_max = 500;
const retry_ms = 2;
const busy_codes = new Set(["EACCES", "EBUSY", "EPERM"]);
const pause = new Int32Array(new SharedArrayBuffer(4));

export function replace_file(source: string, target: string): void {
    for (let attempt = 1; ; attempt += 1) {
        try {
            renameSync(source, target);
            return;
        } catch (cause) {
            const { code } = cause as NodeJS.ErrnoException;
            if (attempt === attempts_max || !busy_codes.has(code ?? "")) {
                throw cause;
            }
        }
        Atomics.wait(pause, 0, 0, retry_ms);
    }
}
