# Changelog

All notable changes to this project are documented in this file.

## [0.8.1+7] - 2026-12-27

### Changed

- The redesigned interface brings local and remote services together in one directory, grouped by device.
- Search for devices and services, filter by service status, and save services to Favorites.
- From the directory, you can start a service, open a web service in your browser, or connect and copy the local address.
- The Apply Service dialog now preselects the device you're viewing.

### Fixed

- You can stop local port forwarding even when its status is unconfirmed and the remote device is offline.

## [0.8.1+6] - 2026-11-17

### Security

- Bundle [Fungi core 0.8.1](https://github.com/enbop/fungi/releases/tag/v0.8.1) with Wasmtime and Rustls security fixes.
- Build with Flutter 3.47.9 and Dart 3.13.7 to fix TLS certificate validation on affected platforms.
- Update the Android file picker to fix file path handling and remove Apache Tika.
- Update Android build tooling to Gradle 8.14.7 and Kotlin 2.4.21.

## [0.8.0+5] - 2026-10-08

### Added

- Optional start after applying a service, with final running-state verification.

### Changed

- Bundle Fungi core 0.8.0 and support the 0.8.x daemon API line.
- Show structured apply outcomes, including unchanged definitions and partially completed updates.

### Fixed

- Return completed service apply results without waiting for list refreshes, and bound list requests with timeouts.

### Removed

- Advanced tab and obsolete managed Docker runtime UI.

## [0.7.1+4] - 2026-08-29

### Changed

- Updated the bundled daemon and minimum compatible daemon version to Fungi 0.7.1.
- The bundled daemon now restores and refreshes remote services without delaying startup, retains cached observations after refresh failures, and applies bounded request timeouts.
- Remote device refreshes now run in the background so unavailable or untrusted devices do not block app actions.

### Fixed

- Remote connection failures now show a concise, consistent message while preserving cached service information.

## [0.7.0+3] - 2026-07-12

### Added

- Device and service management aligned with the Fungi 0.7.0 workflow.
- Service recipes for applying services locally or to a saved device.

### Changed

- Updated the bundled core and gRPC integration for Fungi 0.7.0.
- Simplified navigation around devices, services, and local access.

### Removed

- Removed legacy file transfer, data tunnel, and obsolete compatibility UI.

## [0.6.1+2] - 2026-04-09

### Fixed
- Improved macOS window restore behavior when reopening from the Dock or tray after hiding or minimizing the main window.

### Changed
- Added release workflow support to trigger Homebrew tap updates after tagged releases.

## [0.6.1] - 2026-04-07

### Changed
- Support for fungi daemon v0.6.1, including the new service management and relay configuration.
- Refactored the main tabs into `Home`, `Peers`, `Local`, and `Settings`.
- Marked old file transfer module as deprecated.

## [0.5.1] - 2026-03-04

### Added

- Daemon process exit handling and related app-side behavior improvements.
- Log viewer styling enhancements for better readability.

### Fixed

- Corrected `--fungi-dir` path handling after `0.5.0`.

## [0.5.0] - 2026-03-02

### Added

- Logging system settings page UI for configuring and managing app-side logging behavior.

### Changed

- First independent release of `fungi-app` as a standalone repository.
- Version aligned with `fungi` core daemon release `0.5.0`.
