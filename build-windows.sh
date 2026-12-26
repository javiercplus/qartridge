#!/bin/sh
# Cross-compile Qartridge for Windows x86_64 with clang + MSVC sysroot,
# copy the Qt runtime next to the executable, and package it as a zip.
#
# Dependencies (Arch Linux):
#   pacman -S --needed clang lld llvm cmake ninja qt6-base qt6-tools p7zip git wine
#
# By default the script expects:
#   ~/windows-msvc-sysroot  (trcrsired/windows-msvc-sysroot, x86_64 files)
#   ~/Qt/$QTVER/msvc2022_64 (Qt for Windows, msvc2022_64)
# Run with --setup to download/extract the sysroot and Qt if they are missing.
#
# Optional environment overrides:
#   QTVER, QTDIR, SYSROOT, WIN_SHIMS, BUILD_DIR, DIST_DIR, QT_HOST_PATH, QT_MIRROR

set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)

QTVER=${QTVER:-6.12.1}
QTDIR=${QTDIR:-"$HOME/Qt/$QTVER/msvc2022_64"}
SYSROOT=${SYSROOT:-"$HOME/windows-msvc-sysroot"}
SHIMS=${WIN_SHIMS:-"$HOME/win-shims"}
BUILD_DIR=${BUILD_DIR:-"$ROOT/build-win"}
DIST_DIR=${DIST_DIR:-"$ROOT/dist"}
QT_HOST_PATH=${QT_HOST_PATH:-/usr}
QT_MIRROR=${QT_MIRROR:-https://download.qt.io}
QT_TRIPLE=x86_64-unknown-windows-msvc
QT_TARGET=win64_msvc2022_64
QT_ARCH=msvc2022_64
QT_NODOT=$(printf '%s' "$QTVER" | tr -d '.')

SETUP=0
case "${1:-}" in
	--setup) SETUP=1 ;;
	"") ;;
	-h|--help)
		cat <<EOF
Usage: $(basename "$0") [--setup]

Builds Windows x86_64 Qartridge into $BUILD_DIR and writes
$DIST_DIR/qartridge-<version>-windows-x64.zip.

  --setup   also download the MSVC sysroot and Qt for Windows if missing
EOF
		exit 0 ;;
	*)
		printf 'error: unknown option: %s\n' "$1" >&2
		exit 2 ;;
esac

die()
{
	printf 'error: %s\n' "$*" >&2
	exit 1
}

SEVENZIP=
for z in 7zz 7z 7za; do
	if command -v "$z" >/dev/null 2>&1; then
		SEVENZIP=$z
		break
	fi
done

fetch()
{
	# fetch <url> <output>
	if command -v curl >/dev/null 2>&1; then
		curl -L --fail --retry 3 --silent --show-error -o "$2" "$1"
	elif command -v wget >/dev/null 2>&1; then
		wget -q -O "$2" "$1"
	else
		die "curl or wget is required to download $1"
	fi
}

if [ "$SETUP" -eq 1 ]; then
	if [ ! -f "$SYSROOT/include/windows.h" ]; then
		command -v git >/dev/null 2>&1 || die "git is required for --setup"
		printf '==> Cloning MSVC sysroot x86_64 into %s\n' "$SYSROOT"
		rm -rf "$SYSROOT"
		git clone --depth 1 --filter=blob:none --no-checkout \
			https://github.com/trcrsired/windows-msvc-sysroot "$SYSROOT"
		git -C "$SYSROOT" sparse-checkout init --cone
		git -C "$SYSROOT" sparse-checkout set include lib/$QT_TRIPLE bin/$QT_TRIPLE share
		git -C "$SYSROOT" checkout main
	fi

	if [ ! -f "$QTDIR/lib/cmake/Qt6/Qt6Config.cmake" ]; then
		[ -n "$SEVENZIP" ] || die "7z (p7zip/7zip) is required for --setup"
		printf '==> Downloading Qt %s (%s) into %s\n' "$QTVER" "$QT_TARGET" "$QTDIR"
		repo="$QT_MIRROR/online/qtsdkrepository/windows_x86/desktop/qt6_$QT_NODOT/qt6_${QT_NODOT}_$QT_ARCH"
		pkg="qt.qt6.$QT_NODOT.$QT_TARGET"
		tmp=$(mktemp -d)
		trap 'rm -rf "$tmp"' EXIT
		fetch "$repo/Updates.xml" "$tmp/Updates.xml"
		awk -v pkg="$pkg" '
			/<PackageUpdate>/ { inpkg = 0 }
			$0 ~ "<Name>" pkg "</Name>" { inpkg = 1 }
			inpkg && /<Version>/ {
				line = $0
				sub(/.*<Version>/, "", line)
				sub(/<\/Version>.*/, "", line)
				ver = line
			}
			inpkg && /<DownloadableArchives>/ {
				line = $0
				sub(/.*<DownloadableArchives>/, "", line)
				sub(/<\/DownloadableArchives>.*/, "", line)
				print ver
				print line
				exit
			}
		' "$tmp/Updates.xml" > "$tmp/meta" || die "could not parse Qt repository metadata"
		[ "$(wc -l < "$tmp/meta")" -eq 2 ] || die "Qt package $pkg not found in repository metadata"
		pkgver=$(sed -n '1p' "$tmp/meta")
		archives=$(sed -n '2p' "$tmp/meta" | tr ',' '\n' | sed 's/^ *//; s/ *$//')
		mkdir -p "$QTDIR"
		for archive in $archives; do
			[ -n "$archive" ] || continue
			printf '  - %s\n' "$archive"
			fetch "$repo/$pkg/${pkgver}${archive}" "$tmp/$archive"
			"$SEVENZIP" x -y -o"$QTDIR" "$tmp/$archive" >/dev/null
		done
	fi
