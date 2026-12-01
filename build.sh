#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 DioEgizio
#
# SPDX-License-Identifier: BSD-2-Clause

set -e

QT_VERSION="6.12.1"
QT_MINOR="6.12"
QT_TAR="qt-everywhere-src-6.12.1"
QT_SHA256="cedb7a6dd4aec5d1c9d03df46028a523c9a274869528a6f3041667f47d14966f"
SSL_SHA256="809c73022dfbda5dc7c6c6908cb838d59cbbace61c02f4e6b5cbf0b3c456ca03"
SSL_VERSION="3.5.10"
MACOS_DEPLOYMENT_TARGET="13.0"
export QTBUILD_DIR="$(pwd)"
cd "$QTBUILD_DIR"
OPENSSL_DIR="$QTBUILD_DIR/openssl"


usage() {
    cat <<EOF
Usage: $0 [options]

Options:
  --no-openssl      Do not build OpenSSL (built by default on Linux and macOS)
  --preset=NAME     Build preset (Linux, Linux-aarch64, macOS,
                    Windows-MSVC, Windows-MSVC-arm64, Windows-MinGW-w64)
  -h, --help        Show this help
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --no-openssl)
            OPENSSL=false
            ;;
        --preset=*)
            PRESET="${1#*=}"
            if [ -z "$PRESET" ]; then
                echo "error: --preset requires a value (e.g. --preset=Linux)" >&2
                exit 1
            fi
            ;;
        --preset)
            echo "error: use --preset=NAME (e.g. --preset=Linux)" >&2
            exit 1
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "error: unknown option: $1" >&2
            usage >&2
            exit 1
            ;;
    esac
    shift
done

if [ -z "$PRESET" ]; then
    echo "error: --preset is required (e.g. --preset=Linux)" >&2
    usage >&2
    exit 1
fi

# only enable openssl by default on linux and mac
# why?
# qt on macos by default relies on secure transport that is deprecated. Apple could remove it at any moment and it doesn't support tls 1.3. let's just use openssl
# openssl versions can change between distro versions and bundling libssl/libcrypto in the tarball creates its own set of problems. Let's just static link it
case "$PRESET" in
    Linux|Linux-aarch64|macOS)
        OPENSSL="${OPENSSL:-true}"
        ;;
    Windows-MSVC|Windows-MSVC-arm64|Windows-MinGW-w64)
        OPENSSL="${OPENSSL:-false}"
        ;;
    *)
        echo "error: unknown preset: $PRESET" >&2
        usage >&2
        exit 1
        ;;
esac

