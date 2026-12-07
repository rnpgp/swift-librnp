#!/bin/bash
# scripts/build-rnp-framework.sh
set -euo pipefail

# librnp sources. The default is the rnpgp/rnp main commit this package
# currently tracks; changing this one line to v0.19.0-rc.1 (and then the
# final v0.19.0 tag) moves the framework to the release.
RNP_REF="${RNP_REF:-e0583b6b07e82a76c5e7daa0e6d09f108f676e3f}"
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
# Space-separated slice list. The default is the universal framework;
# "arm64" alone builds a single slice for a local check.
ARCHS="${ARCHS:-arm64 x86_64}"
BUILD_JOBS="${BUILD_JOBS:-$(sysctl -n hw.ncpu)}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
OUT_DIR="${OUT_DIR:-${REPO_ROOT}/Vendor/RNPFramework.xcframework}"
WORK_DIR="${WORK_DIR:-${REPO_ROOT}/.build/framework-work}"
SIGN_IDENTITY="${SIGN_IDENTITY:-}"            # optional, e.g. "Developer ID Application: ..."
USE_PREFIX="${USE_PREFIX:-}"                  # optional fast path: local prefix with prebuilt static libs

mkdir -p "${WORK_DIR}"
mkdir -p "${REPO_ROOT}/Vendor/pkgconfig"

# Resolve both to physical paths. `xcodebuild -create-xcframework` compares
# the framework binary's path against the framework's own path, and on
# macOS /tmp is a symlink to /private/tmp, so a symlinked work directory
# makes the two disagree and the command fails.
WORK_DIR="$(cd "${WORK_DIR}" && pwd -P)"
mkdir -p "${OUT_DIR}"
OUT_DIR="$(cd "${OUT_DIR}" && pwd -P)"

if [[ -z "${ARCHS// /}" ]]; then
    echo "ARCHS must name at least one slice, e.g. ARCHS=arm64" >&2
    exit 1
fi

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
# Fast path: assemble a framework from a local prefix (dev only).
# Expected layout:
#   <prefix>/include/rnp/*.h   (public + generated headers)
#   <prefix>/lib/librnp.a      (static rnp)
#   <prefix>/src/libsexpp/libsexpp.a  (or lib/libsexpp.a)
# plus a static Botan library.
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
        -mmacosx-version-min=12.0 \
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
# Full source build (fresh-clone path). Downloads tarballs, builds
# universal arm64+x86_64 static libraries, combines into one dylib.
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

