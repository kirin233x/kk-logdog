#!/usr/bin/env bash
# 从源码构建 libimobiledevice 命令行工具，打包进 App 使用。
#
# - 所有依赖静态链接，只依赖系统库（libcurl / libz / libSystem），无需 Homebrew
# - 最低支持 macOS 13
# - arm64 与 x86_64 分别构建后用 lipo 合并为通用二进制
#
# 输出：build/tools/{idevicesyslog,ideviceinfo,idevice_id,idevicepair,ideviceinstaller}
#
# 环境变量：
#   ARCHS="arm64 x86_64"   构建的架构（Linux 上调试用 ARCHS=native）
#   OUT=build/tools        输出目录
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="${WORK:-$ROOT/build/tools-work}"
OUT="${OUT:-$ROOT/build/tools}"
ARCHS="${ARCHS:-arm64 x86_64}"
MIN_MACOS="13.0"
JOBS="$(sysctl -n hw.ncpu 2>/dev/null || nproc)"

LIBPLIST=2.8.1
LIMD_GLUE=1.3.3
LIBUSBMUXD=2.1.1
LIBTATSU=1.1.1
LIBIMOBILEDEVICE=1.4.0
IDEVICEINSTALLER=1.2.0
MBEDTLS=3.6.8
LIBZIP=1.12.1

TOOLS_LIMD="idevicesyslog ideviceinfo idevice_id idevicepair"
TOOLS_INST="ideviceinstaller"

GH=https://github.com/libimobiledevice
SOURCES=(
  "libplist-$LIBPLIST.tar.bz2|$GH/libplist/releases/download/$LIBPLIST/libplist-$LIBPLIST.tar.bz2"
  "libimobiledevice-glue-$LIMD_GLUE.tar.bz2|$GH/libimobiledevice-glue/releases/download/$LIMD_GLUE/libimobiledevice-glue-$LIMD_GLUE.tar.bz2"
  "libusbmuxd-$LIBUSBMUXD.tar.bz2|$GH/libusbmuxd/releases/download/$LIBUSBMUXD/libusbmuxd-$LIBUSBMUXD.tar.bz2"
  "libtatsu-$LIBTATSU.tar.bz2|$GH/libtatsu/releases/download/$LIBTATSU/libtatsu-$LIBTATSU.tar.bz2"
  "libimobiledevice-$LIBIMOBILEDEVICE.tar.bz2|$GH/libimobiledevice/releases/download/$LIBIMOBILEDEVICE/libimobiledevice-$LIBIMOBILEDEVICE.tar.bz2"
  "ideviceinstaller-$IDEVICEINSTALLER.tar.bz2|$GH/ideviceinstaller/releases/download/$IDEVICEINSTALLER/ideviceinstaller-$IDEVICEINSTALLER.tar.bz2"
  "mbedtls-$MBEDTLS.tar.bz2|https://github.com/Mbed-TLS/mbedtls/releases/download/mbedtls-$MBEDTLS/mbedtls-$MBEDTLS.tar.bz2"
  "libzip-$LIBZIP.tar.xz|https://github.com/nih-at/libzip/releases/download/v$LIBZIP/libzip-$LIBZIP.tar.xz"
)

log() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }

mkdir -p "$WORK/dl" "$OUT"
for s in "${SOURCES[@]}"; do
  f="${s%%|*}"; url="${s#*|}"
  if [[ ! -s "$WORK/dl/$f" ]]; then
    log "下载 $f"
    curl -fL --retry 4 --retry-delay 3 -o "$WORK/dl/$f.tmp" "$url"
    mv "$WORK/dl/$f.tmp" "$WORK/dl/$f"
  fi
done

unpack() { # <archive> <dest-parent>
  rm -rf "$2/$(basename "$1" | sed -E 's/\.tar\.(bz2|xz|gz)$//')"
  tar -xf "$WORK/dl/$1" -C "$2"
}

