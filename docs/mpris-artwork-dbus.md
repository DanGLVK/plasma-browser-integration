# MPRIS artwork without temporary files

## Background

MPRIS exposes artwork through `mpris:artUrl`, which is a URI. Artwork fetched by
the extension from a `blob:` or `data:` URL has no externally fetchable URL, so
the host previously wrote a `QTemporaryFile` under `/tmp` and advertised that
`file://` URL.

## In-memory artwork contract

The host now keeps the fetched image bytes in memory and still exposes a usable
`mpris:artUrl`:

- If the original artwork URL is `http` or `https`, `mpris:artUrl` is that URL.
- Otherwise it is `plasma-browser-integration://artwork/<sha256-of-bytes>`.

The bytes are available over a private D-Bus interface on the existing MPRIS
object:

- Service: the host's MPRIS name, normally
  `org.mpris.MediaPlayer2.plasma-browser-integration` (PID suffix if multiple
  hosts are running).
- Object path: `/org/mpris/MediaPlayer2`
- Interface: `org.kde.plasma.browser_integration.Artwork`
- Method: `GetArtwork(s url) -> ay data`
- `url` must equal the current `mpris:artUrl`; otherwise an empty byte array is
  returned. This prevents a stale requester from receiving new track artwork.

The XML definition lives in
`dbus/org.kde.plasma.browser_integration.Artwork.xml` and is compiled into the
host with `qt_add_dbus_adaptor`.

## KDE Connect

`plugins/mpriscontrol/mpriscontrolplugin.cpp` detects a
`org.mpris.MediaPlayer2.plasma-browser-integration*` player, calls
`GetArtwork(requestedAlbumArtUrl)`, and sends the returned bytes as a
`QBuffer`-backed `NetworkPacket` payload. The receiver keeps its existing
album-art cache file. If the custom interface is unavailable, the old `file://`
path is still used, so older PBI hosts remain compatible.

## Verification

- PBI host build: the `GetArtwork` call returns the PNG bytes for a matching
  URL and an empty array for a mismatched URL.
- No artwork is written to `TMPDIR`; metadata contains no `file://` URI.
- KDE Connect's built MPRIS plugin sends both HTTP and
  `plasma-browser-integration://artwork/...` requests as PNG payloads.
