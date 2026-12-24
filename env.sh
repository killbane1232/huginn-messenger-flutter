# Source from bash or zsh. Uses a workspace-local toolchain if installed.
if [ -n "${ZSH_VERSION:-}" ]; then
    export HUGINN_RUST="$(cd "$(dirname "${(%):-%x}")" && pwd)"
else
    export HUGINN_RUST="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fi
if [ -d "$HUGINN_RUST/.tools/cargo" ]; then
    export CARGO_HOME="$HUGINN_RUST/.tools/cargo"
    export RUSTUP_HOME="$HUGINN_RUST/.tools/rustup"
    export PATH="$CARGO_HOME/bin:$PATH"
fi
export CARGO_BUILD_JOBS="${CARGO_BUILD_JOBS:-8}"
export ANDROID_HOME="${ANDROID_HOME:-$HUGINN_RUST/../.tools/android-sdk}"
export ANDROID_SDK_ROOT="$ANDROID_HOME"
export ANDROID_USER_HOME="${ANDROID_USER_HOME:-$HUGINN_RUST/.tools/android-user}"
if [ -d "$HUGINN_RUST/.tools/android-ndk-r30" ]; then
    export ANDROID_NDK_HOME="${ANDROID_NDK_HOME:-$HUGINN_RUST/.tools/android-ndk-r30}"
else
    export ANDROID_NDK_HOME="${ANDROID_NDK_HOME:-$ANDROID_HOME/ndk/30.0.16248370}"
fi
export ANDROID_NDK_ROOT="$ANDROID_NDK_HOME"
export ANDROID_NDK="$ANDROID_NDK_HOME"
export IPHONEOS_DEPLOYMENT_TARGET=15.0
export MACOSX_DEPLOYMENT_TARGET=13.0
if [ -d /Applications/Xcode.app ]; then
    export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
fi
if [ -z "${JAVA_HOME:-}" ]; then
    export JAVA_HOME="$HUGINN_RUST/../.tools/jdk17/jdk-17.0.21.1+2/Contents/Home"
fi
if [ -d "$ANDROID_NDK_HOME" ]; then
    case "$(uname -s)" in
        Darwin) host=darwin-x86_64 ;;
        *) host=linux-x86_64 ;;
    esac
    export LLVM_BIN="$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/$host/bin"
    export CC_aarch64_linux_android="$LLVM_BIN/aarch64-linux-android24-clang"
    export CXX_aarch64_linux_android="$LLVM_BIN/aarch64-linux-android24-clang++"
    export AR_aarch64_linux_android="$LLVM_BIN/llvm-ar"
    export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$CC_aarch64_linux_android"
    export CC_armv7_linux_androideabi="$LLVM_BIN/armv7a-linux-androideabi24-clang"
    export CXX_armv7_linux_androideabi="$LLVM_BIN/armv7a-linux-androideabi24-clang++"
    export AR_armv7_linux_androideabi="$LLVM_BIN/llvm-ar"
    export CARGO_TARGET_ARMV7_LINUX_ANDROIDEABI_LINKER="$CC_armv7_linux_androideabi"
    export CC_x86_64_linux_android="$LLVM_BIN/x86_64-linux-android24-clang"
    export CXX_x86_64_linux_android="$LLVM_BIN/x86_64-linux-android24-clang++"
    export AR_x86_64_linux_android="$LLVM_BIN/llvm-ar"
    export CARGO_TARGET_X86_64_LINUX_ANDROID_LINKER="$CC_x86_64_linux_android"
    export PATH="$JAVA_HOME/bin:$ANDROID_HOME/platform-tools:$PATH"
fi
