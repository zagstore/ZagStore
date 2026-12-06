// Drives the website's handoff.js (the Safari page side) in Node for
// scripts/test-zag-byoc-handoff.sh. Synthetic data only.
//   vectors HANDOFF_JS KEYGEN_JSON OUT_JSON
//   session HANDOFF_JS BASE TOKEN ID SECRET EXPIRES   (stdin: the code; stdout: LINK, RESULT, OUTCOME)
// ZAG_E2E_PASSWORD (may be empty) and ZAG_E2E_ORIGIN override the session's password and origin.
import { readFileSync, writeFileSync } from "node:fs";
import { createHash, randomBytes } from "node:crypto";
import { createInterface } from "node:readline";

const [mode, script, ...rest] = process.argv.slice(2);
new Function(readFileSync(script, "utf8"))();  // defines globalThis.ZagHandoff
const Z = globalThis.ZagHandoff;
const sha = (bytes) => createHash("sha256").update(bytes).digest("hex");
const p12 = new Uint8Array(randomBytes(2000)), profile = new Uint8Array(randomBytes(3000));
const password = process.env.ZAG_E2E_PASSWORD ?? "synthetic-pässword";
const origin = process.env.ZAG_E2E_ORIGIN || "preview.zagstore.app";

if (mode === "vectors") {
	const [keygenPath, out] = rest;
	const keys = JSON.parse(readFileSync(keygenPath, "utf8"));
	const fields = { id: "ab".repeat(16), job_id: "cd".repeat(16), expires_at: 1767225600, origin: "preview.zagstore.app",
		recipient_key: keys.public, app_nonce: Z.b64url(new Uint8Array(randomBytes(16))) };
	const t = await Z.transcript(fields);
	const nB = new Uint8Array(randomBytes(32));
	const recipient = Z.unb64url(keys.public, 65);
	const frame = () => Z.frame(p12, profile, new TextEncoder().encode(password));
	const valid = await Z.seal(recipient, t, nB, frame());
	const flip = (bytes, at) => { const c = Uint8Array.from(bytes); c[at] ^= 1; return c; };
	const b64 = (bytes) => Buffer.from(bytes).toString("base64");
	const cases = [
		{ name: "valid", envelope: b64(valid), expect: { p12: sha(p12), profile: sha(profile), password } },
		{ name: "magic", envelope: b64(flip(valid, 0)) },
		{ name: "ephemeral key", envelope: b64(flip(valid, 10)) },
		{ name: "iv", envelope: b64(flip(valid, 70)) },
		{ name: "ciphertext", envelope: b64(flip(valid, 100)) },
		{ name: "tag", envelope: b64(flip(valid, valid.length - 1)) },
		{ name: "truncated", envelope: b64(valid.slice(0, valid.length - 1)) },
		{ name: "other transcript", envelope: b64(valid), transcript: sha(Buffer.from("other")) },
		{ name: "other nB", envelope: b64(valid), nB: Z.b64url(new Uint8Array(32)) },
		{ name: "sealed for another transcript", envelope: b64(await Z.seal(recipient, new Uint8Array(32), nB, frame())) },
		{ name: "malformed frame inside", envelope: b64(await Z.seal(recipient, t, nB, new TextEncoder().encode("ZHP1xxxxxxxxxxxxx"))) },
	];
	writeFileSync(out, JSON.stringify({ fields, private: keys.private, nB: Z.b64url(nB), transcript: Buffer.from(t).toString("hex"),
		code: await Z.code(nB, t), cases }));
} else if (mode === "session") {
	const [base, token, id, secret, expires] = rest;
	const fetchImpl = (url, init) => fetch(url, { ...init, headers: { ...init.headers, Authorization: token }, credentials: undefined });
	const session = new Z.Session({ base, origin, handoff: { id, secret, expires_at: Number(expires) },
		p12: Uint8Array.from(p12), profile: Uint8Array.from(profile), password: new TextEncoder().encode(password), fetchImpl });
	console.log("LINK " + session.link);
	console.log("SHA " + sha(Buffer.concat([p12, profile, Buffer.from(password)])));
	const lines = createInterface({ input: process.stdin });
	for await (const line of lines) {
		const typed = line.trim();
		let state;
		for (let i = 0; i < 100; i++) { state = await session.refresh(); if (state.state === "recipient_proposed") break; await new Promise((r) => setTimeout(r, 100)); }
		console.log("MISMATCH " + await session.confirm("000000" === typed ? "111111" : "000000"));  // one wrong attempt first
		const result = await session.confirm(typed);
		console.log("RESULT " + result + " " + (session.holdsFiles ? "held" : "forgotten"));
		for (let i = 0; i < 150; i++) { state = await session.refresh(); if (["reported", "cancelled", "expired"].includes(state.state)) break; await new Promise((r) => setTimeout(r, 100)); }
		console.log("OUTCOME " + state.state + " " + state.outcome);
		break;
	}
	process.exit(0);
} else {
	console.error("usage: vectors | session");
	process.exit(2);
}
