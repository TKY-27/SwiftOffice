#!/bin/bash
# package-sdks.sh <folder with the release archives> <output folder>: put the libraries of the archives into one Python
# wheel for each platform and one npm package. Runs on macOS and needs the Python packages setuptools, wheel and auditwheel, npm and jq.
set -euo pipefail

archives="$(cd "$1" && pwd)"
mkdir -p "$2"
dist="$(cd "$2" && pwd)"
root="$(cd "$(dirname "$0")/.." && pwd)"
SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-$(git -C "$root" log -1 --format=%ct)}"
export SOURCE_DATE_EPOCH

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cp -R "$root/Bindings/Python" "$root/Bindings/Node" "$work"
cp "$root/Scripts/SWIFT_RUNTIME_LICENSES.txt" "$work/Python"
cp "$root/Scripts/SWIFT_RUNTIME_LICENSES.txt" "$work/Node"
cd "$work"
python -m pip wheel --quiet --no-deps --no-build-isolation ./Python -w pure

# ctypes does not depend on the ABI of Python. Let wheel pack write RECORD again.
pack_wheel() {
  local tag="$1"
  shift
  python -m wheel unpack pure/*.whl -d "$tag"
  cp "$@" "$tag"/*/swiftoffice/
  sed -i '' -e 's/^Root-Is-Purelib: true/Root-Is-Purelib: false/' \
    -e "s/^Tag: .*/Tag: py3-none-$tag/" "$tag"/*/*.dist-info/WHEEL
  python -m wheel pack "$tag"/* -d "$dist"
}

prebuilds=Node/prebuilds
mkdir -p "$prebuilds"/{darwin,linux}-{arm64,x64} "$prebuilds/win32-x64" windows

tar -xOf "$archives"/*-macos-universal.tar.gz lib/libSwiftOfficeC.dylib > libSwiftOfficeC.dylib
pack_wheel macosx_14_0_universal2 libSwiftOfficeC.dylib
lipo libSwiftOfficeC.dylib -thin arm64 -output "$prebuilds/darwin-arm64/libSwiftOfficeC.dylib"
lipo libSwiftOfficeC.dylib -thin x86_64 -output "$prebuilds/darwin-x64/libSwiftOfficeC.dylib"

for arch in aarch64 x86_64; do
  if [[ "$arch" == aarch64 ]]; then node_arch=arm64; else node_arch=x64; fi
  library="$prebuilds/linux-$node_arch/libSwiftOfficeC.so"
  tar -xOf "$archives"/*-linux-"$arch".tar.gz lib/libSwiftOfficeC.so > "$library"
  tag="manylinux_2_35_$arch"
  pack_wheel "$tag" "$library"
  auditwheel show --json "$dist"/*-"$tag".whl | jq -e --arg tag "$tag" '.overall_tag == $tag'
done

tar -xf "$archives"/*-windows-x86_64.tar.gz -C windows
cp windows/bin/*.dll "$prebuilds/win32-x64/"
pack_wheel win_amd64 windows/bin/*.dll

npm pack ./Node --pack-destination "$dist"
tar -tzf "$dist"/*.tgz | sort > npm-files
(cd Node && find prebuilds SWIFT_RUNTIME_LICENSES.txt -type f) | sed 's|^|package/|' | sort > expected-files
diff <(comm -12 npm-files expected-files) expected-files
