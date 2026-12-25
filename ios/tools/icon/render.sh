#!/bin/zsh
# Renders the app icon from the app's own orb code.
#   tools/icon/render.sh                 the icon as it is in the app: writes App/Assets.xcassets/AppIcon.appiconset
#   tools/icon/render.sh candidates      a sheet of other poses, to choose from (prints where it is)
#   tools/icon/render.sh final listening 8.1 0.8 [0.6]     another pose: state, seconds simulated, loudness, sphere size
# The current icon: speaking, 7.4 s, loudness 0.8, sphere 0.6 of the icon's width, Sphere palette.
set -e
here=${0:A:h}
ios=${here:h:h}
work=$(mktemp -d)
mkdir -p $work/Sources/iconrender $work/out
cp $ios/App/Orb*.swift $here/main.swift $work/Sources/iconrender/
cat > $work/Package.swift <<PACKAGE
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "iconrender",
    platforms: [.macOS(.v15)],
    dependencies: [.package(path: "$ios/OlympiaCore")],
    targets: [.executableTarget(name: "iconrender", dependencies: ["OlympiaCore"], swiftSettings: [.swiftLanguageMode(.v5)])]
)
PACKAGE
swift build --package-path $work 2>&1 | grep -E "error|Build complete" || true
if [[ ${1:-final} == candidates ]]; then
    $work/.build/debug/iconrender $work/out candidates
    echo "sheet: $work/out/candidates.png"
else
    $work/.build/debug/iconrender $work/out final ${2:-speaking} ${3:-7.4} ${4:-0.8} ${5:-0.6}
    cp $work/out/ios-1024.png $work/out/mac-*.png $ios/App/Assets.xcassets/AppIcon.appiconset/
    rm -rf $work
fi