# Build Botan static for each arch
build_botan() {
    local arch="$1"
    local build="${BOTAN_SRC}/build-${arch}"
    local prefix="${INSTALL_PREFIX}/botan-${arch}"
    if [[ -f "${prefix}/lib/libbotan-3.a" ]]; then
        echo "Botan ${arch} already built; skipping"
        return
    fi
    rm -rf "${build}" "${prefix}"
    mkdir -p "${build}"

    local extra_cxxflags="-mmacosx-version-min=12.0"
    local extra_ldflags="-mmacosx-version-min=12.0"
    local cc_bin="clang"
    local cxx_bin="clang++"

    if [[ "${arch}" == "x86_64" ]]; then
        # On Apple Silicon we are building a cross-arch static library. Botan's
        # compiler probe defaults to the host (arm64), so inject -arch x86_64
        # via wrapper scripts that configure.py uses for both probing and
        # compilation.
        extra_cxxflags="-arch x86_64 -mmacosx-version-min=12.0"
        extra_ldflags="-arch x86_64 -mmacosx-version-min=12.0"
        local wrap_dir="${WORK_DIR}/clang-wrap-${arch}"
        rm -rf "${wrap_dir}"
        mkdir -p "${wrap_dir}"
        cc_bin="${wrap_dir}/clang"
        cxx_bin="${wrap_dir}/clang++"
        cat > "${cc_bin}" <<EOF
#!/bin/sh
exec /usr/bin/clang -arch x86_64 -mmacosx-version-min=12.0 "\$@"
EOF
        cat > "${cxx_bin}" <<EOF
#!/bin/sh
exec /usr/bin/clang++ -arch x86_64 -mmacosx-version-min=12.0 "\$@"
EOF
        chmod +x "${cc_bin}" "${cxx_bin}"
    fi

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
        --os=macos \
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
build_rnp() {
    local arch="$1"
    local build="${RNP_SRC}/build-${arch}"
    local prefix="${INSTALL_PREFIX}/rnp-${arch}"
    if [[ -f "${prefix}/lib/librnp.a" ]]; then
        echo "rnp ${arch} already built; skipping"
        return
    fi
    rm -rf "${build}" "${prefix}"
    cmake -S "${RNP_SRC}" -B "${build}" \
        -DCMAKE_INSTALL_PREFIX="${prefix}" \
        -DCMAKE_OSX_ARCHITECTURES="${arch}" \
        -DCMAKE_OSX_DEPLOYMENT_TARGET=12.0 \
        -DCMAKE_C_VISIBILITY_PRESET=default \
        -DCMAKE_CXX_VISIBILITY_PRESET=default \
        -DCRYPTO_BACKEND=botan3 \
        -DBUILD_SHARED_LIBS=OFF \
        -DBUILD_TESTING=OFF \
        -DENABLE_PQC=On \
        -DENABLE_CRYPTO_REFRESH=On \
        -DCMAKE_PREFIX_PATH="${INSTALL_PREFIX}/botan-${arch}"
    cmake --build "${build}" -j"${BUILD_JOBS}"
    cmake --install "${build}"
    # Keep the configure outcome with the install prefix: the source tree,
    # and with it the build directory, is wiped on the next run, but the
    # feature check at the end of the script has to survive that.
    cp "${build}/CMakeCache.txt" "${prefix}/rnp-build-cache.txt"
}

for arch in ${ARCHS}; do
    build_botan "${arch}"
    build_rnp "${arch}"
done

# Combine per-arch static libs into fat libs
FAT_DIR="${WORK_DIR}/fat"
mkdir -p "${FAT_DIR}"

# Collect one input per requested slice, then lipo them together. With a
# single slice lipo -create still produces a usable thin archive.
make_fat() {
    local librel="$1" output="$2"
    local inputs=()
    for arch in ${ARCHS}; do
        local one="${INSTALL_PREFIX}/${librel//ARCH/${arch}}"
        [[ -f "${one}" ]] || { echo "Missing static lib: ${one}" >&2; exit 1; }
        inputs+=("${one}")
    done
    lipo -create "${inputs[@]}" -output "${FAT_DIR}/${output}"
}

make_fat "rnp-ARCH/lib/librnp.a" "librnp.a"
make_fat "rnp-ARCH/lib/libsexpp.a" "libsexpp.a"
make_fat "botan-ARCH/lib/libbotan-3.a" "libbotan-3.a"

# Use the first slice's headers (same content for every arch)
HEADERS_DIR="${INSTALL_PREFIX}/rnp-$(echo ${ARCHS} | awk '{print $1}')/include"
rnp_version_from_headers "${HEADERS_DIR}"

# Build universal framework using the same logic as the fast path,
# but with -arch arm64 -arch x86_64.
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

# One -arch flag per requested slice.
ARCH_FLAGS=""
for arch in ${ARCHS}; do
    ARCH_FLAGS="${ARCH_FLAGS} -arch ${arch}"
done
# shellcheck disable=SC2086
clang -dynamiclib \
    ${ARCH_FLAGS} \
    -mmacosx-version-min=12.0 \
    -o "${VERSIONS}/RNPFramework" \
    -Wl,-all_load \
        "${FAT_DIR}/librnp.a" \
        "${FAT_DIR}/libsexpp.a" \
        "${FAT_DIR}/libbotan-3.a" \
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

# Smoke-test: the framework must export the public rnp symbols. Dump the
# symbol table once: piping nm into grep -q under pipefail turns the early
# exit of grep into SIGPIPE for nm, which reports a false negative for
# symbols near the end of the table.
FRAMEWORK_SYMS="${BUILD_DIR}/framework-symbols"
nm -g "${SLICE_DIR}/RNPFramework" > "${FRAMEWORK_SYMS}" 2>/dev/null || true

if ! grep -q "T _rnp_ffi_create" "${FRAMEWORK_SYMS}"; then
    echo "ERROR: framework does not appear to export rnp symbols" >&2
    exit 1
fi

# Smoke-test: the post-quantum composites must be compiled in. ENABLE_PQC
# and ENABLE_CRYPTO_REFRESH are passed on purpose; librnp silently turns
# them off again when the Botan build lacks the FIPS 203/204/205 modules,
# which would ship a framework without the algorithms the catalog
# advertises. The CMake cache records the outcome, so assert on it.
for arch in ${ARCHS}; do
    cache="${INSTALL_PREFIX}/rnp-${arch}/rnp-build-cache.txt"
    if [[ ! -f "${cache}" ]]; then
        echo "ERROR: no CMake cache recorded for librnp ${arch}" >&2
        exit 1
    fi
    for opt in ENABLE_PQC ENABLE_CRYPTO_REFRESH ENABLE_BRAINPOOL; do
        # The cache stores these as STRING, so the value keeps the spelling
        # CMake was given ("On") rather than a normalized "ON".
        value="$(sed -n "s/^${opt}:[A-Z]*=\(.*\)$/\1/p" "${cache}" | head -n1)"
        lowered="$(printf '%s' "${value}" | tr '[:upper:]' '[:lower:]')"
        case "${lowered}" in
            on|true|yes|1) ;;
            *)
                echo "ERROR: librnp ${arch} was configured with ${opt}=${value:-unset};" \
                     "the Botan build is missing the post-quantum modules" >&2
                exit 1
                ;;
        esac
    done
done
if ! grep -q "T _rnp_supports_feature" "${FRAMEWORK_SYMS}"; then
    echo "ERROR: framework does not export rnp_supports_feature" >&2
    exit 1
fi
# Smoke-test: the C API added in librnp 0.19.0 must be present. The vendored
# rnp.h declares these; if a future librnp drops one, the package's own
# declarations would be a lie.
for sym in _rnp_backup_archive_create _rnp_backup_archive_load \
           _rnp_entropy_encode_human_readable _rnp_entropy_decode_human_readable \
           _rnp_entropy_encoding_validate _rnp_op_verify_set_output_limit \
           _rnp_signature_subpacket_count; do
    if ! grep -q "T ${sym}\$" "${FRAMEWORK_SYMS}"; then
        echo "ERROR: framework does not export ${sym#_}" >&2
        exit 1
    fi
done
echo "librnp ${RNP_VERSION} (ref ${RNP_REF}) with slices: ${ARCHS}"
