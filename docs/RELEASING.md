# Releasing

What a build carries, what the numbers in it mean, and which of them anything actually reads.

---

## Version fields

| Field | Source | Meaning |
|---|---|---|
| `MARKETING_VERSION` | `app/project.yml`, edited by hand | the release number |
| `CURRENT_PROJECT_VERSION` | `github.run_number`, passed to `xcodebuild` | build identity |

`MARKETING_VERSION` stays a decision. Nothing bumps it automatically, and the rebuild has not settled whether it continues upstream DLiPA's numbering — which is the same reason there is no `CHANGELOG.md` yet.

`CURRENT_PROJECT_VERSION` used to matter at runtime: the kbsync cache was cleared by `CFBundleVersion + "/" + CFBundleShortVersionString`, and since the bundle version is the CI run number, every new build threw the blob away and paid for a regeneration before its first download. The app now compares `CFBundleShortVersionString` alone. The field still changes on every run and still appears in the bundle; nothing reads it.

## The artifact

`DLiPARebuild-<digest>.ipa`, where `<digest>` is the first 8 hex characters of the **sha256 of the executable inside the bundle** — a digest of the file, not of the commit. That is what the name is for: a copy downloaded from an earlier run cannot be mistaken for the current build, because it is a different binary.

The workflow uploads an IPA SHA-256 sidecar with the candidate. Packaging checks every hash in CodeResources before copying the app and again inside the completed ZIP. The sealed bundle guard fails on unexpected files and never deletes resources after sealing.

`Payload/DLiPARebuild.app/BuildID.txt` is the file that answers "which commit is this". The workflow writes it, and the app logs its contents at launch. It also records Xcode, iPhoneOS SDK, Go, gomobile and gobind versions. Both mobile tools are installed at the version selected by `sapbridge/go.mod`. Use BuildID instead of probing the Mach-O for strings: Swift merges string literals, so a build can lack a probe string it logically contains.

## Signing and install

The workflow builds with `CODE_SIGNING_ALLOWED=NO` and then seals the executable with `ldid` and a fixed entitlement set — `get-task-allow`, `allow-jit`, `allow-unsigned-executable-memory`, `disable-library-validation`, `private.cs.debugger`, `kernel.increased-memory-limit`. There is no certificate and no provisioning profile inside the IPA.

TrollStore installs that bundle as it stands, entitlements included. A tool that re-signs with an Apple ID replaces the set with whatever the profile allows, and the app has not been tested under the resulting memory and debugging limits. The supported installation instructions therefore distinguish TrollStore device evidence from the unverified AltStore and Sideloadly environments.

## Candidate acceptance

Use [the candidate checklist](release-candidate.md) to bind device results to the exact commit, BuildID and IPA checksum. A successful workflow or package inspection is build evidence; device acceptance remains separate. Keep `release_tag` empty when building a candidate for testing.

## What must not be published

The four Apple binaries the signer needs are fetched from Apple on the device and are never bundled, committed or attached to a release — see the asset gate in `README.md` and the reasoning in `NOTICE`.
