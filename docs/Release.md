# Local release checklist

Run these checks from the project root on a Mac with the toolchain described in the [README](../README.md). The commands below prepare a source ZIP locally. They do not publish a release, upload a build or grant device access.

## 1. Review the candidate

- [ ] Confirm the intended source revision, the version in `script/Info.plist` and the build instructions. Review [LICENSE](../LICENSE), the copyright notice and asset ownership with the project owner before publication.
- [ ] Review every path in `script/package_source.sh`. Include all production code, tests and required resources. Keep recordings, diagnostics, signing material, local plans and build output outside the list.
- [ ] Inspect the synthetic screen and camera movies, cursor data, timing metadata and artwork. A changed asset hash stops packaging. Trace a change to its generator and review the new bytes and metadata before updating a hash.
- [ ] Run `swift test -Xswiftc -warnings-as-errors`. Record failures and skipped checks in a private test note outside the source package.

## 2. Build and inspect the ZIP

```sh
./script/package_source.sh
version=$(plutil -extract CFBundleShortVersionString raw -o - script/Info.plist)
name="Glidecut-$version"
archive="$name-source.zip"
(cd dist && shasum -a 256 -c "$archive.sha256")
unzip -Z1 "dist/$archive"
```

- [ ] Confirm the ZIP contains a single versioned folder. Its only media should be the original demo pair and artwork in `Assets/`. Verify the two demo JSON files, documentation, license and executable shell scripts are present.
- [ ] Verify the four reviewed feedback files in `.github/ISSUE_TEMPLATE/` and reject other hidden entries. Check for private text, personal identities, local paths, tokens and unexpected binaries. Exclude the website, launch materials, test evidence, local settings, Git history and compiled apps.
- [ ] Keep the archive and its checksum together. Rebuilding the same version replaces the local ZIP and checksum. A checksum verifies file integrity and does not identify the publisher.

## 3. Test a fresh extraction

Run in the same shell as step 2. The output path printed below identifies the temporary test copy.

```sh
scratch=$(mktemp -d)
printf '%s\n' "$scratch"
unzip -q "dist/$archive" -d "$scratch"
(
    set -e
    cd "$scratch/$name"
    swift build -c release --product Glidecut
    swift test -Xswiftc -warnings-as-errors
)
```

- [ ] Confirm the extracted package builds without referring back to the original checkout. Verify the app tests can open the bundled demo.
- [ ] After finishing any active take or export, run `./script/build_and_run.sh --verify` in the extracted project. Try the example, trim both ends, change the zoom and camera position, and compare an exported MP4 with the preview.
- [ ] For a hardware check, use a consenting tester and a non-sensitive desktop. Follow the README’s [live verification checklist](../README.md#live-verification-checklist). Confirm both normal and interrupted stops release the camera, microphone and screen. Verify that each requested audio source is present and stays in sync. Record any untested configurations.
- [ ] Keep personal test media outside the source package. Remove the temporary test copy when you have finished reviewing it.

## 4. Decide whether to publish

- [ ] Rebuild the package and repeat checks after any included file changes. Record the final checksum and unresolved limitations.
- [ ] Obtain explicit owner approval for the license, release contents and publication destination. Until then, keep the candidate local.
- [ ] Treat any downloadable Mac app as a separate release. The local build uses ad hoc signing. Verify distribution signing, notarization and clean-Mac installation separately before offering a ready-to-run app.
