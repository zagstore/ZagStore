"""Builds the UIKit-level regression tests for the booted iOS simulator and runs
them with `simctl spawn`. Real source is extracted from the Runtime Lab files;
see the headers of guest_icon_cache_sim_test.m and host_presentation_sim_test.m.
Usage: sim_ui_tests.py <work dir> [--lcappinfo FILE] [--scene FILE] [--iconpoc FILE]
(the options substitute other revisions, for negative controls)."""
import os, platform, re, shutil, subprocess, sys

R = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
L = os.path.join(R, "ZagContainers/LiveContainer") + "/"

def run(work, lcappinfo=None, scene=None, iconpoc=None):
    os.makedirs(work, exist_ok=True)
    sdk = subprocess.run(["xcrun", "--sdk", "iphonesimulator", "--show-sdk-path"], capture_output=True, text=True).stdout.strip()
    arch = "arm64" if platform.machine() == "arm64" else "x86_64"
    target = arch + "-apple-ios17.0-simulator"
    seal = L + "LiveContainer/Tweaks"
    cc = ["xcrun", "--sdk", "iphonesimulator", "clang", "-target", target, "-isysroot", sdk, "-fobjc-arc", "-fmodules",
          "-I", L + "LiveContainerSwiftUI/Utilities", "-I", L + "LiveContainer", "-I", seal]
    def compile_objc(src, out):
        r = subprocess.run(cc + ["-c", src, "-o", out], capture_output=True, text=True)
        if r.returncode: raise SystemExit("compile " + src + "\n" + r.stderr[-3000:])
        return out
    def spawn(exe):
        r = subprocess.run(["xcrun", "simctl", "spawn", "booted", exe], capture_output=True, text=True, timeout=180)
        return r.returncode == 0 and "RESULT PASS" in r.stdout, r.stdout + r.stderr[-1500:]
    results = {}

    # Icon cache: LCAppInfo icon methods + IconServices.m + ZagGuestIconCache.
    app = open(lcappinfo or L + "LiveContainerSwiftUI/Models/LCAppInfo.m").read()
    methods = app[app.index("- (UIImage*)iconIsDarkIcon:(BOOL)isDarkIcon {"):app.index("- (UIImage *)generateLiveContainerWrappedIconWithStyle:")]
    methods = methods.replace("LCSharedUtils.isIntegratedZagStore", "LCTestIntegrated")
    test = open(R + "/scripts/guest_icon_cache_sim_test.m").read()
    assert test.count("LCTEST_ICON_METHODS") == 1
    open(work + "/icon.m", "w").write(test.replace("LCTEST_ICON_METHODS", methods))
    host = open(L + "LiveContainerSwiftUI/Zag/ZagHostLibrary.swift").read()
    inst = open(L + "LiveContainerSwiftUI/Zag/ZagGuestInstaller.swift").read()
    m = re.search(r'\tstatic func isSafeRelativePath\(_ path: String\) -> Bool \{.*?\n\t\}\n', inst, re.S)
    open(work + "/cache.swift", "w").write(open(R + "/scripts/guest_launch_copy_shims.swift").read()
        + "\nenum ZagGuestInstaller {\n" + m.group(0) + "}\n\n"
        + host[host.index("public enum ZagRuntimeTextBridge {"):host.index("/// App Group that LiveProcess actually uses.")]
        + host[host.index("enum ZagGuestLaunchCopy {"):])
    objs = [compile_objc(work + "/icon.m", work + "/icon.o"),
            compile_objc(L + "LiveContainerSwiftUI/Utilities/IconServices.m", work + "/IconServices.o"),
            compile_objc(seal + "/ZagGuestBundleSeal.m", work + "/seal.o")]
    r = subprocess.run(["xcrun", "--sdk", "iphonesimulator", "swiftc", "-target", target, "-sdk", sdk, "-parse-as-library",
                        "-import-objc-header", seal + "/ZagGuestBundleSeal.h", work + "/cache.swift"] + objs
                       + ["-framework", "UIKit", "-framework", "ImageIO", "-framework", "UniformTypeIdentifiers", "-o", work + "/icon-test"],
                       capture_output=True, text=True)
    if r.returncode: raise SystemExit("link icon test\n" + r.stderr[-3000:])
    results["icon"] = spawn(work + "/icon-test")

    # Presentation check.
    s = open(scene or L + "LiveContainerSwiftUI/MultitaskSupport/AppSceneViewController.m").read()
    start = s.index("static BOOL LCViewDrawsAt(") if "static BOOL LCViewDrawsAt(" in s else s.index("- (NSString *)hostPresentationProblem:")
    body = s[start:s.index("- (void)presentHostAlert:")]
    helpers = body[:body.index("- (NSString *)hostPresentationProblem:")]
    method = body[body.index("- (NSString *)hostPresentationProblem:"):]
    test = open(R + "/scripts/host_presentation_sim_test.m").read()
    assert test.count("LCTEST_PRESENTATION_CHECK") == 1
    test = test.replace("@implementation PresentationCheck\nLCTEST_PRESENTATION_CHECK", helpers + "@implementation PresentationCheck\n" + method)
    open(work + "/presentation.m", "w").write(test)
    obj = compile_objc(work + "/presentation.m", work + "/presentation.o")
    r = subprocess.run(cc[:-6] + [obj, "-framework", "UIKit", "-o", work + "/presentation-test"], capture_output=True, text=True)
    if r.returncode: raise SystemExit("link presentation test\n" + r.stderr[-3000:])
    results["presentation"] = spawn(work + "/presentation-test")

    # Icon hooks: the Store's iconPoc.m and the runtime's IconServices.m in one
    # process. Linking proves no duplicate Objective-C classes; both install
    # orders must keep the runtime provider and the real original.
    store_src = iconpoc or R + "/Feather/Utilities/iconPoc.m"
    shutil.copy(store_src, work + "/iconPoc.m")
    shutil.copy(R + "/Feather/Utilities/iconPoc.h", work + "/iconPoc.h")
    objs = [compile_objc(work + "/iconPoc.m", work + "/iconPoc.o"),
            compile_objc(L + "LiveContainerSwiftUI/Utilities/IconServices.m", work + "/IconServices2.o"),
            compile_objc(R + "/scripts/icon_hooks_sim_test.m", work + "/iconhooks.o")]
    r = subprocess.run(cc[:-6] + objs + ["-framework", "UIKit", "-framework", "ImageIO", "-framework", "UniformTypeIdentifiers",
                                         "-o", work + "/icon-hooks-test"], capture_output=True, text=True)
    if r.returncode:
        results["icon-hooks"] = (False, "link failed (duplicate classes?)\n" + r.stderr[-2500:])
    else:
        outs = [subprocess.run(["xcrun", "simctl", "spawn", "booted", work + "/icon-hooks-test", order],
                               capture_output=True, text=True, timeout=180) for order in ("store-first", "runtime-first")]
        results["icon-hooks"] = (all(o.returncode == 0 and "RESULT PASS" in o.stdout for o in outs),
                                 "".join(o.stdout + o.stderr[-800:] for o in outs))
    return results

def booted():
    out = subprocess.run(["xcrun", "simctl", "list", "devices", "booted"], capture_output=True, text=True).stdout
    return "(Booted)" in out

if __name__ == "__main__":
    args = sys.argv[1:]
    opts = {}
    for key in ("--lcappinfo", "--scene", "--iconpoc"):
        if key in args:
            i = args.index(key); opts[key[2:]] = args[i + 1]; del args[i:i + 2]
    res = run(args[0], **opts)
    for name, (ok, out) in res.items():
        print("==", name, "PASS" if ok else "FAIL"); print(out)
    sys.exit(0 if all(ok for ok, _ in res.values()) else 1)
