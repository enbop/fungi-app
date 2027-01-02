import 'dart:ui';

/// Logical pixels shared by the directory and the initial desktop window.
abstract final class DirectoryLayout {
  static const sidebar = 236.0;
  static const detail = 270.0;
  static const divider = 1.0;
  static const gutter = 16.0;
  static const searchLimit = 360.0;
  static const filterWidth = 96.0;
  static const labelWidth = 72.0;
  static const filterGap = 12.0;
  static const sortGap = 8.0;
  static const _fixed = sidebar + divider + 2 * gutter + filterGap + sortGap;

  // Search icon, Clear and Options plus eight ems of editable text.
  static const _search = 3 * 40 + 8 * 14;
  static const sidebarThreshold = _fixed + _search + 2 * filterWidth;

  // When details open, the toolbar can drop icons and shorten its hint.
  static const detailsThreshold =
      _fixed + 176 + 2 * labelWidth + divider + detail;

  static const preferredWidth =
      _fixed + searchLimit + 2 * filterWidth + divider + detail;

  static bool showsSidebar(Size size) =>
      size.width >= sidebarThreshold && size.height >= 480;

  static bool showsDetailsPane(Size size) =>
      size.width >= detailsThreshold && size.height >= 480;
}
