# DLiPA — SAP-adapted rebuild

[English](README.md) · [简体中文](README.zh-CN.md)

DLiPA stopped working because Apple now requires App Store private-API requests to carry an `X-Apple-ActionSignature` header, and because the download endpoint advertised in `bag.xml` moved to `ent/download`. This repository rebuilds the app with both changes, and builds an installable IPA on GitHub Actions.

**Current state:** sign-in, kbsync, signing, search, account handling, version history and **download** all work on device. The download no longer goes through the classic `volumeStoreDownloadProduct` request — the Store's own code builds the `ent/download` request inside an emulated guest, which is what Apple now requires and what this project spent most of its effort arriving at. See [`docs/architecture.md`](docs/architecture.md) for how that works and why each piece is shaped the way it is.

Downloads run in the background: starting one returns immediately, progress is on the Downloads tab, and the app stays usable while the emulated Store runtime works. Opening that runtime takes about a second on device now; it used to take a minute and a half, which is what "the app stays usable" was originally a promise about.

**Installation target: arm64 iOS 15.0 or later, using TrollStore on a compatible system.** No Apple Developer account is required. The IPA is pseudo-signed with the entitlements used by the runtime. The minimum iOS version alone does not mean TrollStore supports every newer system.

---

## What was wrong, and what changed

| Problem | Evidence | Fix here |
|---|---|---|
| Requests were unsigned | Signed request → HTTP 200 + session cookie; unsigned → **HTTP 403** | `sapbridge` signs every body |
| authenticate URL lacked a trailing slash | Without it Apple answers **HTTP 204** empty; with it, HTTP 200 | `AppStoreClient.authenticate` appends `/` |
| The classic download request was refused | `volumeStoreDownloadProduct` answers **2042** (`AuthTokenResumeFreeBuy`), and its `buyProduct` fallback answers `MZCommerce.SystemError` | the request is no longer built by hand: the Store's own encoder builds it inside the emulated guest |
| That request was signed but still refused | 500 with an empty body, through five field-level attempts | `Content-Type: x-www-form-urlencoded`, `User-Agent: Configurator/2.18`, the **session cookies**, `salableAdamId` as a *string*, and a non-empty `externalVersionId` |
| No kbsync blob | `ent/download` binds the download to account and device through kbsync | `internal/sap/ent_fetch.go` generates it *before* the runtime opens |
| guid was a random UUID | `ent/download` requires a 6-byte GUID | `HardwareIdentity.stable()` |
| dsid was a string | `ent/download` requires a decimal DSID | `SAPSigner.parseDSID` |

The controlled experiment behind the first two rows is in `../SIGNATURE_EXPERIMENT.md`.

---

## Layout

    app/                        Xcode project (XcodeGen) + Swift sources
      project.yml               target DLiPARebuild, iOS 15, name auto-picked
      DLiPARebuild/
        DLiPA-Bridging-Header.h  hand-written declarations for the Go archive
        Networking/
          AppStoreClient.swift   signed transport, bag, login, download
          StoreBag.swift         bag.xml parsing (handles loc- prefix)
          SAPSigner.swift        wraps the Go bridge
          AssetStaging.swift     stages the SAP binaries: copied from the bundle
                                 when one ships them, fetched from Apple otherwise
        Model/
          AppSession.swift       session, account, the download primitive
          DownloadManager.swift  jobs that outlive the screen that started them
          StoreApp.swift         catalogue entry
        UI/
          SearchScreen.swift     search, download, version sheet
          VersionListView.swift  version ids, tap to download that build
          DownloadsScreen.swift  running and finished downloads, one list
          AccountsScreen.swift  SettingsScreen.swift  DiagnosticsScreen.swift
        Logging/
          StderrCapture.swift    previous launch's stderr, shareable from the app
    sapbridge/                  Go module
      sapbridge.go              Sign / KBSync / StoreSmoke / EntDownload (bridge)
      internal/sap/
        signer_local.go         the machine, the session, one store runtime
        ent_fetch.go            production ent/download through the encoder
        store_smoke.go          the diagnostic probe (E1-E4 live here first)
        machine/ machimage/     the arm64 guest and the Mach-O loader
      internal/store/
        emulator/               Store runtime: mapping, hooks, encoder, Execute
        profile/ cachepages/    recorded pages, and the dyld cache slice
    scripts/
      check-bridging-header.py  generated header vs the hand-written one
      build-unicorn-ios.sh      cross-compiles Unicorn TCI
      package-ipa.sh            sealed .app -> .ipa
    docs/architecture.md        how the pieces fit and why
    docs/diagnostics.md         the Diagnostics tab, and how to read a log
    VendorAssets/               where the extracted Apple binaries would sit;
                                gitignored, and no build reads it — the device
                                fetches them from Apple itself
    .github/workflows/
      build-ios.yml             macOS runner: bridge -> app -> IPA -> artifact

---

## Documentation

