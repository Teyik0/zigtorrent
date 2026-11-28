import type * as Bun from "../src/bun/index.ts";
import type * as Root from "../src/index.ts";
import type * as Node from "../src/node/index.ts";
import type * as Wasm from "../src/wasm/index.ts";
import type * as PublicBun from "../types/bun.d.ts";
import type * as PublicRoot from "../types/index.d.ts";
import type * as PublicNode from "../types/node.d.ts";
import type * as PublicWasm from "../types/wasm.d.ts";

type Equal<A, B> =
    (<T>() => T extends A ? 1 : 2) extends <T>() => T extends B ? 1 : 2 ? true : false;
type Assert<T extends true> = T;
export type RootParity = Assert<Equal<typeof Root, typeof PublicRoot>>;
export type BunParity = Assert<Equal<typeof Bun, typeof PublicBun>>;
export type NodeParity = Assert<Equal<typeof Node, typeof PublicNode>>;

export type WasmParity = Assert<Equal<typeof Wasm, typeof PublicWasm>>;
