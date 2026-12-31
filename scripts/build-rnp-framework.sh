#!/bin/bash
# scripts/build-rnp-framework.sh
set -euo pipefail

# librnp sources. The default is the rnpgp/rnp release this package
# currently tracks; changing this one line to a new tag moves the
# framework to that release.
RNP_REF="${RNP_REF:-v0.19.0-rc.1}"
# Version string written into Info.plist, the pkg-config file and the
# rnp_ver.h CMake generates. A release tag derives it from the tag; a commit
# pin states the target version here, because the rnpgp/rnp main commit this
# package tracks still carries version.txt 0.18.1 until the release process
# bumps it together with the tag.
RNP_VERSION_EXPLICIT="${RNP_VERSION:-}"
if [[ -z "${RNP_VERSION_EXPLICIT}" ]]; then
    if [[ "${RNP_REF}" =~ ^v[0-9] ]]; then
        RNP_VERSION="${RNP_REF#v}"
    else
        RNP_VERSION="0.19.0"
    fi
fi
BOTAN_VERSION="${BOTAN_VERSION:-3.14.1}"
# sexpp commit the pinned librnp ref expects (the gitlink of
# src/libsexpp in the librnp tree).
SEXPP_REF="${SEXPP_REF:-c641a2f36520bab783657a58650d9fda548b9dec}"
# Platforms to build. Each entry is one xcframework slice family:
#   macos        macOS (ARCHS, default arm64 x86_64)
#   ios          iOS device (IOS_ARCHS, default arm64)
#   iossimulator iOS Simulator (IOS_SIM_ARCHS, default arm64 x86_64)
# Set PLATFORMS=macos for a macOS-only framework.
PLATFORMS="${PLATFORMS:-macos ios iossimulator}"
# macOS architectures. Kept as ARCHS for compatibility with existing callers;
# "arm64" alone builds a single macOS slice for a local check.
MACOS_ARCHS="${MACOS_ARCHS:-${ARCHS:-arm64 x86_64}}"
IOS_ARCHS="${IOS_ARCHS:-arm64}"
IOS_SIM_ARCHS="${IOS_SIM_ARCHS:-arm64 x86_64}"
MACOS_DEPLOYMENT_TARGET="${MACOS_DEPLOYMENT_TARGET:-12.0}"
# Matches Package.swift's .iOS(.v16).
IOS_DEPLOYMENT_TARGET="${IOS_DEPLOYMENT_TARGET:-16.0}"
BUILD_JOBS="${BUILD_JOBS:-$(sysctl -n hw.ncpu)}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
OUT_DIR="${OUT_DIR:-${REPO_ROOT}/Vendor/RNPFramework.xcframework}"
WORK_DIR="${WORK_DIR:-${REPO_ROOT}/.build/framework-work}"
SIGN_IDENTITY="${SIGN_IDENTITY:-}"            # optional, e.g. "Developer ID Application: ..."
USE_PREFIX="${USE_PREFIX:-}"                  # optional fast path: local prefix with prebuilt static libs

platform_archs() {
    case "$1" in
        macos) echo "${MACOS_ARCHS}" ;;
        ios) echo "${IOS_ARCHS}" ;;
        iossimulator) echo "${IOS_SIM_ARCHS}" ;;
        *)
            echo "Unknown platform: $1" >&2
            return 1
            ;;
    esac
}

platform_deployment_target() {
    case "$1" in
        macos) echo "${MACOS_DEPLOYMENT_TARGET}" ;;
        ios | iossimulator) echo "${IOS_DEPLOYMENT_TARGET}" ;;
        *)
            echo "Unknown platform: $1" >&2
            return 1
            ;;
    esac
}

platform_sdk_name() {
    case "$1" in
        macos) echo "macosx" ;;
        ios) echo "iphoneos" ;;
        iossimulator) echo "iphonesimulator" ;;
        *)
            echo "Unknown platform: $1" >&2
            return 1
            ;;
    esac
}

platform_sysroot() {
    xcrun --sdk "$(platform_sdk_name "$1")" --show-sdk-path
}

platform_sdk_version() {
    xcrun --sdk "$(platform_sdk_name "$1")" --show-sdk-version
}

platform_triple() {
    local platform="$1"
    local arch="$2"
    local target
    target="$(platform_deployment_target "${platform}")"
    case "${platform}" in
        macos) echo "${arch}-apple-macos${target}" ;;
        ios) echo "${arch}-apple-ios${target}" ;;
        iossimulator) echo "${arch}-apple-ios${target}-simulator" ;;
    esac
}

for platform in ${PLATFORMS}; do
    case "${platform}" in
        macos | ios | iossimulator) ;;
        *)
            echo "Unknown platform in PLATFORMS: ${platform}" >&2
            exit 1
            ;;
    esac
    archs="$(platform_archs "${platform}")"
    if [[ -z "${archs// /}" ]]; then
        echo "No architectures configured for platform ${platform}" >&2
        exit 1
    fi
done

mkdir -p "${WORK_DIR}"
mkdir -p "${REPO_ROOT}/Vendor/pkgconfig"

# Resolve both to physical paths. `xcodebuild -create-xcframework` compares
# the framework binary's path against the framework's own path, and on
# macOS /tmp is a symlink to /private/tmp, so a symlinked work directory
# makes the two disagree and the command fails.
WORK_DIR="$(cd "${WORK_DIR}" && pwd -P)"
mkdir -p "${OUT_DIR}"
OUT_DIR="$(cd "${OUT_DIR}" && pwd -P)"

