import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// A device ID copied from a dialog supersedes a pending service Attach, too.
class WorkspaceClipboard {
  WorkspaceClipboard._();

  static WorkspaceClipboard? _latest;

  static WorkspaceClipboard begin() => _latest = WorkspaceClipboard._();

  bool get current => identical(this, _latest);

  Future<void> write(
    BuildContext context,
    String value,
    String success, {
    ValueChanged<String>? feedback,
  }) async {
    if (!current) return;
    var message = success;
    try {
      await Clipboard.setData(ClipboardData(text: value));
    } catch (_) {
      message = 'Copy unavailable. Check clipboard access and try again.';
    }
    if (context.mounted && current) {
      if (feedback != null) {
        feedback(message);
        return;
      }
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
    }
  }
}
