import 'dart:ui' show SemanticsRole;

import 'package:flutter/gestures.dart' show kDoubleTapTimeout;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Wait through both animations so opening and closing taps cannot confirm
/// a destructive action or hit a newly exposed control.
Future<bool> showDirectoryConfirmation(
  BuildContext context, {
  required String title,
  required String action,
  required String note,
  Widget? identity,
  bool destructive = false,
}) async {
  final route = RawDialogRoute<bool>(
    barrierDismissible: false,
    transitionDuration: kDoubleTapTimeout,
    pageBuilder: (dialog, animation, _) {
      final theme = Theme.of(dialog);
      void cancel() {
        if (animation.isCompleted && ModalRoute.of(dialog)!.isCurrent) {
          Navigator.pop(dialog, false);
        }
      }

      return CallbackShortcuts(
        bindings: {const SingleActivator(LogicalKeyboardKey.escape): cancel},
        child: AlertDialog(
          scrollable: true,
          insetPadding: const EdgeInsets.all(20),
          constraints: const BoxConstraints(minWidth: 360, maxWidth: 420),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
          ),
          titlePadding: const EdgeInsets.fromLTRB(18, 18, 18, 0),
          contentPadding: const EdgeInsets.fromLTRB(18, 10, 18, 14),
          title: Text(title, style: theme.textTheme.titleLarge),
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (identity != null) ...[identity, const SizedBox(height: 10)],
              Text(note),
              const SizedBox(height: 12),
              // Large text and the keyboard can leave less height than the
              // actions alone require. Keep them in the same scroll view.
              OverflowBar(
                alignment: MainAxisAlignment.end,
                overflowAlignment: OverflowBarAlignment.end,
                spacing: 8,
                overflowSpacing: 4,
                children: [
                  TextButton(
                    autofocus: true,
                    onPressed: cancel,
                    child: const Text('Cancel'),
                  ),
                  FilledButton(
                    style: destructive
                        ? FilledButton.styleFrom(
                            backgroundColor: theme.colorScheme.error,
                            foregroundColor: theme.colorScheme.onError,
                          )
                        : null,
                    onPressed: () {
                      if (animation.isCompleted &&
                          ModalRoute.of(dialog)!.isCurrent) {
                        Navigator.pop(dialog, true);
                      }
                    },
                    child: Text(action),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    },
  );
  final result = await Navigator.of(context, rootNavigator: true).push(route);
  await route.completed;
  return result ?? false;
}

Future<bool> showDiscardChanges(BuildContext context) =>
    showDirectoryConfirmation(
      context,
      title: 'Discard changes?',
      action: 'Discard',
      note: 'Your unsaved changes will be lost.',
      destructive: true,
    );

/// Compact screens use all the space above the keyboard. A long form can
/// grow into that space without changing routes or losing input.
Future<T?> showDirectoryPanel<T>(
  BuildContext context,
  Widget child, {
  bool enableDrag = true,
  bool showDragHandle = false,
}) {
  if (MediaQuery.sizeOf(context).width >= 600) {
    return showDialog<T>(
      context: context,
      builder: (_) => Dialog(
        insetPadding: const EdgeInsets.all(20),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        clipBehavior: Clip.antiAlias,
        child: SizedBox(width: 424, child: child),
      ),
    );
  }
  return showModalBottomSheet<T>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    enableDrag: enableDrag,
    showDragHandle: showDragHandle,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (context) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: child,
    ),
  );
}

class DirectoryPanel extends StatelessWidget {
  const DirectoryPanel(this.title, this.children, {super.key, this.action});
  final String title;
  final List<Widget> children;
  final Widget? action;

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    child: LayoutBuilder(
      builder: (context, constraints) {
        // On a short landscape screen let the action scroll with the form.
        final pin =
            action != null &&
            constraints.maxHeight >=
                120 + MediaQuery.textScalerOf(context).scale(48);
        final inset = MediaQuery.sizeOf(context).width < 600 ? 16.0 : 20.0;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Flexible(
              child: SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(inset, 8, inset, pin ? 12 : 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Semantics(
                            header: true,
                            child: Text(
                              title,
                              style: Theme.of(context).textTheme.titleLarge,
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: 'Close',
                          onPressed: () => Navigator.maybePop(context),
                          icon: const Icon(Icons.close),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    ...children,
                    if (!pin && action != null) ...[
                      const SizedBox(height: 12),
                      action!,
                    ],
                  ],
                ),
              ),
            ),
            if (pin)
              Padding(
                padding: EdgeInsets.fromLTRB(inset, 0, inset, 16),
                child: action,
              ),
          ],
        );
      },
    ),
  );
}

PopupMenuButton<T> directoryMenu<T>({
  required BuildContext context,
  required String tooltip,
  required Widget icon,
  required PopupMenuItemBuilder<T> itemBuilder,
  required ValueChanged<T> onSelected,
  VoidCallback? onOpened,
  VoidCallback? onCanceled,
  bool enabled = true,
}) {
  final colors = Theme.of(context).colorScheme;
  return PopupMenuButton<T>(
    tooltip: tooltip,
    icon: icon,
    position: PopupMenuPosition.under,
    menuPadding: const EdgeInsets.symmetric(vertical: 4),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    color: Color.alphaBlend(
      colors.onSurface.withValues(alpha: .10),
      colors.surface,
    ),
    enabled: enabled,
    onSelected: onSelected,
    onOpened: onOpened,
    onCanceled: onCanceled,
    itemBuilder: itemBuilder,
  );
}

PopupMenuItem<VoidCallback> directoryAction(
  BuildContext context,
  IconData icon,
  String label,
  VoidCallback? action,
) => PopupMenuItem<VoidCallback>(
  enabled: action != null,
  value: action,
  height:
      Theme.of(context).materialTapTargetSize == MaterialTapTargetSize.padded
      ? 48
      : 40,
  padding: const EdgeInsets.symmetric(horizontal: 14),
  child: Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(icon, size: 18),
      const SizedBox(width: 10),
      Flexible(child: Text(label)),
    ],
  ),
);

/// Keep the unchecked state visible even in a menu with only one choice.
class DirectoryCheckboxItem extends PopupMenuItem<bool> {
  DirectoryCheckboxItem({
    super.key,
    required this.checked,
    required String label,
    required BuildContext context,
  }) : super(
         value: !checked,
         height:
             Theme.of(context).materialTapTargetSize ==
                 MaterialTapTargetSize.padded
             ? 48
             : 40,
         padding: const EdgeInsets.symmetric(horizontal: 14),
         child: Row(
           mainAxisSize: MainAxisSize.min,
           children: [
             Icon(
               checked ? Icons.check_box : Icons.check_box_outline_blank,
               size: 20,
               color: checked ? Theme.of(context).colorScheme.primary : null,
             ),
             const SizedBox(width: 10),
             Flexible(child: Text(label)),
           ],
         ),
       );

  final bool checked;

  @override
  PopupMenuItemState<bool, DirectoryCheckboxItem> createState() =>
      _DirectoryCheckboxItemState();
}

class _DirectoryCheckboxItemState
    extends PopupMenuItemState<bool, DirectoryCheckboxItem> {
  @override
  Widget buildSemantics({required Widget child}) => Semantics(
    role: SemanticsRole.menuItemCheckbox,
    enabled: widget.enabled,
    checked: widget.checked,
    button: true,
    child: child,
  );
}
