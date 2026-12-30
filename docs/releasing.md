# Releasing

## One-off decisions

- **Signing.** Without a *Developer ID Application* certificate (Apple Developer Program, US$99/year) the app is
  signed ad-hoc: fine on the Mac that built it, but other Macs show a Gatekeeper warning and users must
  approve the app in System Settings → Privacy & Security. For smooth installs you need that certificate **and notarization**.
- **Where it lives.** The Homebrew steps below assume a public GitHub repository.

## Cut a release

```sh
echo 0.3.3 > VERSION                         # 1. bump
scripts/test.sh                              # 2. tests
scripts/build-app.sh                         # 3. dist/Trax.app (ad-hoc signed)
scripts/make-dmg.sh                          # 4. dist/Trax-0.3.3.dmg  (prints its sha256)
git tag v0.3.3 && git push --tags            # 5. tag
```

Attach `dist/Trax-<version>.dmg` to a GitHub release for that tag.

### Signed and notarized

```sh
# once: store notarization credentials in the keychain
xcrun notarytool store-credentials trax --apple-id you@example.com --team-id TEAMID --password <app-specific-password>

export CODESIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)"
export NOTARY_PROFILE=trax
scripts/build-app.sh                         # signs with hardened runtime
scripts/make-dmg.sh --notarize               # submits, waits, staples the ticket
```

Verify before publishing: `spctl --assess --type open --context context:primary-signature -v dist/Trax-<v>.dmg`
should say *accepted*. (`notarytool`, `stapler` and `codesign` are part of the Xcode tools; they were not exercised
in this repository's own test runs because no Developer ID was available. Treat this section as a checklist, not as
verified output.)

## Homebrew

Homebrew installs GUI apps with a **cask**, which downloads the DMG from your release and copies the app. Users
then run:

```sh
brew install --cask <you>/tap/trax
```

What you need, and what's already prepared:

1. **A public GitHub repository** for the code and a **release** carrying `Trax-<version>.dmg` (above).
2. **A tap**: a second GitHub repository named `homebrew-tap` (the `homebrew-` prefix is required). It holds
   `Casks/trax.rb`. You don't need Homebrew installed to create it; it's just a git repository.
3. **The cask file.** `packaging/homebrew/trax.rb.in` is the template and `scripts/render-cask.sh` fills in the
   version and the DMG's sha256:

   ```sh
   REPO=you/trax scripts/render-cask.sh      # writes dist/trax.rb (and checks Ruby syntax)
   ```
   Copy `dist/trax.rb` to `Casks/trax.rb` in the tap, commit, push. Repeat for each release (the
   version and sha256 change; the DMG's URL is derived from the version).
4. **Gatekeeper.** Homebrew downloads with the quarantine flag set, so an ad-hoc-signed app triggers the same
   warning as a manual download. A personal tap tolerates that (the README says how to approve the app), but
   Homebrew's official cask repository expects apps to be signed and notarized, so submitting there requires the
   Developer ID steps above.

**What has and hasn't been tested.** The template renders, its Ruby parses, and the DMG it points at is built and
verified by `scripts/make-dmg.sh`. Homebrew itself was **not** installed on the machine this was prepared on, so
`brew audit --cask`, `brew install --cask` and `brew style` have never been run against it. Run
`brew audit --new --cask trax` from a machine with Homebrew before announcing it.

**Not recommended: a source formula.** A formula would build from source on every user's machine, which needs a
full Swift toolchain, takes minutes, and can't produce a `.app` bundle cleanly. The cask is the right tool.

### What users should know

`brew uninstall --cask trax` removes the app. `brew uninstall --zap --cask trax` also removes `~/.trax`.
Secrets stored in the Keychain are never removed automatically.