# Fill RNP_VERSION from the rnp_ver.h CMake generates into an install
# prefix. Only used when the caller did not pass RNP_VERSION explicitly;
# the derived default is only a placeholder for the commit pin.
rnp_version_from_headers() {
    local headers="$1"
    if [[ -n "${RNP_VERSION_EXPLICIT:-}" ]]; then
        return
    fi
    local ver_h="${headers}/rnp/rnp_ver.h"
    if [[ -f "${ver_h}" ]]; then
        local derived
        derived="$(sed -n 's/^#define RNP_VERSION_STRING "\(.*\)"$/\1/p' "${ver_h}" | head -n1)"
        if [[ -n "${derived}" ]]; then
            RNP_VERSION="${derived}"
            return
        fi
    fi
    RNP_VERSION="${RNP_REF#v}"
}

# Botan module list for a minimized build: the list librnp maintains for
# its own Botan builds (ci/botan3-pqc-modules), plus the Brainpool curves.
# librnp's list is curated for the RFC 9980 set and stops at the NIST and
# SM2 curves, but the catalog also carries the draft-ietf-openpgp-nist-bp-comp
# composites (ML-KEM+ECDH-BP384, ML-KEM+ECDH-BP512, ML-DSA+ECDSA-BP384,
# ML-DSA+ECDSA-BP512), which need the Brainpool modules. Without them
# librnp configures ENABLE_BRAINPOOL=Off and those four composites are
# unusable in the framework the catalog advertises.
botan_modules() {
    local rnp_src="$1"
    local module_file="${BOTAN_MODULES_FILE:-${rnp_src}/ci/botan3-pqc-modules}"
    local extra_modules="pcurves_brainpool256r1,pcurves_brainpool384r1,pcurves_brainpool512r1"
    if [[ -f "${module_file}" ]]; then
        local base
        base="$(tr '\n' ',' < "${module_file}" | sed 's/,*$//')"
        echo "${base},${extra_modules}"
    else
        echo "${extra_modules}"
    fi
}

