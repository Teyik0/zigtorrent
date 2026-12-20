import type { Socket } from "node:dgram";

export function report_socket_errors(socket: Socket, report: (error: Error) => void): void {
    socket.on("error", (error: NodeJS.ErrnoException) => {
        if (error.code !== "ECONNREFUSED") {
            report(error);
        }
    });
}
