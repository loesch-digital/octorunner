# Release and signing

For development acceptance before a release, use the [local Xcode / Debug workflow](10-development-and-acceptance.md). It does not require installing the app through Homebrew or using release signing secrets. The same guide covers installing the signed release ZIP directly.

GitHub releases require a Developer ID Application signature, Apple's accepted
notarization, a stapled ticket, and a successful Gatekeeper assessment. The final
ZIP is created after these checks. Missing credentials or any failed check stops
publication. The Homebrew cask no longer removes quarantine attributes.

## One-time setup

The existing Developer ID certificate and private key live encrypted in the
Fastlane Match repository. The release runner imports them into a temporary
keychain with `fastlane mac sync_certificates` in readonly mode.

Add the following repository secrets under **Settings → Secrets and variables → Actions**.

| Secret | Value |
| --- | --- |
| `MATCH_GIT_URL` | Existing Match repository URL. An Actions variable also works. |
| `MATCH_PASSWORD` | Existing Match repository encryption password |
| `MATCH_GIT_TOKEN` | Unmodified fine-grained GitHub token with Contents read access to the Match repository |
| `APP_STORE_CONNECT_API_KEY_CONTENT` | Unmodified contents of the team App Store Connect API private key (`.p8`) |
| `APP_STORE_CONNECT_API_KEY_ID` | API Key ID |
| `APP_STORE_CONNECT_API_KEY_ISSUER_ID` | Team API Issuer ID |

Paste the token directly into the secret. The release
script encodes it for Match and masks the derived value in GitHub Actions logs.
The repository access token needs Contents read permission on the Match repository.
The OctoRunner workflow's default `GITHUB_TOKEN` cannot read another private
repository. Use a team API key authorized for notarization on the same Apple team
as the Developer ID certificate.

Never commit private keys or paste passwords or tokens into chat. The signing
script deletes its temporary keychain and decoded notarization key on exit.
GitHub release signing uses `scripts/sign-and-notarize.sh`. The Match lane is
read-only on every machine, so it never creates a certificate.

## Sign the background helper and app

For v0.8 and later, the release build embeds the executable at
`OctoRunner.app/Contents/MacOS/OctoRunnerBackgroundMonitor`. The release script
requires it to be present and executable. It signs the helper first, then the app
bundle, with the same existing Developer ID Application identity. Both signatures
use the hardened runtime and a secure timestamp. Only the outer app receives
`App/OctoRunner.entitlements`. The helper uses no Apple account capabilities or
provisioning profile. The release runner then submits the signed app for
notarization, staples the ticket, and checks Gatekeeper before creating the ZIP.

To reproduce the signing steps locally, build the Release configuration and work
on a copy of the app bundle. Set `SIGNING_IDENTITY` to the local Developer ID
Application identity and `APP_PATH` to the copy's path. Run these commands from
the repository root with the identity available in your local Keychain search list.

```bash
HELPER_PATH="$APP_PATH/Contents/MacOS/OctoRunnerBackgroundMonitor"
codesign --force --sign "$SIGNING_IDENTITY" --options runtime --timestamp "$HELPER_PATH"
codesign --force --sign "$SIGNING_IDENTITY" --options runtime --timestamp \
  --entitlements App/OctoRunner.entitlements "$APP_PATH"
codesign --verify --deep --strict --verbose=2 "$APP_PATH"
codesign --display --verbose=2 "$HELPER_PATH"
```

The helper's signature shows the `runtime` flag and a `Timestamp`. Signature
inspection can reveal the identity's account name and team ID. Share redacted
output only. For notarization, stapling, and public distribution, use the release
workflow with its configured GitHub secrets.

## What happens automatically

| Event | Result |
| --- | --- |
| Push to a branch | Nothing. |
| Pull request to `main` | CI builds and tests. Nothing is published. |
| Merge into `main` | CI builds and tests. If the website, `README.md` or its two pictures changed, the website is deployed. No release. |
| Dependabot pull request | After green CI, minor and patch updates of GitHub Actions are merged and `main` is tested. Fastlane updates and major updates wait for a person. No release. |
| Tag `v*` pushed | The release workflow tests, signs, notarizes, publishes the GitHub release, and updates Homebrew. |

