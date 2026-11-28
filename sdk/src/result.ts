import { error_codes } from "./error_codes";

export type Result<T, E = SdkError> =
    | Readonly<{ data: T; error: null }>
    | Readonly<{ data: null; error: E }>;

export type ErrorCode = (typeof error_codes)[number];
export type SdkError<Code extends ErrorCode = ErrorCode> = Readonly<{
    code: Code;
    message: string;
    cause: unknown;
}>;

export type HandleError = SdkError;
export type StartError = SdkError;
export type MetadataError = SdkError;
export type PriorityError = SdkError;
export type ReadError = SdkError;
export type ResumeError = SdkError;
export type SeedError = SdkError;

export function native_error(status: number, message: string): SdkError {
    if (!Number.isInteger(status) || status < 1 || status > error_codes.length) {
        throw new Error("InvalidNativeResult");
    }
    const code = error_codes[status - 1];
    if (!code) {
        throw new Error("InvalidNativeResult");
    }
    return Object.freeze({ cause: null, code, message: message || code });
}

function read_error(cause: unknown): SdkError {
    if (
        typeof cause === "object" &&
        cause !== null &&
        "code" in cause &&
        "message" in cause &&
        "cause" in cause
    ) {
        const candidate: unknown = cause.code;
        const message: unknown = cause.message;
        const nested: unknown = cause.cause;
        const code = error_codes.find((value) => value === candidate);
        if (code && typeof message === "string") {
            return { cause: nested, code, message };
        }
    }
    let message = "Unknown SDK failure";
    if (cause instanceof Error) {
        const value: unknown = cause.message;
        if (typeof value === "string") {
            message = value;
        }
    } else if (typeof cause === "string") {
        message = cause;
    }
    const code = error_codes.find((value) => value === message) ?? "NativeFailure";
    return { cause, code, message };
}

export function normalize_error(cause: unknown): SdkError {
    try {
        return Object.freeze(read_error(cause));
    } catch {
        return Object.freeze({ cause, code: "NativeFailure", message: "Unknown SDK failure" });
    }
}

export function capture<T>(operation: () => T): Result<T> {
    try {
        return { data: operation(), error: null };
    } catch (cause) {
        return { data: null, error: normalize_error(cause) };
    }
}

export async function capture_async<T>(operation: () => Promise<T>): Promise<Result<T>> {
    try {
        return { data: await operation(), error: null };
    } catch (cause) {
        return { data: null, error: normalize_error(cause) };
    }
}
