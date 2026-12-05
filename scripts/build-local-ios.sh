#!/usr/bin/env bash
# Local counterpart of build-ios.yml. No checkout, commit, push or CI uploads.
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source "$ROOT/scripts/local-macos-env.sh"
cd "$ROOT"
WORK="$ROOT/build/local-ios"
mkdir -p "$WORK"

die() { printf 'error: %s\n' "$*" >&2; exit 1; }

# Windows working files are preserved byte-for-byte. Temporary LF copies live
# beside the originals so scripts using BASH_SOURCE resolve the same repo root.
run_repo_shell() (
    local input="$ROOT/scripts/$1"
    shift
    local normalized
    normalized=$(mktemp "$ROOT/scripts/.local-run.XXXXXX")
    trap 'rm -f "$normalized"' EXIT
    tr -d '\r' < "$input" > "$normalized"
    bash "$normalized" "$@"
)

need_tools() {
    local tool
    for tool in "$@"; do
        command -v "$tool" >/dev/null 2>&1 || die "missing tool: $tool"
    done
}

require_xcode() {
    xcodebuild -version >/dev/null 2>&1 || die "完整 Xcode 尚未就绪。安装并首次启动 Xcode 26.6，接受许可并安装 iOS 平台后重试。"
    xcrun --sdk iphoneos --show-sdk-path >/dev/null 2>&1 || die "Xcode 缺少 iPhoneOS SDK，请安装 iOS 平台组件。"
}

source_digest() {
    python3 - "$1" <<'PY'
import hashlib, os, pathlib, sys
root=pathlib.Path(sys.argv[1])
digest=hashlib.sha256()
for directory, dirs, files in os.walk(root):
    dirs[:]=sorted(d for d in dirs if d not in {'.git','build','Frameworks','cmd','tmpdump','SapAssets'})
    for name in sorted(files):
        path=pathlib.Path(directory)/name
        if name=='.DS_Store': continue
        digest.update(str(path.relative_to(root)).encode()+b'\0')
        digest.update(path.read_bytes())
print(digest.hexdigest())
PY
}

doctor() {
    need_tools go gomobile gobind cmake xcodegen swiftlint python3 node npm pkg-config ldid
    go version
    cmake --version
    xcodegen --version
    swiftlint version
    node --version
    npm --version
    pkg-config --version
    ldid 2>&1 | head -n 1 || true
    printf 'Xcode selection: %s\n' "${DEVELOPER_DIR:-$(xcode-select -p)}"
    require_xcode
    xcodebuild -version
    xcrun --sdk iphoneos --show-sdk-version
}

checks() {
    need_tools go python3 swiftlint node npm
    run_repo_shell check-ios15-apis.sh
    python3 scripts/check-localizations.py
    swiftlint lint --quiet --config .swiftlint.yml --reporter xcode app probeapp
    bash scripts/test-swift-models.sh
    # Live tests contact Apple and need separately staged assets. Toolchain
    # checks must not silently become authentication or signing experiments.
    (cd sapbridge && env -u GOOS -u GOARCH -u CGO_LDFLAGS go vet ./...)
    # Linux-only probe commands are invisible to native macOS checks. Analyze
    # them without executing a probe or making account requests.
    (cd sapbridge && env -u GOOS -u GOARCH -u CGO_LDFLAGS GOOS=linux GOARCH=amd64 CGO_ENABLED=0 go vet ./...)
    (cd sapbridge && env -u GOOS -u GOARCH -u CGO_LDFLAGS go test -count=1 -timeout 300s -skip '^TestLive' ./...)
    printf 'chore(toolchain): verify local hooks\n' | npx --no-install commitlint
}