fi

for tool in clang clang++ llvm-rc lld-link llvm-ar llvm-ranlib cmake ninja; do
	command -v "$tool" >/dev/null 2>&1 || die "missing '$tool'; on Arch run: pacman -S --needed clang lld llvm cmake ninja qt6-base qt6-tools p7zip"
done
[ -f "$SYSROOT/include/windows.h" ] || die "MSVC sysroot not found at $SYSROOT (run with --setup)"
[ -f "$QTDIR/lib/cmake/Qt6/Qt6Config.cmake" ] || die "Qt for Windows not found at $QTDIR (run with --setup)"

if [ ! -f "$SHIMS/GL/gl.h" ]; then
	glh=$(find -L "$SYSROOT/include" -ipath '*/gl/gl.h' | head -n 1)
	[ -n "$glh" ] || die "GL/gl.h not found in $SYSROOT/include"
	mkdir -p "$SHIMS/GL"
	ln -sf "$glh" "$SHIMS/GL/gl.h"
fi

rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR"

TOOLCHAIN="$BUILD_DIR/win-msvc.cmake"
cat > "$TOOLCHAIN" <<EOF
set(CMAKE_SYSTEM_NAME Windows)
set(CMAKE_SYSTEM_PROCESSOR AMD64)

set(CMAKE_C_COMPILER clang)
set(CMAKE_CXX_COMPILER clang++)
set(CMAKE_C_COMPILER_TARGET $QT_TRIPLE)
set(CMAKE_CXX_COMPILER_TARGET $QT_TRIPLE)
set(CMAKE_RC_COMPILER llvm-rc)
set(CMAKE_LINKER lld-link)
set(CMAKE_AR llvm-ar)
set(CMAKE_RANLIB llvm-ranlib)

set(CMAKE_C_FLAGS_INIT "-I$SYSROOT/include -I$SHIMS")
set(CMAKE_CXX_FLAGS_INIT "-I$SYSROOT/include -I$SYSROOT/include/c++/msvcstl -I$SHIMS")
set(CMAKE_EXE_LINKER_FLAGS_INIT "-fuse-ld=lld -L$SYSROOT/lib/$QT_TRIPLE")
set(CMAKE_SHARED_LINKER_FLAGS_INIT "-fuse-ld=lld -L$SYSROOT/lib/$QT_TRIPLE")
set(CMAKE_MODULE_LINKER_FLAGS_INIT "-fuse-ld=lld -L$SYSROOT/lib/$QT_TRIPLE")
EOF

printf '==> Configuring\n'
cmake -S "$ROOT" -B "$BUILD_DIR" -G Ninja \
	-DCMAKE_TOOLCHAIN_FILE="$TOOLCHAIN" \
	-DCMAKE_BUILD_TYPE=Release \
	-DCMAKE_PREFIX_PATH="$QTDIR" \
	-DQT_HOST_PATH="$QT_HOST_PATH" \
	-DCMAKE_DISABLE_FIND_PACKAGE_WrapVulkanHeaders=ON

printf '==> Building\n'
cmake --build "$BUILD_DIR"

VERSION=$(sed -n 's/^project(qartridge VERSION \([^ )]*\).*/\1/p' "$ROOT/CMakeLists.txt" | head -n 1)
[ -n "$VERSION" ] || die "could not read project version from CMakeLists.txt"
STAGE_NAME="qartridge-$VERSION-windows-x64"
STAGE="$DIST_DIR/$STAGE_NAME"
ZIP="$DIST_DIR/$STAGE_NAME.zip"

rm -rf "$STAGE" "$ZIP"
mkdir -p "$STAGE/platforms" "$STAGE/tls" "$STAGE/styles" "$STAGE/imageformats"
cp "$BUILD_DIR/qartridge.exe" "$STAGE/"
for lib in Core Gui Widgets Network Svg; do
	if [ -f "$QTDIR/bin/Qt6$lib.dll" ]; then
		cp "$QTDIR/bin/Qt6$lib.dll" "$STAGE/"
	fi
done
cp "$QTDIR/plugins/platforms/qwindows.dll" "$STAGE/platforms/"
for plugin_dir in tls styles imageformats; do
	cp "$QTDIR/plugins/$plugin_dir/"*.dll "$STAGE/$plugin_dir/"
done

if command -v zip >/dev/null 2>&1; then
	(cd "$DIST_DIR" && zip -r -9 -q "$STAGE_NAME.zip" "$STAGE_NAME")
elif [ -n "$SEVENZIP" ]; then
	(cd "$DIST_DIR" && "$SEVENZIP" a -tzip -mx=9 "$STAGE_NAME.zip" "$STAGE_NAME" >/dev/null)
else
	die "zip or 7z is required to create $ZIP"
fi

printf '==> Done: %s\n' "$ZIP"
