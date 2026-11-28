# TNT Go BlackHole derivative

- Upstream: <https://github.com/ExistentialAudio/BlackHole>
- Source version: v0.7.1 (`e2b22aaaba4e507a097131704bf96dabc004d9cf`)
- `BlackHole.c`: unmodified upstream source.
- `Config.h`: product-specific compile-time name, UID, bundle ID and visibility settings.
- `Info.plist`: product bundle metadata and a distinct CFPlugIn factory UUID.
- `LICENSE`: upstream GPLv3 license, also copied into the built driver.

`kDevice_Name` is `TNT Go`, `kDriver_Name` is `TNTGo`, and the resulting device UID is
`TNTGo_UID`. Input and output remain enabled because the app reads the loopback input and
plays it to the physical TNT go speaker. The BlackHole icon is not used.
