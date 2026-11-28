import type { TorrentMetadata } from "../types";
import { checked_browser_storage } from "./browser_options";
import type { BrowserStorage } from "./browser_types";

export class DeferredBrowserStorage implements BrowserStorage {
    private current: BrowserStorage | undefined;
    private readonly resume_existing: boolean;
    private readonly create_storage: (metadata: TorrentMetadata) => Promise<BrowserStorage>;

    constructor(
        create_storage: (metadata: TorrentMetadata) => Promise<BrowserStorage>,
        resume_existing = false
    ) {
        this.resume_existing = resume_existing;
        this.create_storage = create_storage;
    }

    async prepare(metadata: TorrentMetadata): Promise<void> {
        this.current = checked_browser_storage(
            await this.create_storage(metadata),
            this.resume_existing
        );
    }

    read_existing(offset_bytes: bigint, destination: Uint8Array<ArrayBuffer>): Promise<boolean> {
        if (!this.current?.read_existing) {
            throw new Error("ResumeStorageRequired");
        }
        return this.current.read_existing(offset_bytes, destination);
    }

    write(offset_bytes: bigint, bytes: Uint8Array<ArrayBuffer>): Promise<void> {
        if (!this.current) {
            throw new Error("StorageNotReady");
        }
        return this.current.write(offset_bytes, bytes);
    }

    flush(): Promise<void> {
        if (!this.current) {
            throw new Error("StorageNotReady");
        }
        return this.current.flush();
    }
}
