import { open } from "node:fs/promises";
import { create_native_inspector } from "@zigtorrent/sdk/node";

async function read_bounded_file(path: string) {
    const file = await open(path, "r");
    try {
        const bytes = Buffer.alloc(1024 * 1024 + 1);
        let length = 0;
        while (length < bytes.length) {
            const result = await file.read(bytes, length, bytes.length - length, length);
            if (result.bytesRead === 0) {
                break;
            }
            length += result.bytesRead;
        }
        if (length > 1024 * 1024) {
            throw new Error("InputTooLarge");
        }
        return bytes.subarray(0, length);
    } finally {
        await file.close();
    }
}

if (!process.argv[2]) {
    throw new Error("Usage: node sdk/examples/inspect.ts file.torrent");
}
const { data: inspector, error: create_error } = create_native_inspector();
if (create_error !== null) {
    console.error(create_error.code, create_error.message);
    process.exit(1);
}
const { data: metadata, error } = inspector.inspect(await read_bounded_file(process.argv[2]));
if (error !== null) {
    console.error(error.code, error.message);
    process.exit(1);
}
console.log(
    JSON.stringify(
        metadata,
        (_, value) => (typeof value === "bigint" ? value.toString() : value),
        2
    )
);
