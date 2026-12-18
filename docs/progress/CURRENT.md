# ClassicMac 6.0.1 release preparation · December 18, 2026

The [6.0.1 draft](https://github.com/amcchord/ClassicMac/releases) targets `b2f318ba`. Its nine assets include the verified macOS app and disk image, checksums and six source archives. The candidate uses the RetroBoot 7.5 catalog. It includes 37 RetroBoot images, including Mac OS 9.2.2 Mega Deluxe v9 and eight Windows images. New v9 imports leave the Tools volume ejected at startup so Finder and Launcher can open.

Windows and Linux native checks passed for the catalog change. Their QA host became unreachable before the final Tools change. Rebuild and retest the native packages there, check the release asset hashes and verify the updater before marking the release complete.

[ClassicMac 6.0.0](https://github.com/amcchord/ClassicMac/releases/tag/v6.0.0) is the latest stable release. Tag `v6.0.0` points to `a4309e2b45cc668418fb4cb907cc855d37202173`. GitHub serves the macOS DMG and ZIP, Windows portable EXE, Linux AppImage, six source archives and SHA256SUMS.

The 6.0.0 Library imports the 35 images in the unversioned RetroBoot catalog. Two earlier ClassicMac revisions remain available under Show older versions. The five additional Apple ROMs are downloaded separately after confirmation. The new machines use fixed device profiles.

The [manual](../manual/README.md) describes host requirements, profile limitations, firmware and the Software tab. The [journal](JOURNAL.md) records release checks and rollback.

Outstanding validation includes a Windows upgrade using an affected 5.6.0 machine (#79), physical media (#75) and DirectSound playback (#77). The shared-folder metadata request (#72) remains open.
