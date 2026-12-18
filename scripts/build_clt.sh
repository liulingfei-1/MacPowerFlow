#!/usr/bin/env bash
# Build an unsigned bundle when only Command Line Tools are available.
# Run from a source root. build_release.sh signs and verifies this bundle.
set -euo pipefail
out="$1"
configuration="$2"
case "$out" in /*) ;; *) exit 2 ;; esac
case "$configuration" in
    Debug) flags=(-Onone -DDEBUG) ;;
    Release) flags=(-O -whole-module-optimization) ;;
    *) exit 2 ;;
esac
app="$out/MacPowerFlow.app/Contents"
lib="$app/Library/LaunchServices"
mkdir -p "$app/MacOS" "$lib" "$app/Resources" "$out/AppIcon.iconset"

python3 - "$out" <<'PY'
import pathlib, plistlib, re, shutil, sys
out = pathlib.Path(sys.argv[1])
root = out/'MacPowerFlow.app/Contents'
project = pathlib.Path("MacPowerFlow.xcodeproj/project.pbxproj").read_text()
def setting(key):
    values = set(re.findall(r"\b" + key + r" = ([\d.]+);", project))
    if len(values) != 1:
        sys.exit("Inconsistent build setting " + key)
    return values.pop()
common = dict(CFBundleInfoDictionaryVersion="6.0", CFBundleVersion=setting("CURRENT_PROJECT_VERSION"),
              CFBundleShortVersionString=setting("MARKETING_VERSION"), LSMinimumSystemVersion="13.0")
identifier = "com.llf.MacPowerFlow"
main = dict(common, CFBundleDevelopmentRegion="en", CFBundleExecutable="MacPowerFlow",
            CFBundleIdentifier=identifier, CFBundleName="MacPowerFlow", CFBundleDisplayName="MacPowerFlow",
            CFBundleIconFile="AppIcon", CFBundlePackageType="APPL", LSUIElement=True,
            CFBundleSupportedPlatforms=["MacOSX"], NSHumanReadableCopyright="Copyright © 2026 MacPowerFlow contributors")
(root/'Info.plist').write_bytes(plistlib.dumps(main))
for suffix in ["PrivilegedHelper", "PrivilegedInstaller"]:
    bundle = identifier + "." + suffix
    (out/(suffix + ".plist")).write_bytes(plistlib.dumps(dict(common, CFBundleIdentifier=bundle,
                                        CFBundleName=bundle, CFBundleExecutable=bundle)))
for size in [16, 32, 128, 256, 512]:
    for scale in [1, 2]:
        filename = f"icon_{size}x{size}" + ("@2x" if scale == 2 else "") + ".png"
        shutil.copyfile(f"PowerFlow/Assets.xcassets/AppIcon.appiconset/icon_{size*scale}.png",
                        out/"AppIcon.iconset"/filename)
PY
iconutil -c icns "$out/AppIcon.iconset" -o "$app/Resources/AppIcon.icns"
cp PowerFlow/Resources/LICENSE.txt PowerFlow/Resources/THIRD_PARTY_NOTICES.md "$app/Resources/"
architectures=("$(uname -m)")
if [[ "$configuration" == Release || "${MPF_UNIVERSAL_DEBUG:-0}" == 1 ]]; then
    architectures=(arm64 x86_64)
fi
# Some 27+ CLT bundles omit Intel compatibility libraries. Allow an
# architecture-specific Apple toolchain for Intel's last supported SDK.
base_developer_dir="${DEVELOPER_DIR:-$(xcode-select -p)}"
for cpu in "${architectures[@]}"; do
    export DEVELOPER_DIR="$base_developer_dir"
    if [[ "$cpu" == x86_64 && -n "${MPF_INTEL_DEVELOPER_DIR:-}" ]]; then
        export DEVELOPER_DIR="$MPF_INTEL_DEVELOPER_DIR"
    fi
    echo "Building $cpu with $(xcrun --show-sdk-version)"
    target="$cpu-apple-macos13.0"
    obj="$out/$cpu"
    mkdir -p "$obj"
    swift=(xcrun swiftc -target "$target" -parse-as-library -swift-version 5 "${flags[@]}")
    xcrun clang -O2 -target "$target" -c PowerFlow/SMC.c -o "$obj/SMC.o"
    for suffix in PrivilegedHelper PrivilegedInstaller; do
        if [[ "$suffix" == PrivilegedHelper ]]; then
            sources=(-import-objc-header Helper/Helper-Bridging-Header.h -framework IOKit "$obj/SMC.o"
                     Helper/FanBoost.swift Helper/MacPowerFlowHelperMain.swift)
        else
            sources=(Installer/MacPowerFlowInstallerMain.swift)
        fi
        "${swift[@]}" "${sources[@]}" Shared/MPFPrivilegedService.swift \
            -framework Security -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist \
            -Xlinker "$out/$suffix.plist" -o "$obj/com.llf.MacPowerFlow.$suffix"
    done
    for unit in IOReportWrapper PrivilegedMetricsRunner; do
        xcrun clang -O2 -target "$target" -fobjc-arc -fmodules -c "PowerFlow/$unit.m" -o "$obj/$unit.o"
    done
    "${swift[@]}" -default-isolation MainActor -module-name MacPowerFlow \
        -import-objc-header PowerFlow/PowerFlow-Bridging-Header.h PowerFlow/*.swift PowerFlow/Core/*.swift \
        "$obj/SMC.o" "$obj/IOReportWrapper.o" "$obj/PrivilegedMetricsRunner.o" \
        -framework Security -framework IOKit -Xlinker -weak-lIOReport -o "$obj/MacPowerFlow"
done
export DEVELOPER_DIR="$base_developer_dir"
for name in MacPowerFlow com.llf.MacPowerFlow.PrivilegedHelper com.llf.MacPowerFlow.PrivilegedInstaller; do
    destination="$lib/$name"
    if [[ "$name" == MacPowerFlow ]]; then destination="$app/MacOS/$name"; fi
    if [[ ${#architectures[@]} == 2 ]]; then
        xcrun lipo -create "$out/arm64/$name" "$out/x86_64/$name" -output "$destination"
    else
        cp "$obj/$name" "$destination"
    fi
done