## Publish a release

Only a tag that a person pushes starts a release.

1. Write `docs/releases/vX.Y.Z.md` and merge it into `main` with the changes. Without that file, GitHub generates the notes.
2. Wait until CI on `main` is green.
3. Tag the commit on `main` and push the tag.

   ```sh
   git fetch origin
   git tag vX.Y.Z origin/main
   git push origin vX.Y.Z
   ```

The tag is the only place for the version number. The workflow writes it into the app.

- A tag whose commit is not on `main` stops before the build.
- Only the highest stable version becomes the latest release and reaches Homebrew. An older version, for example a fix for an old line, is published without that.
- A published archive is never replaced, because Homebrew checks its SHA-256 digest. If a step after publishing fails, use **Re-run jobs**: the second run takes the published archive and finishes the Homebrew update.
- If the workflow fails before publishing, re-run it when the cause was temporary. If the code has to change, use a new patch version.
- If Apple rejects the notarization, the log shows the submission ID and Apple’s reasons.

## Pinned tools

Actions are pinned to commits, Fastlane by `Gemfile.lock` with checksums, and XcodeGen by version and checksum in `scripts/install-xcodegen.sh`. Dependabot proposes updates for actions and Fastlane. Update XcodeGen by hand. The workflow holds GitHub’s SSH host key from [GitHub’s metadata](https://api.github.com/meta).

CI temporarily uses GitHub's `macos-26-intel` image with Xcode 26.6 while [hosted ARM jobs expire before assignment](https://github.com/actions/runner-images/issues/15616). Tests run natively on Intel. The Release build cross-compiles for Apple Silicon. Releases use `xcode-27` with Xcode 27.2. Once GitHub assigns those jobs reliably, restore the release toolchain in CI and update the artifact names and workflow test together.

Never give a self-hosted runner of this repository either hosted label: pull requests from forks could then run on it. `.github/actionlint.yaml` lists `xcode-27` because actionlint does not know it. actionlint 1.7.12 also reports the valid key `queue` in `release.yml`.

## Test time limits

Swift tests run through `scripts/run-swift-tests.py`. After 120 seconds without output, or 10 minutes in total, it samples the hanging test processes, stops only its own processes, and exits with status 124. The log and samples are uploaded as an artifact. CI jobs stop after 20 minutes and releases after 60, including 30 minutes for the notarization.

## Verification

```bash
python3 -m unittest discover -s scripts/tests -v
codesign --verify --deep --strict --verbose=2 /path/to/OctoRunner.app
xcrun stapler validate /path/to/OctoRunner.app
spctl --assess --type execute --verbose=2 /path/to/OctoRunner.app
```

The unit tests exercise success and rejection paths with command stubs. Verify
the certificate and notarization with a real release using Apple credentials. [Apple: Notarizing macOS software before distribution](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution).

## Prereleases

Validated tags may also use `vX.Y.Z-beta.N` or `vX.Y.Z-rc.N` (positive N).
`scripts/release_tools.py` separates the complete release version from Apple's
numeric `CFBundleShortVersionString` / `CFBundleVersion`. Before signing, it
checks the built bundle identity and numeric versions, then writes the complete
version into `OctoRunnerReleaseVersion`. The app uses this value for display and
SemVer update checks. A generic `INFOPLIST_KEY_` build setting did not preserve the custom
key in the verified local Xcode build, so stamping is explicit.

Prereleases are published with `--prerelease --latest=false`, use reviewed notes
from `docs/releases/<tag>.md` when available, and skip the stable Homebrew tap.
They retain the same Developer ID/notarization/Gatekeeper requirements. Direct
ZIP installation is their acceptance path. Stable releases keep the Homebrew
upgrade check. No archive or existing release is replaced.
