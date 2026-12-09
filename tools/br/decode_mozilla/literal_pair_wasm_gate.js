const assert = require("node:assert/strict");
const fs = require("node:fs");
const crypto = require("node:crypto");
const childProcess = require("node:child_process");
const path = require("node:path");

assert.equal(process.argv.length, 3);
const artifact = process.argv[2];
const expectedTests = [
    "br meta-block diagnostic contracts",
    "Brotli literal pair diagnostic validates enabled tree limits",
    "Brotli literal pairs match independent greedy oracle for every code-length triple",
    "Brotli literal pairs use separate greedy widths without overlapping successes",
    "Brotli literal pairs flush explicit and implicit run ends and block boundaries",
    "Brotli literal pairs keep run maxima across splits and begin observations implicitly",
    "Brotli literal pairs exclude zero-bit singletons and classify long and wide misses",
    "Brotli literal pairs gate all routes independence and exact tree limits",
    "Brotli literal pairs explicit scopes preserve inline policy and admit bounded prepared routes",
    "Brotli literal pairs wide9 scope reports abstract W11 potential and preserves boundaries",
    "Brotli literal pairs Stats serialize and parse as pointer-free JSON values",
];
const result = childProcess.spawnSync(process.execPath, [
    path.join(__dirname, "..", "deferred_preferred_wasm_gate.js"), "--execute", artifact,
], {
    encoding: "utf8",
    maxBuffer: 8 * 1024 * 1024,
});
if (result.stdout) process.stdout.write(result.stdout);
if (result.stderr) process.stderr.write(result.stderr);
if (result.error) throw result.error;
assert.equal(result.signal, null);
assert.equal(result.status, 0);
const log = result.stdout + result.stderr;
const match = /All (\d+) tests passed\./.exec(log);
assert.ok(match, "WASI runner must retain its complete passed-test summary");
const testsPassed = Number(match[1]);
assert.ok(testsPassed >= expectedTests.length, "The artifact must run integration, option and all nine tracker tests");
const lines = log.split(/\r?\n/);
for (const name of expectedTests) {
    const index = lines.findIndex((line) => /^\d+\/\d+/.test(line) && line.includes(`${name}...`));
    assert.ok(index >= 0, `The artifact must execute ${name}`);
    let passed = lines[index].endsWith(`${name}...OK`);
    // Tests may emit several diagnostic lines between their name and result.
    for (let next = index + 1; !passed && next < lines.length; next++) {
        if (/^\d+\/\d+/.test(lines[next]) || /^All \d+ tests passed\./.test(lines[next])) break;
        if (lines[next] === "OK") passed = true;
    }
    assert.ok(passed, `The artifact must execute and pass ${name}`);
}
console.log(JSON.stringify({
    target: "wasm32-wasi",
    node_version: process.version,
    wasm_sha256: crypto.createHash("sha256").update(fs.readFileSync(artifact)).digest("hex"),
    tests_passed: testsPassed,
    test_names: expectedTests,
    exit_code: 0,
    stack_limit_bytes: 8 * 1024 * 1024,
    measured_stack: false,
}));