# ------------------------------------------------------------------
# Fast path: assemble a macOS framework from a local prefix (dev only).
# Expected layout:
#   <prefix>/include/rnp/*.h   (public + generated headers)
#   <prefix>/lib/librnp.a      (static rnp)
#   <prefix>/src/libsexpp/libsexpp.a  (or lib/libsexpp.a)
# plus a static Botan library.
# This path remains macOS-only; the iOS slices are assembled only by the
# full source build below.
# ------------------------------------------------------------------
if [[ -n "${USE_PREFIX}" ]]; then
    echo "Using local prefix: ${USE_PREFIX}"
    PREFIX="$(cd "${USE_PREFIX}" && pwd)"
    HEADERS_DIR="${PREFIX}/include"
    RNP_A="${RNP_A:-${PREFIX}/lib/librnp.a}"
    SEXPP_A="${SEXPP_A:-${PREFIX}/src/libsexpp/libsexpp.a}"
    if [[ ! -f "${SEXPP_A}" ]]; then
        SEXPP_A="${PREFIX}/lib/libsexpp.a"
    fi
    BOTAN_A="${BOTAN_A:-/opt/homebrew/opt/botan/lib/libbotan-3.a}"

    for f in "${RNP_A}" "${SEXPP_A}" "${BOTAN_A}"; do
        [[ -f "${f}" ]] || { echo "Missing static lib: ${f}" >&2; exit 1; }
    done
    [[ -d "${HEADERS_DIR}/rnp" ]] || { echo "Missing headers: ${HEADERS_DIR}/rnp" >&2; exit 1; }

    rnp_version_from_headers "${HEADERS_DIR}"

    DETECTED_ARCHS="$(lipo -info "${RNP_A}" | awk '{print $NF}')"
    echo "Detected architecture(s): ${DETECTED_ARCHS}"

    BUILD_DIR="${WORK_DIR}/fast"
    rm -rf "${BUILD_DIR}"
    mkdir -p "${BUILD_DIR}"

    SYMS="${BUILD_DIR}/exported_symbols"
    nm -g "${RNP_A}" 2>/dev/null | awk '/ T _rnp_/ {print $3}' | sort -u > "${SYMS}"
    if [[ ! -s "${SYMS}" ]]; then
        echo "Could not extract rnp symbols; falling back to all symbols" >&2
        echo "*" > "${SYMS}"
    fi

    FW_DIR="${BUILD_DIR}/RNPFramework.framework"
    VERSIONS="${FW_DIR}/Versions/A"
    mkdir -p "${VERSIONS}/Headers/rnp" "${VERSIONS}/Modules" "${VERSIONS}/Resources"
    cp "${HEADERS_DIR}/rnp"/*.h "${VERSIONS}/Headers/rnp/"

    # rnp's own headers do `#include <rnp/XXX.h>` internally. Those angled
    # includes can't resolve when this framework is imported as a binary
    # target (no -I points at our Headers/). Rewrite them to quoted includes
    # so they resolve relative to the headers' own directory.
    sed -i.bak -E 's/#(include|import) <rnp\/([^>]+)>/#\1 "\2"/g' "${VERSIONS}/Headers/rnp/"*.h
    rm -f "${VERSIONS}/Headers/rnp/"*.h.bak

    cat > "${VERSIONS}/Modules/module.modulemap" <<EOF
framework module RNPFramework {
    umbrella header "RNPFramework.h"
    export *
}
EOF

    cat > "${VERSIONS}/Headers/RNPFramework.h" <<EOF
#import <assert.h>
#import "rnp/rnp.h"
#import "rnp/rnp_err.h"
#import "rnp/rnp_export.h"
#import "rnp/rnp_ver.h"
EOF

    # Minimal Info.plist
    cat > "${VERSIONS}/Resources/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>RNPFramework</string>
    <key>CFBundleIdentifier</key>
    <string>com.rnpgp.RNPFramework</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>RNPFramework</string>
    <key>CFBundlePackageType</key>
    <string>FMWK</string>
    <key>CFBundleShortVersionString</key>
    <string>${RNP_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>1</string>
</dict>
</plist>
EOF

    clang -dynamiclib \
        -arch "${DETECTED_ARCHS}" \
        -mmacosx-version-min="${MACOS_DEPLOYMENT_TARGET}" \
        -o "${VERSIONS}/RNPFramework" \
        -Wl,-all_load "${RNP_A}" "${SEXPP_A}" "${BOTAN_A}" \
        -lz -lbz2 -lc++ \
        -Wl,-dead_strip \
        -Wl,-exported_symbols_list,"${SYMS}" \
        -install_name "@rpath/RNPFramework.framework/Versions/A/RNPFramework"

    ln -sfn A "${FW_DIR}/Versions/Current"
    ln -sfn Versions/Current/RNPFramework "${FW_DIR}/RNPFramework"
    ln -sfn Versions/Current/Headers "${FW_DIR}/Headers"
    ln -sfn Versions/Current/Modules "${FW_DIR}/Modules"
    ln -sfn Versions/Current/Resources "${FW_DIR}/Resources"

    if [[ -n "${SIGN_IDENTITY}" ]]; then
        codesign --sign "${SIGN_IDENTITY}" --force --timestamp=none "${FW_DIR}"
    else
        codesign --sign - --force "${FW_DIR}"
    fi

    rm -rf "${OUT_DIR}"
    xcodebuild -create-xcframework -framework "${FW_DIR}" -output "${OUT_DIR}"

    # Generate pkg-config file pointing at the concrete slice.
    SLICE_DIR="$(find "${OUT_DIR}" -maxdepth 2 -name 'RNPFramework.framework' | head -n1)"
    FRAMEWORK_DIR="$(dirname "${SLICE_DIR}")"
    SLICE_NAME="$(basename "${FRAMEWORK_DIR}")"
    cat > "${REPO_ROOT}/Vendor/pkgconfig/librnp.pc" <<EOF
prefix=\${pcfiledir}/../RNPFramework.xcframework/${SLICE_NAME}/RNPFramework.framework
exec_prefix=\${prefix}
libdir=\${prefix}
includedir=\${prefix}/Headers

Name: rnp
Description: RNPFramework vendored for RnpMail
Version: ${RNP_VERSION}
Libs: -F\${pcfiledir}/../RNPFramework.xcframework/${SLICE_NAME} -framework RNPFramework
Cflags: -I\${includedir}
EOF

    echo "Wrote ${OUT_DIR}"
    echo "Wrote ${REPO_ROOT}/Vendor/pkgconfig/librnp.pc"
    exit 0
fi

# ------------------------------------------------------------------
# Full source build (fresh-clone path). Downloads tarballs, builds a
# per-platform static librnp/Botan/sexpp set, links one framework per
# platform and combines them into a multi-platform xcframework.
# ------------------------------------------------------------------
SRC_DIR="${WORK_DIR}/src"
# librnp and sexpp derive their version strings with git describe. The
# extracted tree has no .git, and without a ceiling git walks up out of the
# work directory into the swift-librnp checkout, whose tag and commit are
# not librnp's and would leak into RNP_VERSION_STRING_FULL.
export GIT_CEILING_DIRECTORIES="${SRC_DIR}"
mkdir -p "${SRC_DIR}"

# Download helpers
require_hash() {
    local file="$1" hashfile="$2"
    local expected="$(cat "${hashfile}" | awk '{print $1}')"
    local actual="$(shasum -a 256 "${file}" | awk '{print $1}')"
    if [[ "${expected}" != "${actual}" ]]; then
        echo "Hash mismatch for ${file}: expected ${expected}, got ${actual}" >&2
        exit 1
    fi
}

download() {
    local url="$1" dest="$2"
    if [[ ! -f "${dest}" ]]; then
        echo "Downloading ${url}"
        curl -fsSL "${url}" -o "${dest}"
    fi
}

RNP_TARBALL="${SRC_DIR}/rnp-${RNP_REF}.tar.gz"
BOTAN_TARBALL="${SRC_DIR}/Botan-${BOTAN_VERSION}.tar.gz"

HASH_DIR="${SCRIPT_DIR}"
mkdir -p "${HASH_DIR}"

# GitHub's archive endpoint accepts a tag and a commit SHA alike, so the
# same URL shape serves the pinned commit and the release tag.
download "https://github.com/rnpgp/rnp/archive/${RNP_REF}.tar.gz" "${RNP_TARBALL}"
download "https://github.com/randombit/botan/archive/refs/tags/${BOTAN_VERSION}.tar.gz" "${BOTAN_TARBALL}"

# Verify or record pinned hashes. If a hash file already exists, the tarball
# must match it; otherwise compute the hash from the downloaded tarball.
for pair in "rnp-${RNP_REF}.tar.gz:${HASH_DIR}/rnp-${RNP_REF}.sha256" \
            "Botan-${BOTAN_VERSION}.tar.gz:${HASH_DIR}/Botan-${BOTAN_VERSION}.sha256"; do
    file="${SRC_DIR}/${pair%%:*}"
    hashfile="${pair##*:}"
    if [[ -f "${hashfile}" ]]; then
        require_hash "${file}" "${hashfile}"
    else
        echo "Recording hash: ${hashfile}"
        # Record only the basename, so the pinned files are not tied to the
        # path of the work directory that happened to download them.
        (cd "$(dirname "${file}")" && shasum -a 256 "$(basename "${file}")") > "${hashfile}"
    fi
done

# Extract
RNP_SRC="${SRC_DIR}/rnp-${RNP_REF#v}"
BOTAN_SRC="${SRC_DIR}/botan-${BOTAN_VERSION}"
rm -rf "${RNP_SRC}" "${BOTAN_SRC}"
tar -xzf "${RNP_TARBALL}" -C "${SRC_DIR}"
tar -xzf "${BOTAN_TARBALL}" -C "${SRC_DIR}"

# A GitHub archive carries no git metadata, so librnp falls back to its
# version.txt. Main still says 0.18.1 until the release bumps it with the
# tag; a commit pin therefore states the target version explicitly. A
# release tag ships the matching version.txt and is left untouched.
if [[ ! "${RNP_REF}" =~ ^v[0-9] ]]; then
    printf '%s\n' "${RNP_VERSION}" > "${RNP_SRC}/version.txt"
    echo "Set librnp version.txt to ${RNP_VERSION} for commit ref ${RNP_REF}"
fi

# sexpp submodule (full clone so an arbitrary commit ref is reachable)
rm -rf "${RNP_SRC}/src/libsexpp"
git clone "https://github.com/rnpgp/sexpp.git" "${RNP_SRC}/src/libsexpp"
git -C "${RNP_SRC}/src/libsexpp" checkout "${SEXPP_REF}"

# rnp forces C++ symbol visibility to hidden for static builds, which prevents
# the public FFI symbols from being re-exported from our framework. Override it.
sed -i.bak 's/CXX_VISIBILITY_PRESET hidden/CXX_VISIBILITY_PRESET default/' \
    "${RNP_SRC}/src/lib/CMakeLists.txt"
rm -f "${RNP_SRC}/src/lib/CMakeLists.txt.bak"

INSTALL_PREFIX="${WORK_DIR}/install"
mkdir -p "${INSTALL_PREFIX}"

# Botan module list, resolved once from the unpacked librnp sources.
BOTAN_MODULES="$(botan_modules "${RNP_SRC}")"
if [[ -n "${BOTAN_MODULES}" ]]; then
    echo "Botan modules (from librnp ci/botan3-pqc-modules): ${BOTAN_MODULES}"
else
    echo "No librnp Botan module list found; building the full Botan module set"
fi

# Build Botan static for one platform/arch slice.
build_botan() {
    local platform="$1"
    local arch="$2"
    local slice="${platform}-${arch}"
    local build="${BOTAN_SRC}/build-${slice}"
    local prefix="${INSTALL_PREFIX}/botan-${slice}"
    if [[ -f "${prefix}/lib/libbotan-3.a" ]]; then
        echo "Botan ${slice} already built; skipping"
        return
    fi
    rm -rf "${build}" "${prefix}"
    mkdir -p "${build}"

    local botan_os="macos"
    local extra_cxxflags=""
    local extra_ldflags=""
    local cc_bin="clang"

    case "${platform}" in
        macos)
            botan_os="macos"
            extra_cxxflags="-mmacosx-version-min=${MACOS_DEPLOYMENT_TARGET}"
            extra_ldflags="-mmacosx-version-min=${MACOS_DEPLOYMENT_TARGET}"
            if [[ "${arch}" == "x86_64" ]]; then
                # On Apple Silicon we are building a cross-arch static library.
                # Botan's compiler probe defaults to the host (arm64), so inject
                # -arch x86_64 via wrapper scripts that configure.py uses for
                # both probing and compilation.
                extra_cxxflags="-arch x86_64 -mmacosx-version-min=${MACOS_DEPLOYMENT_TARGET}"
                extra_ldflags="-arch x86_64 -mmacosx-version-min=${MACOS_DEPLOYMENT_TARGET}"
                local wrap_dir="${WORK_DIR}/clang-wrap-${slice}"
                rm -rf "${wrap_dir}"
                mkdir -p "${wrap_dir}"
                cc_bin="${wrap_dir}/clang"
                local cxx_bin="${wrap_dir}/clang++"
                cat > "${cc_bin}" <<EOF
#!/bin/sh
exec /usr/bin/clang -arch x86_64 -mmacosx-version-min=${MACOS_DEPLOYMENT_TARGET} "\$@"
EOF
                cat > "${cxx_bin}" <<EOF
#!/bin/sh
exec /usr/bin/clang++ -arch x86_64 -mmacosx-version-min=${MACOS_DEPLOYMENT_TARGET} "\$@"
EOF
                chmod +x "${cc_bin}" "${cxx_bin}"
            fi
            ;;
        ios | iossimulator)
            botan_os="ios"
            local triple
            triple="$(platform_triple "${platform}" "${arch}")"
            local sysroot
            sysroot="$(platform_sysroot "${platform}")"
            local wrap_dir="${WORK_DIR}/clang-wrap-${slice}"
            rm -rf "${wrap_dir}"
            mkdir -p "${wrap_dir}"
            cc_bin="${wrap_dir}/clang++"
            local c_bin="${wrap_dir}/clang"
            cat > "${c_bin}" <<EOF
#!/bin/sh
exec /usr/bin/clang -target "${triple}" -isysroot "${sysroot}" "\$@"
EOF
            cat > "${cc_bin}" <<EOF
#!/bin/sh
exec /usr/bin/clang++ -target "${triple}" -isysroot "${sysroot}" "\$@"
EOF
            chmod +x "${c_bin}" "${cc_bin}"
            extra_cxxflags="-target ${triple} -isysroot ${sysroot}"
            extra_ldflags="-target ${triple} -isysroot ${sysroot}"
            ;;
    esac

    # Avoid picking up Homebrew LDFLAGS/CPPFLAGS/CXXFLAGS that would leak
    # into the static lib or select the wrong architecture.
    # module_flags stays a single space-separated word list (the module
    # names are comma-joined) so it expands to nothing when unset, which
    # keeps the empty case safe under `set -u` on bash 3.2.
    local module_flags=""
    if [[ -n "${BOTAN_MODULES}" ]]; then
        module_flags="--minimized-build --enable-modules=${BOTAN_MODULES}"
    fi
    # shellcheck disable=SC2086
    env -u LDFLAGS -u CPPFLAGS -u CXXFLAGS \
    python3 "${BOTAN_SRC}/configure.py" \
        --prefix="${prefix}" \
        --os="${botan_os}" \
        --cpu="${arch}" \
        --disable-shared \
        --without-documentation \
        --build-targets="static" \
        --cc=clang \
        --cc-bin="${cc_bin}" \
        --with-build-dir="${build}" \
        --cxxflags="${extra_cxxflags}" \
        --ldflags="${extra_ldflags}" \
        ${module_flags}
    make -C "${build}" -j"${BUILD_JOBS}"
    make -C "${build}" install
}

# Build static librnp + sexpp for one platform/arch slice.
build_rnp() {
    local platform="$1"
    local arch="$2"
    local slice="${platform}-${arch}"
    local build="${RNP_SRC}/build-${slice}"
    local prefix="${INSTALL_PREFIX}/rnp-${slice}"
    if [[ -f "${prefix}/lib/librnp.a" ]]; then
        echo "rnp ${slice} already built; skipping"
        return
    fi
    rm -rf "${build}" "${prefix}"
    case "${platform}" in
        macos)
            cmake -S "${RNP_SRC}" -B "${build}" \
                -DCMAKE_INSTALL_PREFIX="${prefix}" \
                -DCMAKE_OSX_ARCHITECTURES="${arch}" \
                -DCMAKE_OSX_DEPLOYMENT_TARGET="${MACOS_DEPLOYMENT_TARGET}" \
                -DCMAKE_C_VISIBILITY_PRESET=default \
                -DCMAKE_CXX_VISIBILITY_PRESET=default \
                -DCRYPTO_BACKEND=botan3 \
                -DBUILD_SHARED_LIBS=OFF \
                -DBUILD_TESTING=OFF \
                -DENABLE_PQC=On \
                -DENABLE_CRYPTO_REFRESH=On \
                -DCMAKE_PREFIX_PATH="${INSTALL_PREFIX}/botan-${slice}"
            cmake --build "${build}" -j"${BUILD_JOBS}"
            cmake --install "${build}"
            ;;
        ios | iossimulator)
            local sdk
            sdk="$(platform_sdk_name "${platform}")"
            local sysroot
            sysroot="$(platform_sysroot "${platform}")"
            local deployment
            deployment="$(platform_deployment_target "${platform}")"
            # FindBotan restricts find_path/find_library to CMAKE_FIND_ROOT_PATH
            # when cross-compiling, and librnp forces the MODE_* variables to
            # ONLY. Passing the Botan prefix in the root path (plus BOTAN_ROOT_DIR)
            # lets it resolve inside our install tree while zlib/bzip2 still come
            # from the iOS SDK. CMAKE_MACOSX_BUNDLE=OFF keeps the unused CLI
            # targets as plain binaries so install rules configure cleanly.
            cmake -S "${RNP_SRC}" -B "${build}" \
                -DCMAKE_INSTALL_PREFIX="${prefix}" \
                -DCMAKE_SYSTEM_NAME=iOS \
                -DCMAKE_OSX_ARCHITECTURES="${arch}" \
                -DCMAKE_OSX_SYSROOT="${sdk}" \
                -DCMAKE_OSX_DEPLOYMENT_TARGET="${deployment}" \
                -DCMAKE_MACOSX_BUNDLE=OFF \
                -DCMAKE_C_VISIBILITY_PRESET=default \
                -DCMAKE_CXX_VISIBILITY_PRESET=default \
                -DCRYPTO_BACKEND=botan3 \
                -DBUILD_SHARED_LIBS=OFF \
                -DBUILD_TESTING=OFF \
                -DENABLE_PQC=On \
                -DENABLE_CRYPTO_REFRESH=On \
                -DBOTAN_ROOT_DIR="${INSTALL_PREFIX}/botan-${slice}" \
                -DCMAKE_FIND_ROOT_PATH="${INSTALL_PREFIX}/botan-${slice};${sysroot}"
            # Only the library and sexpp are needed for the framework; the
            # CLI targets are installed by the macOS path only.
            cmake --build "${build}" --target librnp sexpp --parallel "${BUILD_JOBS}"
            cmake --install "${build}" --component development
            ;;
    esac
    # Keep the configure outcome with the install prefix: the source tree,
    # and with it the build directory, is wiped on the next run, but the
    # feature check at the end of the script has to survive that.
    cp "${build}/CMakeCache.txt" "${prefix}/rnp-build-cache.txt"
}

for platform in ${PLATFORMS}; do
    for arch in $(platform_archs "${platform}"); do
        build_botan "${platform}" "${arch}"
        build_rnp "${platform}" "${arch}"
    done
done

# Build one RNPFramework.framework per requested platform.
BUILD_DIR="${WORK_DIR}/source"
rm -rf "${BUILD_DIR}"
mkdir -p "${BUILD_DIR}"

SYMS="${BUILD_DIR}/exported_symbols"
# rnp ships a wildcard symbol list: export every _rnp_* symbol and nothing else.
# This keeps Botan/sexpp internals private while exposing the public FFI.
cp "${RNP_SRC}/src/lib/librnp.symbols" "${SYMS}"
if [[ ! -s "${SYMS}" ]]; then
    echo "Could not locate rnp symbol list; falling back to all symbols" >&2
    echo "*" > "${SYMS}"
fi

install_framework_headers() {
    local headers_dir="$1"
    local source_headers="$2"
    mkdir -p "${headers_dir}/rnp"
    cp "${source_headers}/rnp"/*.h "${headers_dir}/rnp/"

    # rnp's own headers do `#include <rnp/XXX.h>` internally. Those angled
    # includes can't resolve when this framework is imported as a binary
    # target (no -I points at our Headers/). Rewrite them to quoted includes
    # so they resolve relative to the headers' own directory.
    sed -i.bak -E 's/#(include|import) <rnp\/([^>]+)>/#\1 "\2"/g' "${headers_dir}/rnp/"*.h
    rm -f "${headers_dir}/rnp/"*.h.bak

    cat > "${headers_dir}/RNPFramework.h" <<EOF
#import <assert.h>
#import "rnp/rnp.h"
#import "rnp/rnp_err.h"
#import "rnp/rnp_export.h"
#import "rnp/rnp_ver.h"
EOF
}

write_framework_modulemap() {
    local modules_dir="$1"
    mkdir -p "${modules_dir}"
    cat > "${modules_dir}/module.modulemap" <<EOF
framework module RNPFramework {
    umbrella header "RNPFramework.h"
    export *
}
EOF
}

write_macos_info_plist() {
    local plist="$1"
    cat > "${plist}" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>RNPFramework</string>
    <key>CFBundleIdentifier</key>
    <string>com.rnpgp.RNPFramework</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>RNPFramework</string>
    <key>CFBundlePackageType</key>
    <string>FMWK</string>
    <key>CFBundleShortVersionString</key>
    <string>${RNP_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>1</string>
</dict>
</plist>
EOF
}

write_ios_info_plist() {
    local platform="$1"
    local plist="$2"
    local supported_platform
    local platform_name
    case "${platform}" in
        ios)
            supported_platform="iPhoneOS"
            platform_name="iphoneos"
            ;;
        iossimulator)
            supported_platform="iPhoneSimulator"
            platform_name="iphonesimulator"
            ;;
    esac
    local sdk_version
    sdk_version="$(platform_sdk_version "${platform}")"
    local sdk_name
    sdk_name="${platform_name}${sdk_version}"
    cat > "${plist}" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>RNPFramework</string>
    <key>CFBundleIdentifier</key>
    <string>com.rnpgp.RNPFramework</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>RNPFramework</string>
    <key>CFBundlePackageType</key>
    <string>FMWK</string>
    <key>CFBundleShortVersionString</key>
    <string>${RNP_VERSION}</string>
    <key>CFBundleSupportedPlatforms</key>
    <array>
        <string>${supported_platform}</string>
    </array>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>DTPlatformName</key>
    <string>${platform_name}</string>
    <key>DTPlatformVersion</key>
    <string>${sdk_version}</string>
    <key>DTSDKName</key>
    <string>${sdk_name}</string>
    <key>MinimumOSVersion</key>
    <string>${IOS_DEPLOYMENT_TARGET}</string>
</dict>
</plist>
EOF
}

build_platform_framework() {
    local platform="$1"
    local archs
    archs="$(platform_archs "${platform}")"
    local first_arch
    first_arch="$(echo "${archs}" | awk '{print $1}')"
    local headers_dir="${INSTALL_PREFIX}/rnp-${platform}-${first_arch}/include"
    rnp_version_from_headers "${headers_dir}"

    local platform_build_dir="${BUILD_DIR}/framework-${platform}"
    rm -rf "${platform_build_dir}"
    mkdir -p "${platform_build_dir}"

    local fw_dir="${platform_build_dir}/RNPFramework.framework"
    local fw_binary
    local fw_headers
    local fw_modules
    local fw_info_plist
    if [[ "${platform}" == "macos" ]]; then
        local versions="${fw_dir}/Versions/A"
        fw_binary="${versions}/RNPFramework"
        fw_headers="${versions}/Headers"
        fw_modules="${versions}/Modules"
        fw_info_plist="${versions}/Resources/Info.plist"
        mkdir -p "${fw_headers}" "${fw_modules}" "${versions}/Resources"
    else
        fw_binary="${fw_dir}/RNPFramework"
        fw_headers="${fw_dir}/Headers"
        fw_modules="${fw_dir}/Modules"
        fw_info_plist="${fw_dir}/Info.plist"
        mkdir -p "${fw_headers}" "${fw_modules}"
    fi

    install_framework_headers "${fw_headers}" "${headers_dir}"
    write_framework_modulemap "${fw_modules}"
    if [[ "${platform}" == "macos" ]]; then
        write_macos_info_plist "${fw_info_plist}"
    else
        write_ios_info_plist "${platform}" "${fw_info_plist}"
    fi

    if [[ "${platform}" == "macos" ]]; then
        # Combine per-arch static libs into fat libs, then link a single
        # universal dylib with one -arch flag per requested slice.
        local fat_dir="${WORK_DIR}/fat"
        rm -rf "${fat_dir}"
        mkdir -p "${fat_dir}"
        local inputs_rnp=()
        local inputs_sexpp=()
        local inputs_botan=()
        local arch_flags=""
        for arch in ${archs}; do
            local rnp_a="${INSTALL_PREFIX}/rnp-${platform}-${arch}/lib/librnp.a"
            local sexpp_a="${INSTALL_PREFIX}/rnp-${platform}-${arch}/lib/libsexpp.a"
            local botan_a="${INSTALL_PREFIX}/botan-${platform}-${arch}/lib/libbotan-3.a"
            for lib in "${rnp_a}" "${sexpp_a}" "${botan_a}"; do
                [[ -f "${lib}" ]] || { echo "Missing static lib: ${lib}" >&2; exit 1; }
            done
            inputs_rnp+=("${rnp_a}")
            inputs_sexpp+=("${sexpp_a}")
            inputs_botan+=("${botan_a}")
            arch_flags="${arch_flags} -arch ${arch}"
        done
        lipo -create "${inputs_rnp[@]}" -output "${fat_dir}/librnp.a"
        lipo -create "${inputs_sexpp[@]}" -output "${fat_dir}/libsexpp.a"
        lipo -create "${inputs_botan[@]}" -output "${fat_dir}/libbotan-3.a"
        # shellcheck disable=SC2086
        clang -dynamiclib \
            ${arch_flags} \
            -mmacosx-version-min="${MACOS_DEPLOYMENT_TARGET}" \
            -o "${fw_binary}" \
            -Wl,-all_load \
                "${fat_dir}/librnp.a" \
                "${fat_dir}/libsexpp.a" \
                "${fat_dir}/libbotan-3.a" \
            -lz -lbz2 -lc++ \
            -Wl,-dead_strip \
            -Wl,-exported_symbols_list,"${SYMS}" \
            -install_name "@rpath/RNPFramework.framework/Versions/A/RNPFramework"

        ln -sfn A "${fw_dir}/Versions/Current"
        ln -sfn Versions/Current/RNPFramework "${fw_dir}/RNPFramework"
        ln -sfn Versions/Current/Headers "${fw_dir}/Headers"
        ln -sfn Versions/Current/Modules "${fw_dir}/Modules"
        ln -sfn Versions/Current/Resources "${fw_dir}/Resources"
    else
        # iOS frameworks use the flat bundle layout. Link each arch thin and
        # lipo the resulting dylibs for a universal simulator slice.
        local sysroot
        sysroot="$(platform_sysroot "${platform}")"
        local thin_dir="${platform_build_dir}/thin"
        mkdir -p "${thin_dir}"
        local thin_binaries=()
        for arch in ${archs}; do
            local triple
            triple="$(platform_triple "${platform}" "${arch}")"
            local rnp_a="${INSTALL_PREFIX}/rnp-${platform}-${arch}/lib/librnp.a"
            local sexpp_a="${INSTALL_PREFIX}/rnp-${platform}-${arch}/lib/libsexpp.a"
            local botan_a="${INSTALL_PREFIX}/botan-${platform}-${arch}/lib/libbotan-3.a"
            for lib in "${rnp_a}" "${sexpp_a}" "${botan_a}"; do
                [[ -f "${lib}" ]] || { echo "Missing static lib: ${lib}" >&2; exit 1; }
            done
            local thin="${thin_dir}/RNPFramework-${arch}"
            clang -dynamiclib \
                -target "${triple}" \
                -isysroot "${sysroot}" \
                -o "${thin}" \
                -Wl,-all_load \
                    "${rnp_a}" \
                    "${sexpp_a}" \
                    "${botan_a}" \
                -lz -lbz2 -lc++ \
                -Wl,-dead_strip \
                -Wl,-exported_symbols_list,"${SYMS}" \
                -install_name "@rpath/RNPFramework.framework/RNPFramework"
            thin_binaries+=("${thin}")
        done
        if [[ ${#thin_binaries[@]} -eq 1 ]]; then
            cp "${thin_binaries[0]}" "${fw_binary}"
        else
            lipo -create "${thin_binaries[@]}" -output "${fw_binary}"
        fi
    fi

    if [[ -n "${SIGN_IDENTITY}" ]]; then
        codesign --sign "${SIGN_IDENTITY}" --force --timestamp=none "${fw_dir}"
    else
        codesign --sign - --force "${fw_dir}"
    fi
}

XCFRAMEWORK_INPUTS=()
for platform in ${PLATFORMS}; do
    build_platform_framework "${platform}"
    XCFRAMEWORK_INPUTS+=("-framework" "${BUILD_DIR}/framework-${platform}/RNPFramework.framework")
done

rm -rf "${OUT_DIR}"
xcodebuild -create-xcframework "${XCFRAMEWORK_INPUTS[@]}" -output "${OUT_DIR}"

# Generate pkg-config file pointing at the macOS slice when one was built
# (falling back to the first slice for an iOS-only build).
PC_SLICE=""
for candidate in "${OUT_DIR}"/macos-*/RNPFramework.framework; do
    if [[ -d "${candidate}" ]]; then
        PC_SLICE="${candidate}"
        break
    fi
