#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
out="${1:?absolute scratch directory}"
mkdir -p "$out"
work=$(mktemp -d "$out/lab.XXXXXX")
app="$work/Payload/ZagLab.app"
runner="$app/Extensions/Runner.appex"
guest="$work/ZagGuestProbe.app"
xcodebuild -project Lab.xcodeproj -scheme ZagLab -configuration Release \
    -destination generic/platform=iOS -derivedDataPath "$out/dd" CODE_SIGNING_ALLOWED=NO \
    build >"$out/lab.log" 2>&1 || { grep 'error:' "$out/lab.log" | head -6; exit 1; }
ditto "$out/dd/Build/Products/Release-iphoneos/ZagLab.app" "$app"
mkdir -p "$runner" "$app/Frameworks" "$guest"
sdk=$(xcrun --sdk iphoneos --show-sdk-path)
swift=(xcrun --sdk iphoneos swiftc -sdk "$sdk" -parse-as-library -module-cache-path "$out/modules" -O)
"${swift[@]}" -application-extension -target arm64-apple-ios26.0 Runner.swift Boundary.swift -o "$runner/Runner"
cp ../TestGuest/Info.plist "$guest/"
"${swift[@]}" -target arm64-apple-ios16.4 ../TestGuest/{ZagGuestProbe,CredentialCheck}.swift GuestEntry.swift \
    -Xlinker -exported_symbol -Xlinker _ZagProbeScene -Xlinker -exported_symbol -Xlinker _main -o "$guest/ZagGuestProbe"
xcrun otool -hv "$guest/ZagGuestProbe" | grep EXECUTE
bash ../Tools/patcher/build.sh "$out/patcher" >/dev/null
"$out/patcher/zcpatch" "$guest"
mv "$guest/ZagGuestProbe" "$app/Frameworks/ZagGuestProbe.dylib"
xcrun otool -hv "$app/Frameworks/ZagGuestProbe.dylib" | grep DYLIB
xcrun nm -gU "$app/Frameworks/ZagGuestProbe.dylib" | grep _ZagProbeScene
python3 - "$app" <<'PY'
import plistlib,sys,pathlib
app=pathlib.Path(sys.argv[1])
info=plistlib.loads((app/'Info.plist').read_bytes())
points=list((app/'Extensions').glob('*.appexpt'))
assert len(points)==1,points
points=plistlib.loads(points[0].read_bytes())
point=info['CFBundleIdentifier']+'.GuestRunner'
assert points[point]['_EXScopeRestriction']=='application' and points[point]['EXPresentsUserInterface']
assert info['MinimumOSVersion']=='16.4'
print(point)
keys=['CFBundleShortVersionString','CFBundleVersion','CFBundleSupportedPlatforms','UIDeviceFamily','DTPlatformName','DTSDKName']
ext={k:info[k] for k in keys}
ext.update(CFBundleIdentifier=info['CFBundleIdentifier']+'.Runner', CFBundleExecutable='Runner',
           CFBundleName='Runner',CFBundlePackageType='XPC!',MinimumOSVersion='26.0',
           EXAppExtensionAttributes={'EXExtensionPointIdentifier':point})
(app/'Extensions/Runner.appex/Info.plist').write_bytes(plistlib.dumps(ext))
PY
(cd "$work" && ditto -c -k --keepParent Payload "$out/ZagLab.ipa")
echo "$app"
