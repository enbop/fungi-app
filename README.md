# Fungi App

The official graphical interface for managing devices and services on a [Fungi](https://github.com/enbop/fungi) network.

On macOS, we recommend installing Fungi App through our Homebrew tap:

```bash
brew tap enbop/fungi
brew install --cask fungi-app
```

For the nightly channel instead:

```bash
brew tap enbop/fungi
brew install --cask fungi-app-nightly
```

## Architecture

Fungi App communicates with the underlying `fungi` binary via **gRPC**. The app can start and stop an app-managed daemon, or connect to a compatible daemon that was already started by the user.

## Versioning

Stable App versions use `X.Y.Z+N`, for example `0.8.1+6`. The first three numbers
match the Core release pinned in `FUNGI_VERSION`. The App build number `N`
increases with every release, even when the Core version stays the same.

This app supports the Fungi `0.8.x` daemon API line and bundles `0.8.1`.

## Upgrading services to 0.8

The service directory supports Wasmtime applications and existing host TCP services.
Docker container management is no longer supported. Manage host applications or
containers separately and expose them through a TCP service.

To upgrade an old File Browser Lite or WebDAV service, open **+ → Add service**.
**Recipe** is selected by default. Choose the updated recipe from
**Community recipes** and enter the existing instance name on the same device.
To use a custom definition, select **Service file**.

Core preserves the service ID and app data for a same-name apply. Review custom
mounts and settings before replacing the service definition. Refreshing the
recipe catalog alone does not upgrade installed services, and removing
`run.mode` alone does not upgrade old Wasmtime HTTP components.

**Start after applying** applies the definition, starts the service, and verifies
its running state. If startup fails, the dialog reports that the definition was
applied and shows the failure and final state. For TCP services, starting enables
Fungi access; it does not start the external host application.

## Development

### Prerequisites

1.  **Flutter SDK**: Use Flutter `3.47.9`, matching the CI toolchain and dependency lockfile.
2.  **Fungi Artifacts**: download the matching core binary and proto:
    ```bash
    scripts/fetch_core_artifacts.sh --channel stable
    ```
    Use `--platform android` for Android, or `--platform all` to prepare every packaged target. Artifacts are placed under `fungi-artifacts/<channel>/<platform>/<arch>/`. For nightly builds, fetch the nightly channel explicitly.
3.  **macOS**: If you're building on macOS, install CocoaPods (required for macOS Flutter plugins):
    ```bash
    brew install cocoapods
    pod setup
    ```

### Code Generation

If you modify the `.proto` definitions, regenerate the Dart gRPC code:

```bash
# Install protoc_plugin
dart pub global activate protoc_plugin 21.1.2

# Update path
export PATH="$PATH:$HOME/.pub-cache/bin"

# Regenerate gRPC code
protoc --dart_out=grpc:lib/src/grpc/generated -Ifungi-artifacts fungi-artifacts/fungi_daemon.proto
dart format lib/src/grpc/generated
```

### Running the App

```bash
flutter pub get
FUNGI_APP_CHANNEL=stable flutter run --dart-define=FUNGI_APP_CHANNEL=stable
```

For Android development builds with the stable artifacts, select the stable flavor:

```bash
flutter run --flavor stable --dart-define=FUNGI_APP_CHANNEL=stable
```

To preview the service directory with sample data and no daemon, run
`flutter run -d chrome -t lib/main_preview.dart`.

### Distribution Build

```bash
scripts/build_macos_dist.sh
scripts/build_linux_dist.sh
scripts/build_windows_dist.sh
scripts/build_android_dist.sh
```

Stable builds must opt in explicitly:

```bash
scripts/build_macos_dist.sh --channel stable
```

### Check a stable build before release

The repository owner can enable the read-only checks by setting the Actions
variable `ENABLE_PREPARE_RELEASE` to `true` on the official repository. Leave
it unset to keep the checks disabled. No signing or publishing secrets are
required.

After merging a versioned PR into protected `master`, wait for Tests on the
merge commit. The authorized development account (`enbop-dev`) can then post
`/prepare-release` as a new, unedited comment on that PR while it is still
the tip of `master`. Both the PR head and the push must have passed all
official Tests jobs on their first attempt. The stable Core pin, changelog,
version and increasing Android build number must pass the release checks.

Look for a successful **verify** job in **Prepare App release**. A skipped
workflow does not count. The workflow checks Linux x64, macOS arm64 and x64,
Windows x64 and Android arm64. Only five JSON reports are uploaded, each
with the source, CI runs, Core snapshot and local package digest. Reports
are publicly readable and expire after seven days. No application binaries
are retained.

These checks do not reserve a tag or authorize a release. The Android APK
has no release signature, and signing changes its digest. The existing
owner-only `/release` path still rebuilds, signs Android, checks the final
packages and rechecks version availability including drafts. `/nightly` is
unchanged. After fixing a failed check, post a new comment.

## AI assistance
This project has primarily been developed with AI assistance, and its code is reviewed and tested by the maintainer.

## License

Apache License 2.0