done
if [[ -z "${PC_SLICE}" ]]; then
    for candidate in "${OUT_DIR}"/*/RNPFramework.framework; do
        if [[ -d "${candidate}" ]]; then
            PC_SLICE="${candidate}"
            break
        fi
    done
fi
if [[ -z "${PC_SLICE}" ]]; then
    echo "ERROR: no RNPFramework.framework slice found in ${OUT_DIR}" >&2
    exit 1
fi
FRAMEWORK_DIR="$(dirname "${PC_SLICE}")"
SLICE_NAME="$(basename "${FRAMEWORK_DIR}")"
cat > "${REPO_ROOT}/Vendor/pkgconfig/librnp.pc" <<EOF
prefix=\${pcfiledir}/../RNPFramework.xcframework/${SLICE_NAME}/RNPFramework.framework
exec_prefix=\${prefix}
libdir=\${prefix}
includedir=\${prefix}/Headers

Name: rnp
Description: RNPFramework vendored for RnpMail
Version: ${RNP_VERSION}
Libs: -F\${pcfiledir}/../RNPFramework.xcframework/${SLICE_NAME} -framework RNPFramework
Cflags: -I\${includedir}
EOF

echo "Wrote ${OUT_DIR}"
echo "Wrote ${REPO_ROOT}/Vendor/pkgconfig/librnp.pc"

# Smoke-test: every requested platform slice must be present with the
# expected platform metadata and must export the public rnp symbols.
python3 - "${OUT_DIR}/Info.plist" "${OUT_DIR}" "${PLATFORMS}" \
    "${MACOS_ARCHS}" "${IOS_ARCHS}" "${IOS_SIM_ARCHS}" "${IOS_DEPLOYMENT_TARGET}" <<'PY'
import os
import plistlib
import sys

info_path, out_dir, platforms, macos_archs, ios_archs, ios_sim_archs, ios_deploy = sys.argv[1:8]

with open(info_path, "rb") as f:
    info = plistlib.load(f)

expected = {}
for platform in platforms.split():
    if platform == "macos":
        expected[("macos", None)] = set(macos_archs.split())
    elif platform == "ios":
        expected[("ios", None)] = set(ios_archs.split())
    elif platform == "iossimulator":
        expected[("ios", "simulator")] = set(ios_sim_archs.split())

actual = {}
libraries = info.get("AvailableLibraries", [])
for lib in libraries:
    key = (lib.get("SupportedPlatform"), lib.get("SupportedPlatformVariant"))
    actual[key] = set(lib.get("SupportedArchitectures", []))
    identifier = lib.get("LibraryIdentifier", "")
    library_path = lib.get("LibraryPath", "")
    framework_dir = os.path.join(out_dir, identifier, library_path)
    if not os.path.isdir(framework_dir):
        sys.exit(f"ERROR: xcframework slice directory missing: {framework_dir}")
    if key[0] == "ios":
        slice_plist = os.path.join(framework_dir, "Info.plist")
        if not os.path.isfile(slice_plist):
            sys.exit(f"ERROR: iOS slice has no Info.plist: {slice_plist}")
        with open(slice_plist, "rb") as f:
            slice_info = plistlib.load(f)
        want = "iPhoneSimulator" if key[1] == "simulator" else "iPhoneOS"
        got = slice_info.get("CFBundleSupportedPlatforms")
        if got != [want]:
            sys.exit(f"ERROR: {identifier} CFBundleSupportedPlatforms={got!r}, expected [{want!r}]")
        if slice_info.get("MinimumOSVersion") != ios_deploy:
            sys.exit(
                f"ERROR: {identifier} MinimumOSVersion={slice_info.get('MinimumOSVersion')!r}, "
                f"expected {ios_deploy!r}"
            )
    else:
        slice_plist = os.path.join(framework_dir, "Versions/A/Resources/Info.plist")
        if not os.path.isfile(slice_plist):
            sys.exit(f"ERROR: macOS slice has no Info.plist: {slice_plist}")

if actual != expected:
    sys.exit(
        f"ERROR: xcframework platform/architecture mismatch: expected {expected}, got {actual}"
    )
PY

for platform in ${PLATFORMS}; do
    SLICE_DIR=""
    case "${platform}" in
        macos)
            for candidate in "${OUT_DIR}"/macos-*/RNPFramework.framework; do
                if [[ -d "${candidate}" ]]; then
                    SLICE_DIR="${candidate}"
                    break
                fi
            done
            ;;
        ios)
            for candidate in "${OUT_DIR}"/ios-*/RNPFramework.framework; do
                if [[ -d "${candidate}" ]]; then
                    case "$(basename "$(dirname "${candidate}")")" in
                        *-simulator) continue ;;
                        *) SLICE_DIR="${candidate}"; break ;;
                    esac
                fi
            done
            ;;
        iossimulator)
            for candidate in "${OUT_DIR}"/ios-*-simulator/RNPFramework.framework; do
                if [[ -d "${candidate}" ]]; then
                    SLICE_DIR="${candidate}"
                    break
                fi
            done
            ;;
    esac
    if [[ -z "${SLICE_DIR}" ]]; then
        echo "ERROR: xcframework is missing the ${platform} slice" >&2
        exit 1
    fi

    # Dump the symbol table once: piping nm into grep -q under pipefail turns
    # the early exit of grep into SIGPIPE for nm, which reports a false
    # negative for symbols near the end of the table.
    FRAMEWORK_SYMS="${BUILD_DIR}/framework-symbols-${platform}"
    nm -g "${SLICE_DIR}/RNPFramework" > "${FRAMEWORK_SYMS}" 2>/dev/null || true

    for sym in _rnp_ffi_create _rnp_supports_feature \
               _rnp_backup_archive_create _rnp_backup_archive_load \
               _rnp_entropy_encode_human_readable _rnp_entropy_decode_human_readable \
               _rnp_entropy_encoding_validate _rnp_op_verify_set_output_limit \
               _rnp_signature_subpacket_count; do
        if ! grep -q "T ${sym}\$" "${FRAMEWORK_SYMS}"; then
            echo "ERROR: ${platform} framework does not export ${sym#_}" >&2
            exit 1
        fi
    done
