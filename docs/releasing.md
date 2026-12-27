# Versioning and releasing

## Version numbers

Cleanshot Z has two numbers in `Info.plist`:

- **`CFBundleShortVersionString`** is the version people see, like `0.2.0`. It follows [Semantic Versioning](https://semver.org): `major.minor.patch`.
- **`CFBundleVersion`** is the build number, a whole number that goes up by one with every release. Sparkle compares this number to decide whether an update is newer, so it never goes down or repeats, even when the version is reused or changes in an odd way.

`release.sh` sets both. Don't change them by hand.

While the version starts with `0.`, the app isn't considered stable:

| Change | Bump | Example |
| --- | --- | --- |
| A new feature, a change in behavior, or anything that needs permissions granted again | minor | 0.2.0 → 0.3.0 |
| Bug fixes only | patch | 0.2.0 → 0.2.1 |

From `1.0.0` on, a major bump is for changes that break what people rely on, such as a bundle ID change, dropped settings or a raised minimum macOS version. Features are minor and fixes are patch.

Each release is tagged `v<version>`, like `v0.2.0`, on the commit that sets that version.

## Making a release

1. Merge everything for the release into `main` and pull it.
2. Test the items under "Not verified on a live screen" in `BACKLOG.md` that the release touches.
3. Do a dry run. It builds a universal (Apple silicon and Intel) app, the DMG and the appcast into `.build/release/`, and leaves `Info.plist` as it was:

   ```sh
   ./release.sh 0.2.0
   ```

   Open the DMG and run the app from it once.
4. Publish:

   ```sh
   ./release.sh 0.2.0 --publish
   ```

   This runs `./lint.sh` first and stops on any finding. Then it commits `Release - 0.2.0` with the new version and build number, tags `v0.2.0`, pushes `main` and the tag, and creates the GitHub release with `Cleanshot-Z-0.2.0.dmg` and `appcast.xml` attached. GitHub writes the release notes from the merged pull requests. Edit them on the release page if needed.

   Last, it updates the Homebrew cask in [esafirm/homebrew-tap](https://github.com/esafirm/homebrew-tap): it clones the tap into `.build/homebrew-tap`, sets `version` and `sha256` in `Casks/cleanshot-z.rb`, and pushes `Cleanshot Z - Update to 0.2.0`. Installed copies update through Sparkle, so the cask only matters for new installs.

## How updates reach people

The app reads its update feed from `https://github.com/esafirm/cleanshot-z/releases/latest/download/appcast.xml`, which is always the `appcast.xml` of the newest release. Sparkle downloads the DMG it points to, checks it with the EdDSA public key in `Info.plist` (`SUPublicEDKey`), and checks that the new app has the same code signature as the installed one.

The feed and the DMG are only reachable while the repository is public. While it's private, update checks fail without saying anything and the release page needs a GitHub login. To keep the code private, publish releases to a separate public repository instead and change `repo` in `release.sh` and `SUFeedURL` in `Info.plist`.

## Signing material

Everything that signs a release lives in `~/Library/Application Support/Cleanshot Z/Signing/`, outside the repository:

| File | What it's for |
| --- | --- |
| `local.keychain-db`, `passphrase` | The keychain that holds the "Cleanshot Z Local Code Signing" certificate, valid until 2036. `build-app.sh` signs with it. |
| `identity.p12`, `identity.pem`, `identity.key` | The same certificate and key, exported. |
| `sparkle_private_key` | The EdDSA key that signs updates. A copy is in the login keychain under the account `cleanshot-z`. |

**Never commit these files.** Anyone who has them can sign an app that macOS and Sparkle accept as Cleanshot Z, and every installed copy would accept it as an update.

**Back the folder up** to a password manager or an encrypted drive. If the certificate is lost, every user has to allow screen recording, Accessibility, camera and microphone again after the next update. If the Sparkle key is lost, installed copies reject every future update and people have to download the new version by hand.

To set this up on another Mac, copy the folder to the same path. Run `generate_keys -f sparkle_private_key --account cleanshot-z` from `.build/artifacts/sparkle/Sparkle/bin/` only if you also want the key in that Mac's keychain. `release.sh` reads the file directly.

### Why the certificate is self-signed

The certificate isn't from Apple, so macOS still blocks the app the first time it's opened from a download. A stable certificate still matters, because macOS ties privacy permissions to the signature, and they stay granted across updates as long as the signature stays the same.

A Developer ID certificate from the Apple Developer Program ($99 a year), with notarization, would remove the first-open warning. Switching to it changes the signature once, so everyone grants permissions again one time.

## Installing from the DMG

1. Open the DMG and drag Cleanshot Z to Applications.
2. Open it. macOS says it can't verify the developer. Click **Done**.
3. Open **System Settings → Privacy & Security**, scroll to Security, and click **Open Anyway** next to Cleanshot Z. Confirm with your password.

Updates installed by Sparkle don't need this again.

## Download page

`site/` holds the page at [cleanshotz.menolakngantor.fyi](https://cleanshotz.menolakngantor.fyi/). It is plain HTML, CSS and JavaScript with no build step, served by Cloudflare Workers.

- The version, size and direct DMG link come from the latest GitHub release when the page loads, so a release needs no change here. If GitHub can't be reached, the buttons open the latest release page.
- Preview it with `pnpm dlx wrangler dev` in `site/`, and publish it with `pnpm dlx wrangler deploy`.
- The app pictures in `site/public/img/` are renders of the debug build's demo states. Set `CLEANSHOTZ_DEMO`, `CLEANSHOTZ_DEMO_IMAGES`, `CLEANSHOTZ_DEMO_BACKDROP` and `CLEANSHOTZ_DEMO_OUT`, listed above `showDemo` in `AppController.swift`. Also set `CFFIXED_USER_HOME` to an empty folder, because starting the app applies the default limits to your real Capture History.

## Continuous integration

`.github/workflows/build.yml` runs `./lint.sh`, builds the app and runs the unit tests on every push to `main` and every pull request. Every commit on `main` keeps its own run, so publishing a release doesn't cancel the build before it. If GitHub has no free Mac for 15 minutes the job stops without building. Re-run it with `gh run rerun <run id> --failed`.