if [ "$OPENSSL" = true ]; then
    case "$PRESET" in
        Linux|Linux-aarch64) OPENSSL_PREFIX="$OPENSSL_DIR" ;;
        macOS) OPENSSL_PREFIX="$OPENSSL_DIR/universal" ;;
        *)
            echo "error: OpenSSL is only supported for Linux and macOS presets" >&2
            exit 1
            ;;
    esac

    if [ -f "$OPENSSL_PREFIX/lib/libssl.a" ] && [ -f "$OPENSSL_PREFIX/lib/libcrypto.a" ] && [ -f "$OPENSSL_PREFIX/include/openssl/ssl.h" ]; then
        echo "Found existing OpenSSL build in $OPENSSL_PREFIX, skipping"
    else
        if [ ! -d "openssl-$SSL_VERSION" ]; then
            echo "Downloading OpenSSL $SSL_VERSION"
            curl -fLO "https://www.openssl.org/source/openssl-$SSL_VERSION.tar.gz"
            printf "%s  %s\n" "$SSL_SHA256" "openssl-$SSL_VERSION.tar.gz" | sha256sum -c -
            tar -xzf "openssl-$SSL_VERSION.tar.gz"
        fi

        case "$PRESET" in
            Linux|Linux-aarch64)
                echo "Configuring, building and installing OpenSSL for $PRESET"
                (
                    cd "openssl-$SSL_VERSION"
                    mkdir -p build
                    cd build
                    perl ../Configure no-shared no-tests no-docs no-module no-apps -fPIC --prefix="$OPENSSL_DIR" --openssldir="$OPENSSL_DIR/ssl" --libdir=lib --release
                    make -j"$(nproc)"
                    make install_sw
                )
                ;;

            macOS)
                echo "Patching OpenSSL"
                # workaround, see https://qt-project.atlassian.net/browse/QTBUG-141933
                git apply --whitespace=nowarn --directory="openssl-$SSL_VERSION" "$QTBUILD_DIR/patches/openssl/0001-remove-x86_64-cpuid-setup-constructor.patch"

                echo "Configuring, building and installing OpenSSL for macOS (x86_64)"
                #these are ran in subshells for simplicity
                (
                    cd "openssl-$SSL_VERSION"
                    mkdir -p intelbuild
                    cd intelbuild
                    perl ../Configure darwin64-x86_64 no-shared no-tests no-docs no-module no-apps --prefix="$OPENSSL_DIR/x86_64" --openssldir="$OPENSSL_DIR/x86_64/ssl" --libdir=lib --release -mmacosx-version-min="$MACOS_DEPLOYMENT_TARGET"
                    make -j"$(sysctl -n hw.ncpu)"
                    make install_sw
                )

                echo "Configuring, building and installing OpenSSL for macOS (arm64)"
                (
                    cd "openssl-$SSL_VERSION"
                    mkdir -p applebuild
                    cd applebuild
                    perl ../Configure darwin64-arm64 no-shared no-tests no-docs no-module no-apps --prefix="$OPENSSL_DIR/arm64" --openssldir="$OPENSSL_DIR/arm64/ssl" --libdir=lib --release -mmacosx-version-min="$MACOS_DEPLOYMENT_TARGET"
                    make -j"$(sysctl -n hw.ncpu)"
                    make install_sw
                )

                echo "Creating universal OpenSSL libraries"
                rm -rf "$OPENSSL_DIR/universal"
                cp -R "$OPENSSL_DIR/arm64" "$OPENSSL_DIR/universal"
                for lib in "$OPENSSL_DIR"/universal/lib/*.a; do
                    name=$(basename "$lib")
                    lipo -create -output "$lib.lipo" "$lib" "$OPENSSL_DIR/x86_64/lib/$name"
                    mv "$lib.lipo" "$lib"
                done
                ;;
        esac
    fi
fi

cd "$QTBUILD_DIR"
#*always* redownload qt
#if it's already downloaded it can be corrupted/have different patches applied
echo "Downloading Qt version $QT_VERSION"
curl -fLO "https://download.qt.io/official_releases/qt/$QT_MINOR/$QT_VERSION/single/$QT_TAR.tar.xz"
printf "%s  %s\n" "$QT_SHA256" "$QT_TAR.tar.xz" | sha256sum -c -
rm -rf "$QT_TAR"
tar -xf "$QT_TAR.tar.xz"
echo "Patching Qt"
if [ -d "$QTBUILD_DIR/patches" ]; then
  find "$QTBUILD_DIR/patches" -type f \( -name '*.patch' -o -name '*.diff' \) | sort | while IFS= read -r p; do
    m=$(basename "$(dirname "$p")")
    if [ -d "$QT_TAR/$m" ]; then
      echo "Applying $p to $m"
      git apply --whitespace=nowarn --directory="$QT_TAR/$m" "$p"
    fi
  done
fi
cd "$QT_TAR"
mkdir -p build ../qt
cd build

echo "Configuring, building and installing Qt for $PRESET"

configure_cmd=(../configure)
configure_args=(
    -prefix ../../qt/ -release -opensource -confirm-license
    -nomake examples -nomake tests
    -qt-zlib -qt-libpng -qt-libjpeg -qt-freetype -qt-pcre -qt-harfbuzz
    -qt-tiff -qt-webp -qt-sqlite -qt-doubleconversion
)
cmake_args=()

case "$PRESET" in
    Linux|Linux-aarch64)
        configure_args+=(
            -submodules qtbase,qtimageformats,qtnetworkauth,qtsvg,qtwayland
            -skip qtdeclarative -feature-wayland-client -no-feature-wayland-server
        )
        ;;
    macOS)
        configure_args+=(-submodules qtbase,qtimageformats,qtnetworkauth,qtsvg)
        cmake_args+=(
            -DCMAKE_OSX_ARCHITECTURES="x86_64;arm64"
            -DCMAKE_OSX_DEPLOYMENT_TARGET="$MACOS_DEPLOYMENT_TARGET"
        )
        ;;
    Windows-MSVC|Windows-MSVC-arm64|Windows-MinGW-w64)
        configure_cmd=(cmd //c "..\\configure.bat")
        configure_args+=(
            -submodules qtbase,qtimageformats,qtnetworkauth,qtsvg
            -no-openssl -schannel -feature-cpp-winrt
        )
        ;;
    *)
        echo "error: unknown preset: $PRESET" >&2
        exit 1
        ;;
esac

if [ "$OPENSSL" = true ]; then
    configure_args+=(-openssl-linked)
    cmake_args+=(
        -DOPENSSL_ROOT_DIR="$OPENSSL_PREFIX"
        -DOPENSSL_INCLUDE_DIR="$OPENSSL_PREFIX/include"
        -DOPENSSL_SSL_LIBRARY="$OPENSSL_PREFIX/lib/libssl.a"
        -DOPENSSL_CRYPTO_LIBRARY="$OPENSSL_PREFIX/lib/libcrypto.a"
        -DOPENSSL_USE_STATIC_LIBS=ON
    )
fi

if [ ${#cmake_args[@]} -gt 0 ]; then
    "${configure_cmd[@]}" "${configure_args[@]}" -- "${cmake_args[@]}"
else
    "${configure_cmd[@]}" "${configure_args[@]}"
fi

cmake --build .
cmake --install .
