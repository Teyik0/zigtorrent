import { setTimeout as delay } from "node:timers/promises";

type Message = number | string | { event: number };

function is_stopped(message: Message | undefined): boolean {
    if (typeof message === "object") {
        return message.event === 3;
    }
    return message === 3 || message === "stopped";
}

export async function tracker_stopped(
    ...sources: (() => readonly Message[] | undefined)[]
): Promise<void> {
    const finish_ms = Date.now() + 5000;
    while (Date.now() < finish_ms) {
        if (sources.every((messages) => is_stopped(messages()?.at(-1)))) {
            return;
        }
        await delay(5);
    }
    throw new Error("TrackerStoppedDeadlineExceeded");
}
