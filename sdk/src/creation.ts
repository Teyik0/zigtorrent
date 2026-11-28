import {
    type CreationStatus,
    decode_creation_status,
    encode_creation_command,
    encode_creation_start,
} from "./creation_codec";
import type { EngineCommand } from "./engine_codec";
import { normalize_error } from "./result";
import type { CreateTorrentOptions } from "./types";

type Session = Readonly<{ id: number; closed: boolean; command: EngineCommand }>;

async function creation_command(
    session: Session,
    source: Uint8Array,
    waits_for_job = false
): Promise<CreationStatus> {
    for (;;) {
        if (session.closed) {
            throw new Error("EngineClosed");
        }
        try {
            const result = await session.command(source, decode_creation_status);
            if (result.session_id !== session.id) {
                throw new Error("InvalidEngineSession");
            }
            return result;
        } catch (cause) {
            const { code } = normalize_error(cause);
            const job_busy = waits_for_job && code === "CreationBusy";
            if (code !== "QueueFull" && code !== "EngineBusy" && !job_busy) {
                throw cause;
            }
            await new Promise((resolve) => setTimeout(resolve, job_busy ? 25 : 5));
        }
    }
}

async function release_creation(session: Session, id: number): Promise<void> {
    try {
        await creation_command(session, encode_creation_command(40, session.id, id));
    } catch (cause) {
        const { code } = normalize_error(cause);
        if (
            code !== "InvalidCreationJob" &&
            code !== "EngineClosed" &&
            code !== "InvalidEngineSession"
        ) {
            throw cause;
        }
    }
}

export async function create_torrent(
    session: Session,
    options: CreateTorrentOptions
): Promise<Uint8Array<ArrayBuffer>> {
    let id = 0;
    try {
        const started = await creation_command(
            session,
            encode_creation_start(session.id, options),
            true
        );
        id = started.job_id;
        if (started.phase !== "running") {
            throw new Error("InvalidCreationSnapshot");
        }
        for (;;) {
            const result = await creation_command(
                session,
                encode_creation_command(39, session.id, id)
            );
            if (result.job_id !== id || result.phase === "released") {
                throw new Error("InvalidCreationSnapshot");
            }
            if (result.torrent) {
                return result.torrent;
            }
            await new Promise((resolve) => setTimeout(resolve, 25));
        }
    } catch (cause) {
        if (id !== 0 && !session.closed) {
            try {
                await release_creation(session, id);
            } catch (cleanup) {
                throw normalize_error({
                    cause: { cleanup, creation: cause },
                    code: "CreationCleanupFailed",
                    message: "Unable to release native creation job",
                });
            }
        }
        throw cause;
    }
}
