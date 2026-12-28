#!/bin/bash
# Build build/MacTVRemote.app, with its own copy of Python inside.
# Needs macOS 14 or later and Xcode or its command line tools.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
build="$root/build"
# Assemble and sign outside the project: in a folder that iCloud syncs, such as
# the Desktop, macOS tags the files and codesign then refuses them.
staging="$(mktemp -d)"
trap 'rm -rf "${staging:?}"' EXIT
app="$staging/MacTVRemote.app"
python_version=3.13

mkdir -p "$build"

if command -v uv >/dev/null; then
    uv=uv
else
    # uv downloads a relocatable Python; keep it inside build/.
    uv="$build/tools/bin/uv"
    if [ ! -x "$uv" ]; then
        python3 -m venv "$build/tools"
        "$build/tools/bin/pip" install --quiet uv
    fi
fi

echo "Compiling the app"
swift build --package-path "$root/app" --configuration release --product MacTVRemote
binary="$(swift build --package-path "$root/app" --configuration release --show-bin-path)/MacTVRemote"

echo "Preparing Python"
"$uv" python install --quiet --no-bin --install-dir "$build/python" "$python_version"
python_home="$(find "$build/python" -maxdepth 1 -type d -name "cpython-$python_version.*" | sort -V | tail -1)"

mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$binary" "$app/Contents/MacOS/"
cp "$root/app/Info.plist" "$app/Contents/"
cp -R "$python_home" "$app/Contents/Resources/python"
mkdir "$app/Contents/Resources/helper"
cp -R "$root/helper/remote_helper" "$root/helper/vendor" "$app/Contents/Resources/helper/"

python="$app/Contents/Resources/python/bin/python3"
install() {
    "$uv" pip install --quiet --python "$python" --break-system-packages \
        --link-mode copy --constraint "$root/helper/constraints.txt" "$@"
}
install --requirement "$root/helper/requirements.txt"
install --no-deps --requirement "$root/helper/requirements-nodeps.txt"

export PYTHONPATH="$app/Contents/Resources/helper:$app/Contents/Resources/helper/vendor"
"$python" -c "import remote_helper.server"
# Compile now: nothing may change inside the app once it is signed.
"$python" -m compileall -q "$app/Contents/Resources" >/dev/null || true

xattr -cr "$app"
codesign --force --sign - "$app"
codesign --verify --strict "$app"

rm -rf "${build:?}/MacTVRemote.app"
ditto "$app" "$build/MacTVRemote.app"
echo "Built $build/MacTVRemote.app"