* **[docs/architecture.md](docs/architecture.md)** — how the pieces fit: the two tenants on one guest, why the Store runtime is opened once and kept open, the download flow end to end, the decisions that were forced by specific failures, and where the time goes on device.
* **[docs/diagnostics.md](docs/diagnostics.md)** — the Diagnostics tab: what each switch changes and when it takes effect, what each button costs, and how to read the log — including the mapping measurements that are off by default now.
* **[CONTRIBUTING.md](CONTRIBUTING.md)** — how to work on this without a Mac: the two CI layers and what each can prove, the commit-message rules that actually fail pushes, and what counts as verified.
* `sapbridge/VERIFICATION.md` — build and test matrix for the Go side.
* **[docs/RELEASING.md](docs/RELEASING.md)** — which version field is a decision and which is a run counter, what the artifact name carries, and how the bundle is sealed.

---

## Building

### On GitHub Actions (recommended)

Push to `main` or open a pull request. The workflow runs two jobs:

1. **go-bridge** — unit tests, cross-compiles Unicorn for iOS arm64, binds the Go module into `SapBridge.framework` with gomobile.
2. **app** — downloads the framework and builds the app. Nothing here touches the four Apple binaries: they are not in the bundle, and the app fetches them from Apple on the device the first time it needs to sign. The job then seals it with a generated CodeResources, packages it as `DLiPARebuild-<digest>.ipa`, uploads it as an artifact. Tagged pushes also attach it to a release.

Run it manually from the Actions tab with **Run workflow**.

### Locally (macOS with Xcode)

    brew install ldid cmake xcodegen

    # 1. Unicorn for iOS
    ./scripts/build-unicorn-ios.sh

    # 2. bind the Go bridge
    cd sapbridge
    CGO_ENABLED=1 GOOS=ios GOARCH=arm64 gomobile bind \
      -target=ios/arm64 -o ../app/DLiPARebuild/Frameworks/SapBridge.xcframework .
    cd ..

    # 3. generate the project and build
    cd app
    xcodegen generate
    xcodebuild -project DLiPARebuild.xcodeproj -scheme DLiPARebuild \
      -configuration Release -sdk iphoneos \
      -destination "generic/platform=iOS" \
      CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO

    # 4. package
    ./scripts/package-ipa.sh build/Build/Products/Release-iphoneos/DLiPARebuild.app DLiPARebuild.ipa

## Installing

Download the `DLiPARebuild-<digest>.ipa` artifact from the workflow run - the name carries a short digest of the binary, so a stale copy cannot be mistaken for the current build (or a release), then:

- **TrollStore** — open the IPA in TrollStore and install it. This is the installation environment used for the device tests.
- **AltStore / Sideloadly** — functionality after re-signing has not been verified. Re-signing replaces entitlements, so installation alone does not establish that the emulated runtime works.

On first use, the app asks permission to fetch its Apple runtime resources directly from Apple. These resources are not included in the IPA. A fully empty resource cache still needs device acceptance testing for the current candidate.

Before a formal release, test the exact candidate using [the acceptance checklist](docs/release-candidate.md). Record its BuildID and IPA checksum alongside the results.

---

## Scope

This is a **functional core**, not a full UI recreation of DLiPA 1.4. It implements sign-in, search, version history and the signed download path — the parts that needed fixing.

Known gaps, in the order they are likely to matter:

* the classic `volumeStoreDownloadProduct` path is still present as a fallback. It answers `2042` and its `buyProduct` fallback answers `SystemError`, so it contributes nothing; it goes once the encoder path has run in the field.
* purchases, and therefore apps the account does not already own, are not supported. This downloads, not buys.
* the store runtime is opened once per process and belongs to one account, so a second account in the same launch is refused rather than served — restarting the app is the workaround today. The open itself takes about a second (the architecture note records what it used to cost, and why).

The rebuild uses a SwiftUI interface with 14 localizations and its own Go download, packaging and install helpers. The original app's Objective-C implementation is not reproduced; its source was never published, only the compiled IPA.

## Licence

This project's own code is [AGPL-3.0](LICENSE). Code inherited from DLiPA and ipatool stays under MIT; see [NOTICE](NOTICE) and [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md).

Components it depends on keep their own terms, and some of them matter: **Unicorn is GNU GPL v2 and is statically linked**, so its terms travel with the binary. It is not upstream Unicorn: the build uses [1rhino2/unicorn-tci](https://github.com/1rhino2/unicorn-tci), a fork with the QEMU TCI interpreter restored, pinned at a commit. Upstream ships only the JIT, and iOS refuses executable anonymous memory on a non-jailed device, so the translation cache cannot be allocated at all. The full breakdown - ipatool, Unicorn, the Go dependencies, the Apple binaries, and the resources taken from the original DLiPA 1.4 - is in [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md).

## Acknowledgements

- [unicorn-tci](https://github.com/1rhino2/unicorn-tci) by 1rhino2 — the TCI fork of Unicorn this app is built against, GPL v2 with a linking exception
- [Unicorn](https://github.com/unicorn-engine/unicorn) by Nguyen Anh Quynh and contributors — the CPU emulator that fork derives from
- [ipatool](https://github.com/majd/ipatool) by Majd Alfhaily — the SAP signing stack this project vendors, MIT licensed
- [DLiPA](https://github.com/AhmedBafkir/DLiPA) by Ahmed Bafkir — the original app
