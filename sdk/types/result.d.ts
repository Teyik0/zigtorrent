import type { error_codes } from "./error_codes.d.ts";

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