done

# Smoke-test: the post-quantum composites must be compiled in. ENABLE_PQC
# and ENABLE_CRYPTO_REFRESH are passed on purpose; librnp silently turns
# them off again when the Botan build lacks the FIPS 203/204/205 modules,
# which would ship a framework without the algorithms the catalog
# advertises. The CMake cache records the outcome, so assert on it.
for platform in ${PLATFORMS}; do
    for arch in $(platform_archs "${platform}"); do
        cache="${INSTALL_PREFIX}/rnp-${platform}-${arch}/rnp-build-cache.txt"
        if [[ ! -f "${cache}" ]]; then
            echo "ERROR: no CMake cache recorded for librnp ${platform}-${arch}" >&2
            exit 1
        fi
        for opt in ENABLE_PQC ENABLE_CRYPTO_REFRESH ENABLE_BRAINPOOL; do
            # The cache stores these as STRING, so the value keeps the spelling
            # CMake was given ("On") rather than a normalized "ON".
            value="$(sed -n "s/^${opt}:[A-Z]*=\(.*\)$/\1/p" "${cache}" | head -n1)"
            lowered="$(printf '%s' "${value}" | tr '[:upper:]' '[:lower:]')"
            case "${lowered}" in
                on | true | yes | 1) ;;
                *)
                    echo "ERROR: librnp ${platform}-${arch} was configured with ${opt}=${value:-unset};" \
                         "the Botan build is missing the post-quantum modules" >&2
                    exit 1
                    ;;
            esac
        done
    done
done

BUILT_SLICES=""
for platform in ${PLATFORMS}; do
    for arch in $(platform_archs "${platform}"); do
        BUILT_SLICES="${BUILT_SLICES} ${platform}-${arch}"
    done
done
echo "librnp ${RNP_VERSION} (ref ${RNP_REF}) with slices:${BUILT_SLICES}"
