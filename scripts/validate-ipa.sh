#!/bin/zsh
# Checks that an .ipa is a build for a physical iPhone, ready for another tool to sign and install: one app under
# Payload, a readable Info.plist, an arm64 Mach-O whose platform is iOS rather than the simulator's, and no signature
# of its own. Run by .github/workflows/build.yml, and by hand after scripts/build-ipa.sh.
#
#   scripts/validate-ipa.sh build/Lily.ipa
set -euo pipefail

ipa=${1:-build/Lily.ipa}
if [[ ! -f $ipa ]]; then
  print -u2 -- "No .ipa at $ipa."
  exit 1
fi

problems=()
complain() { problems+=("$1") }

# Prints what went wrong and stops; for a problem that leaves nothing more to check.
die() {
  print -u2 -- "$1"
  if (( ${#problems} )); then
    print -u2 -- "Also:"
    for problem in "${problems[@]}"; do print -u2 -- "  - $problem"; done
  fi
  exit 1
}

# The archive: Payload alone at its top level, holding one app, with nothing beside it.
unzip -tq "$ipa" > /dev/null || die "$ipa is not a readable zip."
tops=$(unzip -Z1 "$ipa" | cut -d/ -f1 | sort -u)
[[ $tops == Payload ]] || complain "the top level should be Payload alone, not: ${tops//$'\n'/, }"
apps=$(unzip -Z1 "$ipa" | awk -F/ '$1 == "Payload" && $2 ~ /\.app$/ { print $2 }' | sort -u)
[[ -n $apps ]] || complain "Payload holds no .app."
[[ $(print -r -- "$apps" | wc -l | tr -d ' ') -eq 1 ]] || complain "Payload should hold one app, not: ${apps//$'\n'/, }"
# Everything else the archive holds, besides Payload itself and the one app's own contents.
stray=$(unzip -Z1 "$ipa" | grep -Ev '^Payload/?$|^Payload/[^/]+\.app(/.*)?$' || true)
[[ -z $stray ]] || complain "paths outside Payload/<app>/: ${stray//$'\n'/, }"

appname=${apps%%$'\n'*}
work=$(mktemp -d -t lily-ipa)
trap 'rm -rf -- "$work"' EXIT
# ditto restores the bundle's permissions and symlinks as they were built.
if ! ditto -x -k "$ipa" "$work"; then
  die "Couldn't unpack $ipa."
fi
app=$work/Payload/$appname
[[ -d $app ]] || die "The archive's $appname didn't unpack."

# The bundle's own description of itself.
pb() { /usr/libexec/PlistBuddy -c "Print $1" "$app/Info.plist" 2>/dev/null }
plutil -lint "$app/Info.plist" > /dev/null || complain "Info.plist doesn't lint."
bundle_id=$(pb CFBundleIdentifier)
exe=$(pb CFBundleExecutable)
version=$(pb CFBundleShortVersionString)
build_number=$(pb CFBundleVersion)
min_os=$(pb MinimumOSVersion)
platform=$(pb :CFBundleSupportedPlatforms:0)
package=$(pb CFBundlePackageType)
[[ -n $bundle_id ]] || complain "no CFBundleIdentifier."
[[ -n $exe ]] || complain "no CFBundleExecutable."
[[ -n $version ]] || complain "no CFBundleShortVersionString."
[[ -n $build_number ]] || complain "no CFBundleVersion."
[[ -n $min_os ]] || complain "no MinimumOSVersion."
[[ $platform == iPhoneOS ]] || complain "CFBundleSupportedPlatforms is '$platform', not iPhoneOS."
[[ $package == APPL ]] || complain "CFBundlePackageType is '$package', not APPL."

# Every Mach-O in the bundle: arm64, and built for iOS rather than the simulator, which is arm64 too.
check_macho() {
  local bin=$1 label=$2
  if [[ ! -f $bin ]]; then
    complain "$label is missing."
    return
  fi
  file "$bin" | grep -q 'Mach-O' || complain "$label isn't a Mach-O binary."
  lipo -archs "$bin" 2>/dev/null | tr ' ' '\n' | grep -qx arm64 || complain "$label doesn't hold arm64."
  # vtool reads LC_BUILD_VERSION, whose platform says IOS or IOSSIMULATOR; an empty answer means neither.
  local platforms=$(xcrun vtool -show-build "$bin" 2>/dev/null | sed -n 's/^ *platform //p' | sort -u | tr '\n' ' ')
  platforms=${platforms% }
  if [[ $platforms != IOS ]]; then
    complain "$label is built for '${platforms:-no platform}', not iOS."
  fi
}

if [[ -n $exe ]]; then
  check_macho "$app/$exe" "the executable $exe"
  # The bit the system launches it with, which a signer's copy keeps too.
  [[ -x $app/$exe ]] || complain "the executable $exe has no execute permission."
fi
# The icon the bundle names is drawn from the asset catalogue, which an app without one can't show.
icon=$(pb :CFBundleIcons:CFBundlePrimaryIcon:CFBundleIconName)
if [[ -n $icon && ! -f $app/Assets.car ]]; then
  complain "the icon $icon has no Assets.car to come from."
fi
# Bundles linked into the app are rare here, but an extension or a framework is where a simulator slice would hide.
for framework in "$app"/Frameworks/*.framework(N); do
  check_macho "$framework/${framework:t:r}" "the framework ${framework:t:r}"
done
for dylib in "$app"/Frameworks/*.dylib(N); do
  check_macho "$dylib" "the library ${dylib:t}"
done
for extension in "$app"/PlugIns/*.appex(N); do
  extension_exe=$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "$extension/Info.plist" 2>/dev/null || true)
  check_macho "$extension/$extension_exe" "the extension ${extension:t:r}"
done

# Nothing that belongs to whoever will sign it.
if [[ -d $app/_CodeSignature ]]; then
  complain "the app is already signed: _CodeSignature is inside it."
fi
# Nor on anything nested, whose signature a signer replaces with its own anyway.
nested=$(find "$app" -mindepth 2 -name _CodeSignature -print -quit)
[[ -z $nested ]] || complain "a nested component is signed: ${nested#$app/}"
profile=$(find "$app" -name embedded.mobileprovision -print -quit)
[[ -z $profile ]] || complain "a provisioning profile is inside: ${profile#$app/}"
symbols=$(find "$app" -name '*.dSYM' -print -quit)
[[ -z $symbols ]] || complain "debug symbols are inside: ${symbols#$app/}"
signature=$(codesign -dv "$app" 2>&1 || true)
if [[ $signature != *'not signed at all'* ]]; then
  complain "the app is signed: ${signature%%$'\n'*}"
fi

if (( ${#problems} )); then
  print -u2 -- "$ipa isn't an unsigned iPhone build:"
  for problem in "${problems[@]}"; do print -u2 -- "  - $problem"; done
  exit 1
fi

print -r -- "Payload/$appname: $bundle_id $version ($build_number), iOS $min_os or later, arm64, built for iOS, unsigned."
print -r -- "The app is $(du -sh "$app" | cut -f1); $ipa is $(du -sh "$ipa" | cut -f1)."
print -r -- "The .ipa is a build for a physical iPhone, ready to sign."
