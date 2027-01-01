import shutil, sys
v = sys.argv[1]
if v != 'head':
    for name in ('tracker_log_fixture.ts', 'udp_errors.ts'): shutil.copy('head/sdk/tests/' + name, v + '/sdk/tests/' + name)
p = v + '/sdk/tests/tracker_log_fixture.ts'
t = open(p).read()
def r(a, b):
    global t
    assert t.count(a) == 1, a
    t = t.replace(a, b)
r('import { createHash } from "node:crypto";', 'import { createHash } from "node:crypto";\nimport { spawnSync } from "node:child_process";')
r("""        const transaction = bytes.subarray(12, 16);
""", """        if (bytes.length < 16 || (bytes.length !== 16 && bytes.length < 98)) {
            const owner = spawnSync("ss", ["-H", "-uanp", `( sport = :${remote.port} )`]).stdout.toString();
            const mine = this.#udp.address().port;
            process.stderr.write(`STRAY ${JSON.stringify({ hex: bytes.toString("hex"), from: remote.port, to: mine, pid: process.pid, owner, log: this.log.length, hashes: this.hashes() })}\\n`);
        }
        const transaction = bytes.subarray(12, 16);
""")
open(p, 'w').write(t)
