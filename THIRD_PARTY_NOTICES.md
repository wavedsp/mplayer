# Third-party notices

## TagLib 2.3.2

MPlayer uses TagLib for reading and writing audio metadata and embedded cover
art.

- Project: TagLib Audio Meta-Data Library
- Source: `third_party/taglib`
- License: GNU Lesser General Public License 2.1 or later and Mozilla Public
  License 1.1, as described by TagLib's included license files

The complete, unmodified TagLib 2.3.2 source and its license texts are included
in this repository so recipients can inspect, rebuild and replace the library.

## FFmpeg 9.0.2

MPlayer uses FFmpeg to decode WMA, Ogg, Opus and other formats that macOS does
not support.

- Project: FFmpeg
- Source: `third_party/ffmpeg/ffmpeg-9.0.2.tar.xz` (unmodified release tarball)
- Build: `tools/build-ffmpeg.sh` (LGPL-only, decode-only, audio decoders only, no GPL or nonfree parts)
- Bundled as: shared libraries in `MPlayer.app/Contents/Frameworks`, which can be
  rebuilt and replaced
- License: GNU Lesser General Public License 2.1 or later

## utfcpp 4.1.1

TagLib uses the header-only utfcpp library for Unicode conversion.

- Project: UTF-8 with C++ in a Portable Way
- Source: `third_party/taglib/3rdparty/utfcpp`
- License: Boost Software License 1.0
