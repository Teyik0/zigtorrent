import type { Engine } from "../src/types.ts";
import { unwrap } from "./unwrap.ts";

export async function plaintext(engine: Engine): Promise<Engine> {
    unwrap(await engine.apply_settings({ out_enc_policy: "disabled" }));
    return engine;
}
