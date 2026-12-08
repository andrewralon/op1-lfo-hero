fastlane documentation
----

# Installation

Make sure you have the latest version of the Xcode command line tools installed:

```sh
xcode-select --install
```

For _fastlane_ installation instructions, see [Installing _fastlane_](https://docs.fastlane.tools/#installing-fastlane)

# Available Actions

## iOS

### ios certs

```sh
[bundle exec] fastlane ios certs
```

Sync certificates and provisioning profiles to ~/Library/MobileDevice

### ios screenshots

```sh
[bundle exec] fastlane ios screenshots
```

Capture App Store screenshots on simulators

### ios whatif

```sh
[bundle exec] fastlane ios whatif
```

Preview what the next beta changelog would look like

### ios changelog

```sh
[bundle exec] fastlane ios changelog
```

Print commits since a beta build number: fastlane changelog since:7

### ios beta

```sh
[bundle exec] fastlane ios beta
```

Build and upload to TestFlight

### ios metadata

```sh
[bundle exec] fastlane ios metadata
```

Upload the iOS text (fastlane/metadata/: description, what's new, keywords, reviewer notes) to the version being prepared. No binary, no screenshots, no submission

### ios upload_screenshots

```sh
[bundle exec] fastlane ios upload_screenshots
```

Upload screenshots from fastlane/screenshots/ to App Store Connect (no capture)

### ios upload_media

```sh
[bundle exec] fastlane ios upload_media
```

Upload screenshots and app previews together (no capture). Screenshots are replaced; overwrite:false keeps existing previews

### ios previews

```sh
[bundle exec] fastlane ios previews
```

Upload app preview videos from fastlane/app_previews/ to App Store Connect. overwrite:false keeps what is already there (deliver skips files whose checksum matches); the default deletes the previews in EVERY device set first, so it restarts Apple's processing for all of them

### ios release

```sh
[bundle exec] fastlane ios release
```

Full release: build + upload metadata + screenshots + submit for review

----


## Mac

### mac certs

```sh
[bundle exec] fastlane mac certs
```

Create or fetch the Mac App Store certificates (Apple Distribution, Mac Installer Distribution) and profiles in match

### mac beta

```sh
[bundle exec] fastlane mac beta
```

Build the Mac app with its plug-in, upload it to TestFlight and tag mac-beta/<version>-<build>

### mac upload_screenshots

```sh
[bundle exec] fastlane mac upload_screenshots
```

Upload the Mac screenshots (fastlane/screenshots_mac/, from capture_mac_screenshots.sh) to the macOS version, replacing what is there

### mac metadata

```sh
[bundle exec] fastlane mac metadata
```

Upload the macOS text (fastlane/metadata_mac/) to the macOS version being prepared. No binary, no screenshots, no submission

----

This README.md is auto-generated and will be re-generated every time [_fastlane_](https://fastlane.tools) is run.

More information about _fastlane_ can be found on [fastlane.tools](https://fastlane.tools).

The documentation of _fastlane_ can be found on [docs.fastlane.tools](https://docs.fastlane.tools).
