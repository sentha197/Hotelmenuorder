import 'dart:async';

import 'package:flutter/material.dart';

import '../motion/motion.dart';
import '../theme/app_colors.dart';
import '../theme/app_theme.dart';
import '../theme/app_typography.dart';
import 'app_buttons.dart';
import 'state_views.dart';

/// Branded confirmation dialog. Resolves to `true` when confirmed.
Future<bool> showConfirmDialog(
  BuildContext context, {
  required String title,
  required String message,
  String confirmLabel = 'Confirm',
  String cancelLabel = 'Cancel',
  IconData icon = Icons.help_outline_rounded,
}) async {
  final result = await showGeneralDialog<bool>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Dismiss',
    barrierColor: Colors.black.withValues(alpha: 0.45),
    transitionDuration: Motion.of(context, Motion.medium),
    pageBuilder: (context, animation, secondaryAnimation) => SafeArea(
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.xxl),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 380),
            child: Material(
              color: AppColors.background,
              borderRadius: BorderRadius.circular(24),
              clipBehavior: Clip.antiAlias,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 28, 24, 20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconHalo(icon: icon, size: 84),
                    const SizedBox(height: AppSpacing.lg),
                    Text(
                      title,
                      textAlign: TextAlign.center,
                      style: AppTypography.sectionTitle.copyWith(fontSize: 18),
                    ),
                    const SizedBox(height: AppSpacing.sm),
                    Text(
                      message,
                      textAlign: TextAlign.center,
                      style: AppTypography.bodySecondary,
                    ),
                    const SizedBox(height: AppSpacing.xxl),
                    Row(
                      children: [
                        Expanded(
                          child: SecondaryButton(
                            label: cancelLabel,
                            height: 48,
                            onPressed: () => Navigator.of(context).pop(false),
                          ),
                        ),
                        const SizedBox(width: AppSpacing.md),
                        Expanded(
                          child: PrimaryButton(
                            label: confirmLabel,
                            height: 48,
                            onPressed: () => Navigator.of(context).pop(true),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    ),
    transitionBuilder: (context, animation, secondaryAnimation, child) {
      final curved = CurvedAnimation(parent: animation, curve: Motion.standard);
      return FadeTransition(
        opacity: curved,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.92, end: 1).animate(curved),
          child: child,
        ),
      );
    },
  );
  return result ?? false;
}

/// The message currently shown by [showAppSnackBar], if any.
OverlayEntry? _currentToast;

/// Shows a short message at the top of the screen, just below the app bar,
/// replacing any visible one. At the bottom (a floating [SnackBar]) it
/// covered the buttons it reported on: Save at the end of a form, "Start
/// Ordering", the cart's checkout bar.
///
/// Falls back to a [SnackBar] where there is no overlay.
void showAppSnackBar(
  BuildContext context,
  String message, {
  IconData? icon,
  String? actionLabel,
  VoidCallback? onAction,
  Duration duration = const Duration(seconds: 3),
}) {
  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  if (overlay == null) {
    _showBottomSnackBar(
      context,
      message,
      icon: icon,
      actionLabel: actionLabel,
      onAction: onAction,
      duration: duration,
    );
    return;
  }
  hideAppSnackBar();
  late final OverlayEntry entry;
  entry = OverlayEntry(
    builder: (_) => _TopToast(
      message: message,
      icon: icon,
      actionLabel: actionLabel,
      onAction: onAction,
      // Messages with an action stay a little longer to be reachable.
      duration: actionLabel == null
          ? duration
          : duration + const Duration(seconds: 2),
      onDone: () {
        if (entry.mounted) entry.remove();
        if (identical(_currentToast, entry)) _currentToast = null;
      },
    ),
  );
  _currentToast = entry;
  overlay.insert(entry);
}

/// Removes the message shown by [showAppSnackBar] at once.
void hideAppSnackBar() {
  final entry = _currentToast;
  _currentToast = null;
  if (entry != null && entry.mounted) entry.remove();
}

void _showBottomSnackBar(
  BuildContext context,
  String message, {
  IconData? icon,
  String? actionLabel,
  VoidCallback? onAction,
  required Duration duration,
}) {
  final messenger = ScaffoldMessenger.of(context);
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        duration: duration,
        // Snackbars with actions persist by default; these are transient.
        persist: false,
        // Keep short actions such as "VIEW CART" on the same line.
        actionOverflowThreshold: 0.45,
        content: Row(
          children: [
            if (icon != null) ...[
              Icon(icon, color: Colors.white, size: 20),
              const SizedBox(width: AppSpacing.md),
            ],
            Expanded(child: Text(message)),
          ],
        ),
        action: actionLabel == null
            ? null
            : SnackBarAction(label: actionLabel, onPressed: onAction ?? () {}),
      ),
    );
}

class _TopToast extends StatefulWidget {
  const _TopToast({
    required this.message,
    required this.icon,
    required this.actionLabel,
    required this.onAction,
    required this.duration,
    required this.onDone,
  });

  final String message;
  final IconData? icon;
  final String? actionLabel;
  final VoidCallback? onAction;
  final Duration duration;
  final VoidCallback onDone;

  @override
  State<_TopToast> createState() => _TopToastState();
}

class _TopToastState extends State<_TopToast>
    with SingleTickerProviderStateMixin {
  late final AnimationController _show = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
    reverseDuration: const Duration(milliseconds: 160),
  );
  Timer? _timer;
  bool _closing = false;

  @override
  void initState() {
    super.initState();
    _show.forward();
    _timer = Timer(widget.duration, _close);
  }

  Future<void> _close() async {
    if (_closing || !mounted) return;
    _closing = true;
    _timer?.cancel();
    await _show.reverse();
    widget.onDone();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _show.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final curved = CurvedAnimation(parent: _show, curve: Curves.easeOutCubic);
    // Below the status bar and the app bar, clear of the page's own
    // buttons at the bottom.
    final top = media.viewPadding.top + kToolbarHeight + 8;
    return Positioned(
      top: top,
      left: 16,
      right: 16,
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: FadeTransition(
            opacity: curved,
            child: SlideTransition(
              position: Tween(
                begin: const Offset(0, -0.4),
                end: Offset.zero,
              ).animate(curved),
              child: Semantics(
                liveRegion: true,
                container: true,
                // Taps go through to the page: only the action button takes
                // them, so a message never blocks what is under it.
                child: IgnorePointer(
                  ignoring: widget.actionLabel == null,
                  child: Material(
                    color: AppColors.ink,
                    elevation: 8,
                    shadowColor: Colors.black54,
                    borderRadius: AppRadii.button,
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(
                        16,
                        12,
                        widget.actionLabel == null ? 16 : 6,
                        12,
                      ),
                      child: Row(
                        children: [
                          if (widget.icon != null) ...[
                            Icon(widget.icon, color: Colors.white, size: 20),
                            const SizedBox(width: AppSpacing.md),
                          ],
                          Expanded(
                            child: IgnorePointer(
                              child: Text(
                                widget.message,
                                style: AppTypography.label.copyWith(
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ),
                          if (widget.actionLabel case final label?)
                            TextButton(
                              onPressed: () {
                                widget.onAction?.call();
                                _close();
                              },
                              style: TextButton.styleFrom(
                                foregroundColor: AppColors.gold,
                              ),
                              child: Text(label),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
