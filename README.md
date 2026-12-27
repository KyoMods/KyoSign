<p align="center">
  <img src="docs/app-icon.png" width="112" alt="KyoSign app icon">
</p>

<h1 align="center">KyoSign</h1>

<p align="center">
  <img src="https://img.shields.io/badge/iOS-26%2B-007AFF?style=flat-square" alt="Requires iOS 26 or later">
</p>

Sideload iOS apps directly on your iPhone. Forked from [Blitz](https://github.com/DjangoCustard225/Blitz).

KyoSign signs IPA files on-device with `zsign` and supports imported `.p12` + `.mobileprovision` certificates, App Store Connect API keys, and Apple ID sign-in (with Anisette v3 + LocalDevVPN).

## App Icons

9 bundled Home Screen icons selectable in **Settings → Appearance → App Icon**:

<p align="center">
  <img src="docs/icons-preview.png" width="100%" alt="KyoSign icons: Classic, OLED, Sunset, Spring, Summer, Autumn, Frost, Halloween, Christmas">
</p>

<sub>Classic · OLED · Sunset · Spring · Summer · Autumn · Frost · Halloween · Christmas</sub>

## Features

- **On-device signing.** Most apps sign in a few seconds with modified `zsign` and lazy IPA streaming.
- **Multiple signing methods.** Import `.p12` + `.mobileprovision` (including modern OpenSSL 3 PBES2/AES-256 certificates), use an App Store Connect API key, or sign in with an Apple ID via Anisette v3.
- **Multi-account.** Add, rename, delete, and switch between multiple certificates and accounts in **Settings → Signing & Accounts**.
- **Automatic install transport.** Uses the loopback HTTPS `itms-services://` server for `.p12` and API key accounts, and LocalDevVPN (`idevice` + on-device `.rppairing`) for Apple ID accounts.
- **9 custom app icons.** Switch instantly between Classic, OLED, Sunset, Spring, Summer, Autumn, Frost, Halloween, and Christmas.
- **Discover.** Add AltStore and Feather sources, browse apps with screenshots, paste links, and import or export your source list.
- **Batch queue & extensions.** Queue or share multiple IPAs, and choose to keep or remove app extensions per app or globally.
- **Self-update.** Check GitHub Releases directly from **Settings → Updates**.
- **Increased memory limit.** Helps enable the entitlement on supported App Store Connect accounts and re-signs automatically.

## Requirements

- iOS 26 or later.
- One of:
  - A `.p12` certificate and matching `.mobileprovision` profile,
  - A paid Apple Developer account with an App Store Connect API key, or
  - An Apple ID with **LocalDevVPN** + on-device pairing (`.rppairing`).

## Security and privacy

- Certificates, API keys, Apple ID tokens, and pairing files stay in the iPhone's Keychain.
- Each iPhone generates its own local install CA for `itms-services://`; the CA private key is discarded right after signing the loopback server certificate.
- KyoSign has no analytics or backend server of its own.

Install only apps you have the right to install.

## Regenerating icons

Source SVGs live in `Resources/AppIcons/svg/`. To regenerate the PNG icon sets, `AppIcon.png`, and README previews (requires `rsvg-convert` and `Pillow`):

```sh
python3 icon.py generate
```

Pre-rendered PNGs are committed under `Resources/AppIcons/`, so Linux/macOS CI builds do not need `rsvg-convert`.

## Credits

- [Blitz](https://github.com/DjangoCustard225/Blitz) (MIT) — original app foundation
- [zsign](https://github.com/zhlynn/zsign) (MIT), modified for speed
- [idevice](https://github.com/jkcoxson/idevice) — RemotePairing / LocalDevVPN install transport
- [OpenSSL](https://openssl.org) (Apache 2.0)
- minizip (zlib licence)

Full licence texts are in [`Resources/Licenses.txt`](Resources/Licenses.txt) and in the app under Settings → Acknowledgements.

## License

MIT
