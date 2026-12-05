# Releasing

What a build carries, what the numbers in it mean, and which of them anything actually reads.

---

## Version fields

| Field | Source | Meaning |
|---|---|---|
| `MARKETING_VERSION` | `app/project.yml`, edited by hand | the release number |
| `CURRENT_PROJECT_VERSION` | `github.run_number`, passed to `xcodebuild` | build identity |

The rebuild starts its own release sequence at `1.0.0`. `MARKETING_VERSION` is edited deliberately; CI continues to assign increasing build numbers, including when moving from the earlier `1.4.1` candidates to `1.0.0`. The bundle identifier stays `com.a23bc.dliparebuild`, preserving the installed app's data container during a TrollStore replacement.

Kbsync cache compatibility is tracked by `KBSyncCachePolicy.revision`, independently of both bundle version fields. Revision 1 adopts the known `1.4.1` candidate cache without regeneration; unknown older caches and explicit schema mismatches are cleared. Increment that revision when the guest/blob assumptions change. Identity resets and actual rejected blobs still use their existing invalidation paths.

Resolved historical version titles have a separate `version-titles-v1.json` cache under Caches. It contains only app IDs, external version IDs and successful labels. Opening a history seeds labels from both that cache and the list response; the viewport schedules remaining work and cancels offscreen requests. The Go bridge prepares the original Store body/proof, then URLSession performs the cancellable network wait outside the guest lock. No metadata read stores sinfs or package metadata.

## The artifact

`DLiPARebuild-<digest>.ipa`, where `<digest>` is the first 8 hex characters of the **sha256 of the executable inside the bundle** — a digest of the file, not of the commit. That is what the name is for: a copy downloaded from an earlier run cannot be mistaken for the current build, because it is a different binary.

The workflow uploads an IPA SHA-256 sidecar with the candidate. Packaging checks every hash in CodeResources before copying the app and again inside the completed ZIP. The sealed bundle guard fails on unexpected files and never deletes resources after sealing.

`Payload/DLiPARebuild.app/BuildID.txt` is the file that answers "which commit is this". The workflow writes it, and the app logs its contents at launch. It also records Xcode, iPhoneOS SDK, Go, gomobile and gobind versions. Both mobile tools are installed at the version selected by `sapbridge/go.mod`. Use BuildID instead of probing the Mach-O for strings: Swift merges string literals, so a build can lack a probe string it logically contains.

## Signing and install

The workflow builds with `CODE_SIGNING_ALLOWED=NO` and then seals the executable with `ldid` and a fixed entitlement set — `get-task-allow`, `allow-jit`, `allow-unsigned-executable-memory`, `disable-library-validation`, `private.cs.debugger`, `kernel.increased-memory-limit`. There is no certificate and no provisioning profile inside the IPA.

TrollStore installs that bundle as it stands, entitlements included. A tool that re-signs with an Apple ID replaces the set with whatever the profile allows, and the app has not been tested under the resulting memory and debugging limits. The supported installation instructions therefore distinguish TrollStore device evidence from the unverified AltStore and Sideloadly environments.

## Native licence acquisition

Free purchases go through the existing AMSPurchaseRequestEncoder with the native sign-in client version and the account's passwordToken. Swift passes the account and bag instead of serializing its own purchase plist. The encoder supplies authenticated-buy context and client headers. One resident guest is reused; purchase does not open the download guest before kbsync generation. Server responses remain authoritative, and an earlier response cannot confirm a later failed request.

The encoder regression uses a recorder transport and fixture credentials. To run it with pinned local assets, set DSH_SAP_ASSET_DIR and run go test ./internal/store/emulator -run TestPurchaseNativeEncodingOffline -count=1 -timeout 180s from sapbridge. It never submits a real purchase. The ordinary Go suite covers the bridge input, price restrictions, endpoint validation and compressed failure preservation without needing assets.

## Candidate acceptance

Use [the candidate checklist](release-candidate.md) to bind device results to the exact commit, BuildID and IPA checksum. A successful workflow or package inspection is build evidence; device acceptance remains separate. Keep `release_tag` empty when building a candidate for testing.

## What must not be published

The four Apple binaries the signer needs are fetched from Apple on the device and are never bundled, committed or attached to a release — see the asset gate in `README.md` and the reasoning in `NOTICE`.
