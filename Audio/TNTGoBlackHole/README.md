# TNT Go BlackHole derivative

- Upstream: <https://github.com/ExistentialAudio/BlackHole>
- Source version: v0.7.1 (`e2b22aaaba4e507a097131704bf96dabc004d9cf`)
- `BlackHole.c`: upstream source plus the private output-ring integration.
- `Config.h`: product-specific compile-time name, UID, bundle ID and visibility settings.
- `Info.plist`: product bundle metadata and a distinct CFPlugIn factory UUID.
- `LICENSE`: upstream GPLv3 license, also copied into the built driver.

`kDevice_Name` is `TNT Go`, `kDriver_Name` is `TNTGo`, and the resulting device UID is
`TNTGo_UID`. The public device is output-only. Mixed PCM is written to the private
`Sources/TNTGoRingC` ring after applying volume/mute; the app reads that ring and plays it
to the physical TNT go speaker without opening a microphone or any other audio input.
The ring is created during initialization and retried on the first StartIO if the
backend was not ready. The BlackHole icon is not used.
