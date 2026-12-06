"""Loopback end-to-end runs of the BYOC certificate handoff for one lane:
that lane's real gateway and handoff store (Python, in process), its page
script (handoff.js in Node) and each receiving app version (Swift harnesses
built from that version's own sources). Synthetic data only.
    python3 -I zag_byoc_handoff_lanes.py SERVICES_DIR HANDOFF_JS SITE PAGE_MJS WORK_DIR NAME=HARNESS:FEATURES...
FEATURES is "empty-password" for an app that declares it, "-" for one that
declares nothing (Beta 7, Build 70801). Every app is run with a password and
with an explicitly empty one."""
import os, subprocess, sys, threading, time, types

services, handoff_js, site, page, work = sys.argv[1:6]
apps = [arg.split("=", 1)[0:1] + arg.split("=", 1)[1].split(":", 1) for arg in sys.argv[6:]]
sys.path.insert(0, services)
# The production copy omits these deployment modules (the preview copy ships
# them, and those are used); the handoff path only needs their names.
for name, attributes in {
    "zag_install_attribution": {"issue": None, "inject": None, "parse": None, "AttributionRejected": type("AttributionRejected", (ValueError,), {})},
    "zag_attribution_client": {"register": lambda *a: True},
    "zag_signing_analytics": {"record_signed": lambda *a: None},
}.items():
    if not os.path.exists(os.path.join(services, name + ".py")):
        sys.modules[name] = types.ModuleType(name)
        sys.modules[name].__dict__.update(attributes)
import byoc_cert_handoff as H  # noqa: E402
import byoc_http_gateway as G  # noqa: E402

store = H.HandoffStore(os.path.join(work, "gateway"))
G.HandoffStore = lambda root: store
# nginx sets Host for each site; on loopback the test pins the lane's site.
G.GatewayHandler.request_site = lambda self: site
token = "Bearer " + os.urandom(24).hex()
server = G.make_server(enabled=True, authorization=token.encode())
threading.Thread(target=server.serve_forever, daemon=True).start()
base = "http://127.0.0.1:%d/v1/handoff" % server.server_address[1]

failures = 0
def check(condition, name):
    global failures
    print(("PASS " if condition else "FAIL ") + name)
    failures += 0 if condition else 1

def run(app, harness, declares, password):
    name = "%s, %s password" % (app, "empty" if password == "" else "a")
    deliverable = password != "" or declares == "empty-password"
    hid, b = store.create(os.urandom(16).hex(), int(time.time()) + 600)
    env = dict(os.environ, ZAG_E2E_PASSWORD=password, ZAG_E2E_ORIGIN=site)
    node = subprocess.Popen(["node", page, "session", handoff_js, base, token, hid, H.b64url(b), str(int(time.time()) + 600)],
                            stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, env=env)
    link = node.stdout.readline().split(" ", 1)[1].strip()
    digest = node.stdout.readline().split(" ", 1)[1].strip()
    vault = os.path.join(work, "%s-%d.vault" % (app, len(password)))
    reg = subprocess.run([harness, "e2e", base, token, vault, link, digest, "register"], capture_output=True, text=True, timeout=60)
    code = next((l.split(" ", 1)[1] for l in reg.stdout.splitlines() if l.startswith("CODE ")), None)
    check(code is not None and len(code.replace(" ", "")) == 6, name + ": the app accepted the link and showed a six-digit code")
    if code is None:
        print("  app said: " + (reg.stderr.strip() or reg.stdout.strip())[-300:])
        node.kill()
        return
    record = open(os.path.join(store.root, hid + ".json")).read()
    check(b.hex() not in record and H.b64url(b) not in record, name + ": the gateway stores no page secret")
    node.stdin.write(code + "\n"); node.stdin.flush()
    check(node.stdout.readline().strip() == "MISMATCH mismatch", name + ": the page rejects a wrong code")
    result = node.stdout.readline().strip()
    if not deliverable:
        check(result.startswith("RESULT update_required"), name + ": the page refuses to send it to an app that cannot read it")
        outcome = node.stdout.readline().strip()
        check(outcome.startswith("OUTCOME cancelled"), name + ": the handoff is cancelled, nothing sealed")
        check(not os.path.exists(os.path.join(store.root, hid + ".bin")), name + ": no ciphertext was ever stored")
        node.wait(timeout=10)
        return
    check(result == "RESULT sealed forgotten", name + ": the page sealed after the typed code and dropped its copies")
    resume = subprocess.run([harness, "e2e", base, token, vault, link, digest, "resume"], capture_output=True, text=True, timeout=60)
    check(resume.returncode == 0, name + ": the relaunched app resumed, redeemed and imported the exact files")
    if resume.returncode:
        print("  app said: " + (resume.stderr.strip() or resume.stdout.strip())[-300:])
    check(node.stdout.readline().strip() == "OUTCOME reported imported", name + ": the page sees the authenticated result")
    node.wait(timeout=10)
    check(not os.path.exists(os.path.join(store.root, hid + ".bin")), name + ": ciphertext removed at redemption")

for app, harness, declares in apps:
    for password in ("synthetic-pässword", ""):
        run(app, harness, declares, password)
server.shutdown()
print("%s: %d failure(s)" % (site, failures))
sys.exit(1 if failures else 0)