build_arch() {
  local arch="$1"
  local P="$WORK/$arch/prefix" S="$WORK/$arch/src"
  rm -rf "$WORK/$arch"
  mkdir -p "$P/lib/pkgconfig" "$S"

  local cflags="-O2" host_args=() cmake_args=()
  if [[ "$arch" != "native" ]]; then
    local host="$arch-apple-darwin"; [[ "$arch" == "arm64" ]] && host="aarch64-apple-darwin"
    cflags="-O2 -arch $arch -mmacosx-version-min=$MIN_MACOS"
    host_args=(--host="$host")
    cmake_args=(-DCMAKE_OSX_ARCHITECTURES="$arch" -DCMAKE_OSX_DEPLOYMENT_TARGET="$MIN_MACOS")
    export MACOSX_DEPLOYMENT_TARGET="$MIN_MACOS"
  fi
  export CFLAGS="$cflags" CXXFLAGS="$cflags" LDFLAGS="$cflags -L$P/lib" CPPFLAGS="-I$P/include"
  # 只使用自己构建的依赖，不受 Homebrew 等干扰；--static 让 .pc 中的私有依赖也参与链接
  export PKG_CONFIG_LIBDIR="$P/lib/pkgconfig" PKG_CONFIG_PATH=""
  export PKG_CONFIG="pkg-config --static"

  # 系统自带的库：提供 .pc 让 pkg-config 能找到
  cat > "$P/lib/pkgconfig/libcurl.pc" <<EOF
Name: libcurl
Description: system libcurl
Version: 8.0.0
Libs: -lcurl
Cflags:
EOF
  cat > "$P/lib/pkgconfig/zlib.pc" <<EOF
Name: zlib
Description: system zlib
Version: 1.2.12
Libs: -lz
Cflags:
EOF

  autotools() { # <dir> [configure args...]
    local dir="$1"; shift
    log "[$arch] $dir"
    ( cd "$S/$dir" && ./configure --prefix="$P" "${host_args[@]}" \
        --disable-shared --enable-static --disable-dependency-tracking --disable-silent-rules "$@" >"$S/$dir.configure.log" 2>&1 \
        || { tail -60 "$S/$dir.configure.log"; tail -60 config.log; exit 1; }
      make -j"$JOBS" >"$S/$dir.make.log" 2>&1 || { tail -80 "$S/$dir.make.log"; exit 1; }
      make install >/dev/null )
  }

  for a in "${SOURCES[@]}"; do unpack "${a%%|*}" "$S"; done

  log "[$arch] mbedtls"
  cmake -S "$S/mbedtls-$MBEDTLS" -B "$S/mbedtls-build" -DCMAKE_BUILD_TYPE=Release "${cmake_args[@]}" \
    -DCMAKE_INSTALL_PREFIX="$P" -DENABLE_PROGRAMS=OFF -DENABLE_TESTING=OFF \
    -DUSE_SHARED_MBEDTLS_LIBRARY=OFF -DUSE_STATIC_MBEDTLS_LIBRARY=ON -DCMAKE_POSITION_INDEPENDENT_CODE=ON >/dev/null
  cmake --build "$S/mbedtls-build" -j"$JOBS" >/dev/null
  cmake --install "$S/mbedtls-build" >/dev/null

  log "[$arch] libzip"
  cmake -S "$S/libzip-$LIBZIP" -B "$S/libzip-build" -DCMAKE_BUILD_TYPE=Release "${cmake_args[@]}" \
    -DCMAKE_INSTALL_PREFIX="$P" -DCMAKE_INSTALL_LIBDIR=lib -DBUILD_SHARED_LIBS=OFF \
    -DENABLE_BZIP2=OFF -DENABLE_LZMA=OFF -DENABLE_ZSTD=OFF \
    -DENABLE_OPENSSL=OFF -DENABLE_GNUTLS=OFF -DENABLE_MBEDTLS=OFF \
    -DBUILD_TOOLS=OFF -DBUILD_REGRESS=OFF -DBUILD_OSSFUZZ=OFF -DBUILD_EXAMPLES=OFF -DBUILD_DOC=OFF >/dev/null
  cmake --build "$S/libzip-build" -j"$JOBS" >/dev/null
  cmake --install "$S/libzip-build" >/dev/null

  autotools "libplist-$LIBPLIST" --without-cython
  autotools "libimobiledevice-glue-$LIMD_GLUE"
  autotools "libusbmuxd-$LIBUSBMUXD"
  autotools "libtatsu-$LIBTATSU"

  ( cd "$S/libimobiledevice-$LIBIMOBILEDEVICE" && for p in "$ROOT"/scripts/patches/libimobiledevice-*.patch; do patch -p1 < "$p"; done )
  autotools "libimobiledevice-$LIBIMOBILEDEVICE" --without-cython --with-mbedtls \
    mbedtls_INCLUDES="$P/include" mbedtls_LIBDIR="$P/lib"
  autotools "ideviceinstaller-$IDEVICEINSTALLER"

  for t in $TOOLS_LIMD $TOOLS_INST; do
    test -x "$P/bin/$t" || { echo "缺少 $t"; exit 1; }
  done
}

for arch in $ARCHS; do build_arch "$arch"; done

log "合并输出到 $OUT"
for t in $TOOLS_LIMD $TOOLS_INST; do
  bins=()
  for arch in $ARCHS; do bins+=("$WORK/$arch/prefix/bin/$t"); done
  if [[ ${#bins[@]} -gt 1 ]]; then
    lipo -create "${bins[@]}" -output "$OUT/$t"
  else
    cp "${bins[0]}" "$OUT/$t"
  fi
  strip -x "$OUT/$t" 2>/dev/null || true
  chmod 755 "$OUT/$t"
done

log "检查"
for t in "$OUT"/*; do
  echo "--- $(basename "$t") ($(du -h "$t" | cut -f1))"
  if command -v otool >/dev/null; then
    lipo -info "$t"
    # 只允许依赖系统库
    # otool -L 对通用二进制会输出每个架构的标题行（不以空白开头），只检查依赖行
    otool -L "$t" | grep -E '^\s' | sort -u
    if otool -L "$t" | grep -E '^\s' | grep -vE '^\s+(/usr/lib/|/System/)'; then
      echo "错误：$t 依赖了非系统库"; exit 1
    fi
    otool -l "$t" | grep -A3 LC_BUILD_VERSION | grep minos | sort -u
  else
    ldd "$t" | grep -vE 'linux-vdso|libc\.so|ld-linux' || true
  fi
done
"$OUT/idevicesyslog" --version
"$OUT/ideviceinstaller" --version || true
echo "完成"
