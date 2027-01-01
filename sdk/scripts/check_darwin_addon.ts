const [, , addon] = process.argv;
if (!addon) {
    throw new Error("MissingSdkArtifacts");
}
const bytes = Buffer.from(await Bun.file(addon).arrayBuffer());
if (!bytes.includes("stack_trim.release_unused")) {
    throw new Error("StackTrimInlined");
}
