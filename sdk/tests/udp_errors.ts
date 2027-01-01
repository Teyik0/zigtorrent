import type { RemoteInfo, Socket } from "node:dgram";

export function report_socket_errors(socket: Socket, report: (error: Error) => void): void {
    socket.on("error", (error: NodeJS.ErrnoException) => {
        if (error.code !== "ECONNREFUSED") {
            report(error);
        }
    });
}

export function send_answer(socket: Socket, bytes: Uint8Array, remote: RemoteInfo): void {
    socket.send(bytes, remote.port, remote.address, (error) => {
        if ((error as NodeJS.ErrnoException | null)?.code === "ECONNREFUSED") {
            socket.send(bytes, remote.port, remote.address, () => undefined);
        }
    });
}