build() {
    doctor
    local commit branch go_digest app_digest stamp sdk unicorn_key bridge_key mobile_version gobind_version
    local xcode_version xcode_build sdk_version go_version
    commit=$(git rev-parse HEAD)
    branch=$(git branch --show-current)
    go_digest=$(source_digest "$ROOT/sapbridge")
    app_digest=$( { source_digest "$ROOT/app/DLiPARebuild"; shasum -a 256 app/project.yml; } | shasum -a 256 | awk '{print $1}')
    stamp="$commit-local-${go_digest:0:12}"
    sdk=$(xcrun --sdk iphoneos --show-sdk-path)
    unicorn_key=$( { shasum -a 256 scripts/build-unicorn-ios.sh; printf '%s\n' "$sdk"; xcodebuild -version; } | shasum -a 256 | awk '{print $1}')

    if [ ! -f "$WORK/unicorn.key" ] || [ "$(cat "$WORK/unicorn.key")" != "$unicorn_key" ] ||
       [ ! -f "$WORK/ios/libunicorn.a" ] || [ ! -f "$WORK/ios/include/unicorn/unicorn.h" ]; then
        UNICORN_ARCH=aarch64 HOST_BUILD=0 OUT_DIR="$WORK/ios" run_repo_shell build-unicorn-ios.sh
        printf '%s\n' "$unicorn_key" > "$WORK/unicorn.key"
    fi

    mobile_version=$(go version -m "$(command -v gomobile)" | awk '$1=="mod" {print $3}')
    gobind_version=$(go version -m "$(command -v gobind)" | awk '$1=="mod" {print $3}')
    [ -n "$mobile_version" ] || die "cannot identify gomobile module version"
    [ -n "$gobind_version" ] || die "cannot identify gobind module version"
    bridge_key=$(printf '%s\n' "$go_digest" "$stamp" "$unicorn_key" "$mobile_version" "$gobind_version" "$(go version)" | shasum -a 256 | awk '{print $1}')
    local framework="$WORK/SapBridge.xcframework/ios-arm64/SapBridge.framework"
    if [ ! -f "$WORK/bridge.key" ] || [ "$(cat "$WORK/bridge.key")" != "$bridge_key" ] || [ ! -f "$framework/SapBridge" ]; then
        (cd sapbridge && env CGO_ENABLED=1 GOOS=ios GOARCH=arm64 \
            CGO_LDFLAGS="-Wl,-force_load,$WORK/ios/libunicorn.a -Wl,-export_dynamic" \
            gomobile bind -target=ios/arm64 -iosversion=15.0 \
              -ldflags "-X github.com/a23bc/dlipa-rebuild/sapbridge/internal/sap.buildStamp=$stamp" \
              -o "$WORK/SapBridge.xcframework" .)
        printf '%s\n' "$bridge_key" > "$WORK/bridge.key"
    fi
    python3 scripts/check-bridging-header.py "$framework/Headers/Sapbridge.objc.h" app/DLiPARebuild/DLiPA-Bridging-Header.h
    mkdir -p app/build/ios
    cp "$WORK/ios/libunicorn.a" app/build/ios/libunicorn.a
    cp "$framework/SapBridge" app/build/ios/SapBridge.a
    mkdir -p app/build/ios/include
    cp -R "$WORK/ios/include/" app/build/ios/include/
    nm -g app/build/ios/SapBridge.a > "$WORK/bridge-symbols.txt" 2>/dev/null
    grep -q 'uc_open' "$WORK/bridge-symbols.txt" || die "Unicorn symbols are missing from SapBridge"
    xcodegen generate --spec app/project.yml

    local number=1000
    if [ -f "$WORK/build-number" ]; then number=$(cat "$WORK/build-number"); fi
    [[ "$number" =~ ^[0-9]+$ ]] || die "invalid local build counter"
    number=$((number + 1))
    [ "$number" -le 9999 ] || die "local build counter exhausted; select a new version namespace"
    printf '%s\n' "$number" > "$WORK/build-number"
    xcodebuild -project app/DLiPARebuild.xcodeproj -scheme DLiPARebuild \
        -configuration "${CONFIGURATION:-Release}" -destination 'generic/platform=iOS' \
        -derivedDataPath "$WORK/DerivedData" CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
        DEVELOPMENT_TEAM="" CURRENT_PROJECT_VERSION="${BUILD_NUMBER:-$number}" build

    local app="$WORK/DerivedData/Build/Products/${CONFIGURATION:-Release}-iphoneos/DLiPARebuild.app"
    [ -d "$app" ] || die "built app not found: $app"
    xcode_version=$(xcodebuild -version | awk '/^Xcode / {print $2}')
    xcode_build=$(xcodebuild -version | awk '/^Build version / {print $3}')
    sdk_version=$(xcrun --sdk iphoneos --show-sdk-version)
    go_version=$(go version)
    {
        printf 'build_commit=%s\n' "$commit"
        printf 'build_run=local-%s\n' "$number"
        printf 'build_time=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
        printf 'build_ref=%s\n' "$branch"
        printf 'build_go_source=%s\n' "$go_digest"
        printf 'build_app_source=%s\n' "$app_digest"
        printf 'build_xcode_version=%s\n' "$xcode_version"
        printf 'build_xcode_build=%s\n' "$xcode_build"
        printf 'build_iphoneos_sdk=%s\n' "$sdk_version"
        printf 'build_go_version=%s\n' "$go_version"
        printf 'build_gomobile_module=%s\n' "$mobile_version"
        printf 'build_gobind_module=%s\n' "$gobind_version"
        if [ -n "$(git status --porcelain --untracked-files=normal)" ]; then printf 'build_dirty=1\n'; else printf 'build_dirty=0\n'; fi
    } > "$app/BuildID.txt"
    python3 scripts/make-coderesources.py "$app"
    python3 - "$WORK/entitlements.plist" <<'PY'
import plistlib, sys
entitlements={
    'application-identifier':'A23BC00001.com.a23bc.dliparebuild',
    'com.apple.developer.team-identifier':'A23BC00001',
    'get-task-allow':True,
    'com.apple.security.cs.allow-jit':True,
    'com.apple.security.cs.allow-unsigned-executable-memory':True,
    'com.apple.security.cs.allow-dyld-environment-variables':True,
    'com.apple.security.cs.disable-library-validation':True,
    'com.apple.private.cs.debugger':True,
    'com.apple.developer.kernel.increased-memory-limit':True,
}
with open(sys.argv[1],'wb') as stream: plistlib.dump(entitlements,stream)
PY
    local executable bundle_id digest ipa
    executable=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$app/Info.plist")
    bundle_id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Info.plist")
    ldid "-S$WORK/entitlements.plist" "-I$bundle_id" "$app/$executable"
    ldid -e "$app/$executable" > "$WORK/sealed-entitlements.plist"
    plutil -lint "$WORK/sealed-entitlements.plist"
    digest=$(shasum -a 256 "$app/$executable" | cut -c1-8)
    ipa="$WORK/DLiPARebuild-local-${number}-${digest}.ipa"
    run_repo_shell package-ipa.sh "$app" "$ipa"
    printf 'Local IPA: %s\n' "$ipa"
}

case "${1:-build}" in
    doctor|--check) doctor ;;
    check) checks ;;
    build) build ;;
    --help|-h) printf 'Usage: bash scripts/build-local-ios.sh [doctor|check|build]\n' ;;
    *) die "unknown command: $1" ;;
esac
