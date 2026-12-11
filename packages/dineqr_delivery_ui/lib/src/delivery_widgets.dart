import 'dart:async';

import 'package:dineqr_core/dineqr_core.dart';
import 'package:dineqr_design_system/dineqr_design_system.dart';
import 'package:flutter/material.dart';

/// The partner's photo, or their initials.
class PartnerAvatar extends StatelessWidget {
  const PartnerAvatar({
    super.key,
    required this.name,
    this.image = '',
    this.size = 48,
  });

  final String name;
  final String image;
  final double size;

  @override
  Widget build(BuildContext context) {
    final initials = name
        .trim()
        .split(RegExp(r'\s+'))
        .where((p) => p.isNotEmpty)
        .take(2)
        .map((p) => p[0].toUpperCase())
        .join();
    final fallback = Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: const BoxDecoration(
        gradient: AppColors.brandGradient,
        shape: BoxShape.circle,
      ),
      child: Text(
        initials.isEmpty ? '?' : initials,
        style: AppTypography.cardTitle.copyWith(
          color: Colors.white,
          fontSize: size * 0.36,
        ),
      ),
    );
    if (!image.startsWith('https://')) return fallback;
    return ClipOval(
      child: Image.network(
        image,
        width: size,
        height: size,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => fallback,
      ),
    );
  }
}

/// A delivery status as a coloured pill.
class DeliveryStatusPill extends StatelessWidget {
  const DeliveryStatusPill({super.key, required this.status, this.label});

  final DeliveryStatus status;
  final String? label;

  static (Color, Color) colorsOf(DeliveryStatus status) => switch (status) {
    DeliveryStatus.pending ||
    DeliveryStatus.offered => (AppColors.warning, AppColors.warningSoft),
    DeliveryStatus.assigned ||
    DeliveryStatus.arrivedAtRestaurant => (AppColors.info, AppColors.infoSoft),
    DeliveryStatus.pickedUp ||
    DeliveryStatus.onTheWay ||
    DeliveryStatus.arrivingSoon ||
    DeliveryStatus.arrivedAtCustomer => (
      AppColors.orangeText,
      AppColors.orangeSoft,
    ),
    DeliveryStatus.delivered => (AppColors.success, AppColors.successSoft),
    DeliveryStatus.cancelled => (AppColors.error, AppColors.primarySoft),
  };

  @override
  Widget build(BuildContext context) {
    final (fg, bg) = colorsOf(status);
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: AppSpacing.xxs,
      ),
      decoration: BoxDecoration(color: bg, borderRadius: AppRadii.pill),
      child: Text(
        label ?? status.label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: AppTypography.caption.copyWith(
          color: fg,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

/// The delivery's steps, done ones ticked with their time.
class DeliveryTimelineView extends StatelessWidget {
  const DeliveryTimelineView({super.key, required this.steps});

  final List<TimelineStep> steps;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        for (var i = 0; i < steps.length; i++)
          _StepRow(step: steps[i], last: i == steps.length - 1),
      ],
    );
  }
}

class _StepRow extends StatelessWidget {
  const _StepRow({required this.step, required this.last});

  final TimelineStep step;
  final bool last;

