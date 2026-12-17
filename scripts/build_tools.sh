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
OPENSSL=3.5.10
LIBZIP=1.12.1

TOOLS_LIMD="idevicesyslog ideviceinfo idevice_id idevicepair afcclient"
TOOLS_INST="ideviceinstaller"

GH=https://github.com/libimobiledevice
SOURCES=(
  "libplist-$LIBPLIST.tar.bz2|$GH/libplist/releases/download/$LIBPLIST/libplist-$LIBPLIST.tar.bz2"
  "libimobiledevice-glue-$LIMD_GLUE.tar.bz2|$GH/libimobiledevice-glue/releases/download/$LIMD_GLUE/libimobiledevice-glue-$LIMD_GLUE.tar.bz2"
  "libusbmuxd-$LIBUSBMUXD.tar.bz2|$GH/libusbmuxd/releases/download/$LIBUSBMUXD/libusbmuxd-$LIBUSBMUXD.tar.bz2"
  "libtatsu-$LIBTATSU.tar.bz2|$GH/libtatsu/releases/download/$LIBTATSU/libtatsu-$LIBTATSU.tar.bz2"
  "libimobiledevice-$LIBIMOBILEDEVICE.tar.bz2|$GH/libimobiledevice/releases/download/$LIBIMOBILEDEVICE/libimobiledevice-$LIBIMOBILEDEVICE.tar.bz2"
  "ideviceinstaller-$IDEVICEINSTALLER.tar.bz2|$GH/ideviceinstaller/releases/download/$IDEVICEINSTALLER/ideviceinstaller-$IDEVICEINSTALLER.tar.bz2"
  "openssl-$OPENSSL.tar.gz|https://github.com/openssl/openssl/releases/download/openssl-$OPENSSL/openssl-$OPENSSL.tar.gz"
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
  # 按函数分段 + 链接时剔除未使用代码，静态链接 OpenSSL 后体积能小很多
  cflags="$cflags -ffunction-sections -fdata-sections"
  local gc="-Wl,--gc-sections"
  # macOS：OpenSSL 做成共享库放在 App 的 Contents/Frameworks，工具通过 rpath 找到它
  [[ "$arch" != "native" ]] && gc="-Wl,-dead_strip -Wl,-rpath,@executable_path/../Frameworks"
  export CFLAGS="$cflags" CXXFLAGS="$cflags" LDFLAGS="$cflags $gc -L$P/lib" CPPFLAGS="-I$P/include"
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

  # TLS 用 OpenSSL（与 Homebrew 相同配置）。注意：不能用 mbedtls 3.6——它默认启用 TLS 1.3，
  # 要求调用 psa_crypto_init()，而 libimobiledevice 1.4.0 没有调用，导致与设备握手全部失败。
  log "[$arch] openssl"
  local ossl_target="linux-x86_64"
  case "$arch" in
    arm64) ossl_target="darwin64-arm64-cc" ;;
    x86_64) ossl_target="darwin64-x86_64-cc" ;;
  esac
  # Linux 调试时静态链接；macOS 用共享库（5 个工具共用一份 libcrypto，体积小很多）
  local ossl_link="no-shared"; [[ "$arch" != "native" ]] && ossl_link="shared"
  ( cd "$S/openssl-$OPENSSL" && unset CFLAGS CXXFLAGS LDFLAGS CPPFLAGS && \
    ./Configure "$ossl_target" -ffunction-sections -fdata-sections $ossl_link no-tests no-docs no-legacy no-module \
      --prefix="$P" --libdir=lib ${MACOSX_DEPLOYMENT_TARGET:+-mmacosx-version-min=$MIN_MACOS} >"$S/openssl.configure.log" 2>&1 \
      || { tail -40 "$S/openssl.configure.log"; exit 1; }
    # 只编译库（不编译 openssl 命令行等），节省一半时间
    make -j"$JOBS" build_libs >"$S/openssl.make.log" 2>&1 || { tail -60 "$S/openssl.make.log"; exit 1; }
    make install_dev >/dev/null 2>&1 || { echo "openssl install_dev 失败"; exit 1; } )
  if [[ "$arch" != "native" ]]; then
    # 改成 @rpath 安装名，并删掉静态库，确保工具链接到共享库
    install_name_tool -id @rpath/libcrypto.3.dylib "$P/lib/libcrypto.3.dylib"
    install_name_tool -id @rpath/libssl.3.dylib "$P/lib/libssl.3.dylib"
    install_name_tool -change "$P/lib/libcrypto.3.dylib" @rpath/libcrypto.3.dylib "$P/lib/libssl.3.dylib"
    rm -f "$P/lib/libssl.a" "$P/lib/libcrypto.a"
  fi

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
  autotools "libimobiledevice-$LIBIMOBILEDEVICE" --without-cython --with-openssl
  autotools "ideviceinstaller-$IDEVICEINSTALLER"

  for t in $TOOLS_LIMD $TOOLS_INST; do
    test -x "$P/bin/$t" || { echo "缺少 $t"; exit 1; }
  done
}

for arch in $ARCHS; do build_arch "$arch"; done

log "合并输出到 $OUT"
rm -rf "$OUT"
mkdir -p "$OUT/Helpers"
first_arch="${ARCHS%% *}"
merge() { # <relative path in prefix> <output>
  local files=()
  for arch in $ARCHS; do files+=("$WORK/$arch/prefix/$1"); done
  if [[ ${#files[@]} -gt 1 ]]; then lipo -create "${files[@]}" -output "$2"; else cp "${files[0]}" "$2"; fi
  strip -x "$2" 2>/dev/null || true
}
for t in $TOOLS_LIMD $TOOLS_INST; do
  merge "bin/$t" "$OUT/Helpers/$t"
  chmod 755 "$OUT/Helpers/$t"
done
if [[ "$first_arch" != "native" ]]; then
  mkdir -p "$OUT/Frameworks"
  for l in libcrypto.3.dylib libssl.3.dylib; do merge "lib/$l" "$OUT/Frameworks/$l"; done
  # install_name_tool / strip 会使签名失效，重新 ad-hoc 签名（arm64 上未签名的代码无法运行）
  for f in "$OUT"/Frameworks/* "$OUT"/Helpers/*; do codesign --force --sign - "$f"; done
fi

log "检查"
for t in "$OUT"/Helpers/* "$OUT"/Frameworks/*; do
  [[ -e "$t" ]] || continue
  echo "--- ${t#$OUT/} ($(du -h "$t" | cut -f1))"
  if command -v otool >/dev/null; then
    lipo -info "$t"
    # 只允许依赖系统库和自带的 OpenSSL。
    # otool -L 对通用二进制会输出每个架构的标题行（不以空白开头），只检查依赖行
    otool -L "$t" | grep -E '^\s' | sort -u
    if otool -L "$t" | grep -E '^\s' | grep -vE '^\s+(/usr/lib/|/System/|@rpath/lib(ssl|crypto)\.3\.dylib)'; then
      echo "错误：$t 依赖了非系统库"; exit 1
    fi
    otool -l "$t" | grep -A3 LC_BUILD_VERSION | grep minos | sort -u
  else
    ldd "$t" | grep -vE 'linux-vdso|libc\.so|ld-linux' || true
  fi
done
"$OUT/Helpers/idevicesyslog" --version
"$OUT/Helpers/ideviceinstaller" --version
echo "完成"
