#!/bin/zsh
set -eu
if [[ $# -ne 2 || "${1:t}" != Navigator.app ]]; then
  print -u2 'Aufruf: MakeRelease.zsh /Pfad/Navigator.app /Pfad/Release-Ordner'
  exit 2
fi

qa_app="${1:A}"
qa_out="${2:A}"
qa_tools="${0:A:h}"
/usr/bin/codesign --verify --deep --strict "$qa_app"
qa_info="$qa_app/Contents/Info.plist"
qa_version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$qa_info")
qa_build=$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$qa_info")
qa_identifier=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$qa_info")
if [[ "$qa_identifier" != local.navigator.dateimanager ||
      ! "$qa_version" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ||
      ! "$qa_build" =~ '^[1-9][0-9]*$' ]]; then
  print -u2 'Bundle-ID oder Version passt nicht zu einem Navigator-Release.'
  exit 2
fi

qa_archive="Navigator-$qa_version.zip"
qa_gui_archive="Navigator-$qa_version-Update.zip"
mkdir -p "$qa_out"
for qa_name in "$qa_archive" "$qa_gui_archive" Release.json Navigator-Update; do
  if [[ -e "$qa_out/$qa_name" || -L "$qa_out/$qa_name" ]]; then
    print -u2 "Datei bereits vorhanden: $qa_out/$qa_name"
    exit 2
  fi
done

qa_work=$(/usr/bin/mktemp -d /private/tmp/Navigator-Release.XXXXXX)
trap '/bin/rm -rf -- "$qa_work"' EXIT
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$qa_app" "$qa_work/$qa_archive"
qa_sha=$(/usr/bin/shasum -a 256 "$qa_work/$qa_archive" | /usr/bin/awk '{print $1}')
qa_hash=$(/usr/bin/codesign -dv --verbose=4 "$qa_app" 2>&1 | /usr/bin/sed -n 's/^CDHash=//p')
[[ "$qa_sha" =~ '^[0-9a-f]{64}$' && "$qa_hash" =~ '^[0-9a-f]{40}$' ]]
printf '{"version":"%s","build":%s,"archive":"%s","sha256":"%s","cdHash":"%s"}\n' \
  "$qa_version" "$qa_build" "$qa_archive" "$qa_sha" "$qa_hash" > "$qa_work/Release.json"
/usr/bin/xcrun swiftc -module-cache-path "$qa_work/modules" -swift-version 6 -O \
  -target arm64-apple-macos26.0 -parse-as-library "$qa_tools/NavigatorUpdate.swift" \
  -o "$qa_work/Navigator-Update"
/usr/bin/codesign --force --sign - --options runtime "$qa_work/Navigator-Update"
/usr/bin/codesign --verify --strict "$qa_work/Navigator-Update"
"$qa_work/Navigator-Update" --check
qa_gui="$qa_work/Navigator aktualisieren.app"
mkdir -p "$qa_gui/Contents/MacOS" "$qa_gui/Contents/Resources"
cat > "$qa_gui/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>local.navigator.updater</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleExecutable</key><string>NavigatorUpdateGUI</string>
  <key>CFBundleName</key><string>Navigator aktualisieren</string>
  <key>CFBundleDisplayName</key><string>Navigator aktualisieren</string>
  <key>CFBundleShortVersionString</key><string>$qa_version</string>
  <key>CFBundleVersion</key><string>$qa_build</string>
  <key>CFBundleDevelopmentRegion</key><string>de</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
</dict>
</plist>
PLIST
/usr/bin/plutil -lint "$qa_gui/Contents/Info.plist"
/bin/cp "$qa_work/Release.json" "$qa_work/$qa_archive" "$qa_gui/Contents/Resources/"
/usr/bin/xcrun swiftc -module-cache-path "$qa_work/modules" -swift-version 6 -O \
  -target arm64-apple-macos26.0 -parse-as-library -D UPDATE_GUI \
  "$qa_tools/NavigatorUpdate.swift" "$qa_tools/NavigatorUpdateGUI.swift" \
  -o "$qa_gui/Contents/MacOS/NavigatorUpdateGUI"
/usr/bin/codesign --force --sign - --options runtime "$qa_gui"
/usr/bin/codesign --verify --deep --strict "$qa_gui"
"$qa_gui/Contents/MacOS/NavigatorUpdateGUI" --check-bundled
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$qa_gui" "$qa_work/$qa_gui_archive"
for qa_name in "$qa_archive" "$qa_gui_archive" Release.json Navigator-Update; do
  /bin/cp -n "$qa_work/$qa_name" "$qa_out/$qa_name"
done
