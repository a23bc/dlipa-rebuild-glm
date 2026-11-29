# Source this file from bash or zsh before running local build tools.
# Keep iOS linker flags scoped to gomobile bind, never in the user's go env.
export PATH="$HOME/.local/bin:$HOME/go/bin:/usr/local/bin:/usr/local/sbin:$PATH"
if [ -d "$HOME/.local/share/dlipa-toolchain/libplist-2.8.1/lib/pkgconfig" ]; then
    export PKG_CONFIG_PATH="$HOME/.local/share/dlipa-toolchain/libplist-2.8.1/lib/pkgconfig:/usr/local/opt/openssl@4/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
fi

if [ -z "${DEVELOPER_DIR:-}" ]; then
    for dlipa_xcode in /Applications/Xcode_26.6.app /Applications/Xcode.app "$HOME/Applications/Xcode.app" "$HOME/Downloads/Xcode.app"; do
        if [ -x "$dlipa_xcode/Contents/Developer/usr/bin/xcodebuild" ]; then
            export DEVELOPER_DIR="$dlipa_xcode/Contents/Developer"
            break
        fi
    done
    unset dlipa_xcode
fi

if [ -n "${DEVELOPER_DIR:-}" ] && [ -d "$DEVELOPER_DIR/Toolchains/XcodeDefault.xctoolchain" ]; then
    export TOOLCHAIN_DIR="$DEVELOPER_DIR/Toolchains/XcodeDefault.xctoolchain"
elif [ -d /Library/Developer/CommandLineTools/usr/lib/sourcekitdInProc.framework ]; then
    # SourceKitten skips CLT during automatic discovery, although this CLT
    # installation includes SourceKit. An explicit path enables local lint.
    export TOOLCHAIN_DIR=/Library/Developer/CommandLineTools
fi
