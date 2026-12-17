#!/bin/bash
# Fabrique `SillonCore/Frameworks/FFmpeg.xcframework` : la partie de FFmpeg qui décode les formats
# que macOS ne lit pas (WMA, Monkey's Audio, WavPack, Musepack, DSD, Shorten, et Ogg sur les vieux macOS).
#
# Rien que des décodeurs audio, sous licence LGPL 2.1 (ni `--enable-gpl` ni `--enable-nonfree`),
# pour Mac Apple et Mac Intel. Les sources viennent du site officiel et ne sont pas modifiées.
#
#   outils/ffmpeg/construire.sh [dossier de travail]
#
# Il faut Xcode. Durée : quelques minutes.
set -euo pipefail

VERSION=9.1
SHA256=1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433
RACINE="$(cd "$(dirname "$0")/../.." && pwd)"
TRAVAIL="${1:-${TMPDIR:-/tmp}/sillon-ffmpeg}"
SORTIE="$RACINE/SillonCore/Frameworks/FFmpeg.xcframework"

DEMUXERS=ogg,asf,ape,wv,mpc,mpc8,dsf,shorten
DECODERS=vorbis,opus,flac,wmav1,wmav2,wmapro,wmalossless,wmavoice,ape,wavpack,mpc7,mpc8
DECODERS+=,dsd_lsbf,dsd_msbf,dsd_lsbf_planar,dsd_msbf_planar,shorten
PARSERS=vorbis,opus,flac

mkdir -p "$TRAVAIL"
cd "$TRAVAIL"
if [ ! -d "ffmpeg-$VERSION" ]; then
    curl -fL -o "ffmpeg-$VERSION.tar.xz" "https://ffmpeg.org/releases/ffmpeg-$VERSION.tar.xz"
    echo "$SHA256  ffmpeg-$VERSION.tar.xz" | shasum -a 256 -c -
    tar xf "ffmpeg-$VERSION.tar.xz"
fi

for ARCH in arm64 x86_64; do
    rm -rf "build-$ARCH" "sortie-$ARCH"
    mkdir "build-$ARCH"
    (
        cd "build-$ARCH"
        # Sans nasm, pas d'assembleur pour Intel : le décodage y est un peu plus lent, sans autre effet.
        "../ffmpeg-$VERSION/configure" \
            --prefix="$TRAVAIL/sortie-$ARCH" \
            --arch="$ARCH" --target-os=darwin --enable-cross-compile \
            --cc="clang -arch $ARCH" \
            --extra-cflags="-mmacosx-version-min=15.0" --extra-ldflags="-mmacosx-version-min=15.0" \
            --disable-x86asm \
            --enable-static --disable-shared --enable-pic --disable-debug \
            --disable-programs --disable-doc --disable-autodetect --disable-network \
            --disable-avdevice --disable-avfilter --disable-swscale \
            --disable-everything \
            --enable-protocol=file \
            --enable-demuxer="$DEMUXERS" --enable-decoder="$DECODERS" --enable-parser="$PARSERS"
        make -j"$(sysctl -n hw.ncpu)" >/dev/null
        make install >/dev/null
        # Une seule bibliothèque par architecture.
        libtool -static -o libFFmpeg.a "$TRAVAIL/sortie-$ARCH"/lib/lib{avformat,avcodec,avutil,swresample}.a
    )
done

mkdir -p universel
lipo -create build-arm64/libFFmpeg.a build-x86_64/libFFmpeg.a -output universel/libFFmpeg.a
rm -rf "$SORTIE"
mkdir -p "$(dirname "$SORTIE")"
xcodebuild -create-xcframework -library universel/libFFmpeg.a -headers sortie-arm64/include -output "$SORTIE"
cp "ffmpeg-$VERSION/COPYING.LGPLv2.1" "$SORTIE/COPYING.LGPLv2.1"
du -sh "$SORTIE"
