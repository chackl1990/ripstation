# libbluray title scanner

RipStation runs VideoLAN’s unmodified `bd_list_titles` as a separate Windows x64 process. It uses the default `TITLES_RELEVANT` filters for repeated titles and clips. The main title index is resolved against the playlist names in that same run. Only MPLS metadata goes into the scanner’s temporary directory.

[libbluray 1.5.0](https://www.videolan.org/developers/libbluray.html) and its bundled libudfread 1.2.0 are independent components under the [GNU Lesser General Public License](COPYING), version 2.1 or later. Their copyright notices, licenses and complete corresponding sources are included in [libbluray-1.5.0.tar.xz](libbluray-1.5.0.tar.xz), the [original source archive distributed by Debian](https://deb.debian.org/debian/pool/main/libb/libbluray/libbluray_1.5.0.orig.tar.xz). The RipStation license does not restrict your rights under those licenses.

To rebuild on Linux x86-64, put the `llvm_mingw` toolchain from [packages.json](../../../install/packages.json) on PATH and install Meson 1.13.1 and Ninja. From the repository root run `bash install/build-bluray.sh` to [build and compare](../../../install/build-bluray.sh) the executable, or add `--write` to replace it. The script checks the archive digest before extracting. If building modified library sources, adjust the digest to match your archive first.
