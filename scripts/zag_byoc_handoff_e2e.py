"""Loopback end-to-end run of the BYOC certificate handoff: the website's
gateway (Python, in process), the page (handoff.js in Node) and Zag Store's
flow (Swift harness), with the App process ending after registration as if
iOS had terminated it while Safari was in front. Synthetic data only.
    python3 -s zag_byoc_handoff_e2e.py WEBSITE_DIR HARNESS PAGE_MJS WORK_DIR"""
import hashlib, json, os, struct, subprocess, sys, threading, time, types

website, harness, page, work = sys.argv[1:5]
sys.path.insert(0, os.path.join(website, "ops", "production-signing", "patched", "services"))
try:
    import byoc_credential_frames  # noqa: F401
except ImportError:
    stub = types.ModuleType("byoc_credential_frames")
    stub.HEADER = struct.Struct(">4sIII"); stub.MAGIC = b"ZBC2"
    stub.MAX_P12 = stub.MAX_PROFILE = 1048576; stub.MAX_PASSWORD = 4096
    stub.MAX_FRAME = 16 + 2 * 1048576 + 4096
    sys.modules["byoc_credential_frames"] = stub
import byoc_cert_handoff as H
import byoc_http_gateway as G

token = "Bearer " + os.urandom(24).hex()
store = H.HandoffStore(os.path.join(work, "gateway"))
server = G.make_server(enabled=True, authorization=token.encode(), handoff_store=store)
threading.Thread(target=server.serve_forever, daemon=True).start()
base = "http://127.0.0.1:%d/v1/handoff" % server.server_address[1]
handoff_js = os.path.join(website, "wp-content", "plugins", "zagstore-byoc-installer", "assets", "handoff.js")

failures = 0
def check(condition, name):
    global failures
    print(("PASS " if condition else "FAIL ") + name)
    failures += 0 if condition else 1

def run(name, cycle_app):
    job = os.urandom(16).hex()
    hid, b = store.create(job, int(time.time()) + 600)
    node = subprocess.Popen(["node", page, "session", handoff_js, base, token, hid, H.b64url(b), str(int(time.time()) + 600)],
                            stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
    link = node.stdout.readline().split(" ", 1)[1].strip()
    digest = node.stdout.readline().split(" ", 1)[1].strip()
    vault = os.path.join(work, name + ".vault")
    reg = subprocess.run([harness, "e2e", base, token, vault, link, digest, "register"], capture_output=True, text=True, timeout=60)
    code = next((l.split(" ", 1)[1] for l in reg.stdout.splitlines() if l.startswith("CODE ")), None)
    check(code is not None and len(code.replace(" ", "")) == 6, name + ": App registered and showed a six-digit code")
    check(os.path.exists(vault), name + ": transaction saved before the App left the foreground")
    record = open(os.path.join(store.root, hid + ".json")).read()
    check(b.hex() not in record and H.b64url(b) not in record, name + ": gateway stores no secret")
    node.stdin.write(code + "\n"); node.stdin.flush()
    mismatch = node.stdout.readline().strip()
    check(mismatch == "MISMATCH mismatch", name + ": page rejects a wrong code")
    result = node.stdout.readline().strip()
    check(result == "RESULT sealed forgotten", name + ": page sealed after the typed code and dropped its copies")
    resume = subprocess.run([harness, "e2e", base, token, vault, link, digest, "resume"], capture_output=True, text=True, timeout=60)
    sys.stdout.write("".join("  " + l + "\n" for l in resume.stdout.splitlines()))
    check(resume.returncode == 0, name + ": relaunched App resumed, redeemed and imported")
    outcome = node.stdout.readline().strip()
    check(outcome == "OUTCOME reported imported", name + ": page sees the authenticated result")
    node.wait(timeout=10)
    check(not os.path.exists(os.path.join(store.root, hid + ".bin")), name + ": ciphertext removed at redemption")

run("e2e", True)
server.shutdown()
sys.exit(1 if failures else 0)