  @override
  Widget build(BuildContext context) {
    final cancelled = step.state == 'cancelled';
    final color = cancelled
        ? AppColors.error
        : step.isDone
        ? AppColors.success
        : step.isCurrent
        ? AppColors.primary
        : AppColors.inactive;
    final at = step.at;
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: 28,
            child: Column(
              children: [
                Container(
                  width: 20,
                  height: 20,
                  decoration: BoxDecoration(
                    color: step.isDone || cancelled ? color : Colors.white,
                    shape: BoxShape.circle,
                    border: Border.all(color: color, width: 2.5),
                  ),
                  child: step.isDone || cancelled
                      ? Icon(
                          cancelled ? Icons.close_rounded : Icons.check_rounded,
                          size: 13,
                          color: Colors.white,
                        )
                      : null,
                ),
                if (!last)
                  Expanded(
                    child: Container(
                      width: 2.5,
                      margin: const EdgeInsets.symmetric(vertical: 2),
                      color: step.isDone
                          ? AppColors.success
                          : AppColors.inactive,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(bottom: last ? 0 : AppSpacing.lg),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Text(
                      step.label,
                      style: AppTypography.body.copyWith(
                        fontWeight: step.isCurrent
                            ? FontWeight.w700
                            : FontWeight.w500,
                        color: step.isDone || step.isCurrent || cancelled
                            ? AppColors.textPrimary
                            : AppColors.textMuted,
                      ),
                    ),
                  ),
                  if (at != null)
                    Text(
                      TimeOfDay.fromDateTime(at).format(context),
                      style: AppTypography.caption.copyWith(
                        color: AppColors.textSecondary,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The code the customer gives the partner at the door.
class HandoverCodeCard extends StatelessWidget {
  const HandoverCodeCard({super.key, required this.code});

  final String code;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: AppColors.paleWarm,
        borderRadius: AppRadii.card,
        border: Border.all(color: AppColors.peach),
      ),
      child: Row(
        children: [
          const Icon(Icons.lock_rounded, color: AppColors.primary),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Text(
              'Share this code with your delivery partner only when you '
              'receive your order.',
              style: AppTypography.bodySecondary,
            ),
          ),
          const SizedBox(width: AppSpacing.md),
          Text(
            code,
            semanticsLabel: 'Delivery code ${code.split('').join(' ')}',
            style: AppTypography.headline.copyWith(
              letterSpacing: 6,
              color: AppColors.primary,
            ),
          ),
        ],
      ),
    );
  }
}

/// The partner as the customer sees them, with call and chat buttons.
class PartnerCard extends StatelessWidget {
  const PartnerCard({
    super.key,
    required this.partner,
    this.onCall,
    this.onChat,
  });

  final CustomerPartner partner;
  final VoidCallback? onCall;
  final VoidCallback? onChat;

  @override
  Widget build(BuildContext context) {
    final rating = partner.rating;
    return Row(
      children: [
        PartnerAvatar(name: partner.name, image: partner.profileImage),
        const SizedBox(width: AppSpacing.md),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(partner.name, style: AppTypography.cardTitle),
              const SizedBox(height: 2),
              Wrap(
                spacing: AppSpacing.sm,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (rating != null)
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.star_rounded,
                          size: 16,
                          color: AppColors.gold,
                        ),
                        Text(
                          '${rating.toStringAsFixed(1)} '
                          '(${partner.ratingCount})',
                          style: AppTypography.caption,
                        ),
                      ],
                    ),
                  Text(
                    [
                      partner.vehicleType.label,
                      if (partner.vehicleNumber.isNotEmpty)
                        partner.vehicleNumber,
                    ].join(' · '),
                    style: AppTypography.caption.copyWith(
                      color: AppColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        if (onChat != null)
          _RoundAction(
            icon: Icons.chat_bubble_outline_rounded,
            label: 'Message ${partner.name}',
            onTap: onChat!,
          ),
        if (onCall != null) ...[
          const SizedBox(width: AppSpacing.sm),
          _RoundAction(
            icon: Icons.call_rounded,
            label: 'Call ${partner.name}',
            onTap: onCall!,
            filled: true,
          ),
        ],
      ],
    );
  }
}

class _RoundAction extends StatelessWidget {
  const _RoundAction({
    required this.icon,
    required this.label,
    required this.onTap,
    this.filled = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool filled;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: label,
      child: Material(
        color: filled ? AppColors.success : AppColors.successSoft,
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.md),
            child: Icon(
              icon,
              size: 20,
              color: filled ? Colors.white : AppColors.success,
            ),
          ),
        ),
      ),
    );
  }
}

/// A chat with the partner, customer or restaurant about one delivery.
/// [load] and [send] go to whichever API the app uses.
class DeliveryChatSheet extends StatefulWidget {
  const DeliveryChatSheet({
    super.key,
    required this.title,
    required this.me,
    required this.load,
    required this.send,
    this.updates,
    this.hint = 'Type a message',
  });

  final String title;

  /// `customer`, `partner` or `staff`: which messages are mine.
  final String me;
  final Future<List<DeliveryMessage>> Function() load;
  final Future<DeliveryMessage> Function(String body) send;

  /// New messages as they arrive (live events).
  final Stream<DeliveryMessage>? updates;
  final String hint;

  static Future<void> show(
    BuildContext context, {
    required String title,
    required String me,
    required Future<List<DeliveryMessage>> Function() load,
    required Future<DeliveryMessage> Function(String body) send,
    Stream<DeliveryMessage>? updates,
  }) => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (_) => DeliveryChatSheet(
      title: title,
      me: me,
      load: load,
      send: send,
      updates: updates,
    ),
  );

  @override
  State<DeliveryChatSheet> createState() => _DeliveryChatSheetState();
}

class _DeliveryChatSheetState extends State<DeliveryChatSheet> {
  final _text = TextEditingController();
  final _messages = <DeliveryMessage>[];
  bool _loading = true;
  bool _sending = false;
  String? _error;
  StreamSubscription<DeliveryMessage>? _subscription;

  @override
  void initState() {
    super.initState();
    _load();
    _subscription = widget.updates?.listen(_add);
  }

  Future<void> _load() async {
    try {
      final list = await widget.load();
      if (!mounted) return;
      setState(() {
        _messages
          ..clear()
          ..addAll(list);
        _loading = false;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = error is ApiException
            ? error.message
            : 'Messages could not be loaded.';
      });
    }
  }

  void _add(DeliveryMessage message) {
    if (!mounted || _messages.any((m) => m.id == message.id)) return;
    setState(() => _messages.add(message));
  }

  Future<void> _send() async {
    final body = _text.text.trim();
    if (body.isEmpty || _sending) return;
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      _add(await widget.send(body));
      _text.clear();
    } on Object catch (error) {
      setState(
        () => _error = error is ApiException
            ? error.message
            : 'The message could not be sent.',
      );
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  void dispose() {
    unawaited(_subscription?.cancel());
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final inset = MediaQuery.viewInsetsOf(context).bottom;
    return Padding(
      padding: EdgeInsets.only(bottom: inset),
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.7,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.page),
              child: Text(widget.title, style: AppTypography.sectionTitle),
            ),
            const SizedBox(height: AppSpacing.sm),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _messages.isEmpty
                  ? Center(
                      child: Text(
                        'No messages yet.',
                        style: AppTypography.bodySecondary,
                      ),
                    )
                  : ListView.builder(
                      reverse: true,
                      padding: const EdgeInsets.all(AppSpacing.lg),
                      itemCount: _messages.length,
                      itemBuilder: (context, i) {
                        final m = _messages[_messages.length - 1 - i];
                        return _Bubble(message: m, mine: m.sender == widget.me);
                      },
                    ),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
                child: Text(
                  _error!,
                  style: AppTypography.caption.copyWith(color: AppColors.error),
                ),
              ),
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.all(AppSpacing.md),
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _text,
                        maxLength: 500,
                        minLines: 1,
                        maxLines: 4,
                        textInputAction: TextInputAction.send,
                        onSubmitted: (_) => _send(),
                        decoration: InputDecoration(
                          hintText: widget.hint,
                          counterText: '',
                        ),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    IconButton.filled(
                      tooltip: 'Send',
                      onPressed: _sending ? null : _send,
                      icon: const Icon(Icons.send_rounded),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble({required this.message, required this.mine});

  final DeliveryMessage message;
  final bool mine;

  @override
  Widget build(BuildContext context) {
    final issue = message.kind == 'issue';
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.only(bottom: AppSpacing.sm),
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.sm,
        ),
        constraints: const BoxConstraints(maxWidth: 300),
        decoration: BoxDecoration(
          color: issue
              ? AppColors.warningSoft
              : mine
              ? AppColors.primarySoft
              : AppColors.surfaceSoft,
          borderRadius: AppRadii.card,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              [
                if (issue) 'Issue reported',
                if (!mine) message.senderName,
                TimeOfDay.fromDateTime(message.at).format(context),
              ].join(' · '),
              style: AppTypography.caption.copyWith(
                color: AppColors.textSecondary,
              ),
            ),
            const SizedBox(height: 2),
            Text(message.body, style: AppTypography.body),
          ],
        ),
      ),
    );
  }
}
