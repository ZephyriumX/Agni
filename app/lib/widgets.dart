import 'package:flutter/material.dart';

import 'api.dart';
import 'capture_validation.dart';
import 'theme.dart';

/// Rounded pill showing a PASS / WARNING / FAIL (or neutral) state.
class StatusPill extends StatelessWidget {
  final CaptureStatus? status;
  final String label;
  const StatusPill({super.key, required this.status, required this.label});

  @override
  Widget build(BuildContext context) {
    final s = StatusStyle.of(context, status);
    final pill = Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration:
          BoxDecoration(color: s.bg, borderRadius: BorderRadius.circular(20)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(s.icon, size: 16, color: s.fg),
        const SizedBox(width: 6),
        Flexible(
            child: Text(label,
                style: TextStyle(
                    color: s.fg, fontWeight: FontWeight.w600, fontSize: 13))),
      ]),
    );
    return Semantics(
        label: '${status == null ? '' : '${statusLabel(status!)}: '}$label',
        excludeSemantics: true,
        child: pill);
  }
}

/// Card with an optional icon + title row. Use instead of ad-hoc Card/Padding combinations.
class SectionCard extends StatelessWidget {
  final String? title;
  final IconData? icon;
  final Widget? trailing;
  final Widget child;
  final Color? color;
  final EdgeInsetsGeometry padding;
  const SectionCard({
    super.key,
    this.title,
    this.icon,
    this.trailing,
    required this.child,
    this.color,
    this.padding = const EdgeInsets.all(16),
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Card(
      color: color,
      child: Padding(
        padding: padding,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (title != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Row(children: [
                if (icon != null) ...[
                  Icon(icon, size: 20, color: cs.primary),
                  const SizedBox(width: 8)
                ],
                Expanded(
                    child: Semantics(
                        header: true,
                        child: Text(title!,
                            style: Theme.of(context)
                                .textTheme
                                .titleMedium
                                ?.copyWith(fontWeight: FontWeight.w700)))),
                if (trailing != null) trailing!,
              ]),
            ),
          child,
        ]),
      ),
    );
  }
}

/// One headline number (b/a, RMSSD, heart rate...).
class MetricTile extends StatelessWidget {
  final String label, value;
  final String unit, hint;
  const MetricTile(
      {super.key,
      required this.label,
      required this.value,
      this.unit = '',
      this.hint = ''});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    // Grows with the user's font size instead of clipping (fixed 156 px broke at 130 %+ text).
    return Semantics(
      label:
          '$label: $value${unit.isEmpty ? '' : ' $unit'}${hint.isEmpty ? '' : '. $hint'}',
      excludeSemantics: true,
      child: Container(
        constraints: const BoxConstraints(minWidth: 148, maxWidth: 240),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: cs.surfaceContainerLow,
          border: Border.all(color: cs.outlineVariant.withAlpha(120)),
          borderRadius: BorderRadius.circular(Radii.lg),
        ),
        child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label,
                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
              const SizedBox(height: 4),
              Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(value,
                        style: const TextStyle(
                            fontSize: 28,
                            fontWeight: FontWeight.w800,
                            fontFeatures: AppText.tabular)),
                    if (unit.isNotEmpty) ...[
                      const SizedBox(width: 4),
                      Text(unit, style: TextStyle(color: cs.onSurfaceVariant))
                    ],
                  ]),
              if (hint.isNotEmpty)
                Text(hint,
                    style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
            ]),
      ),
    );
  }
}

/// Inline message with an icon, tinted by status.
class InfoBanner extends StatelessWidget {
  final CaptureStatus? tone;
  final IconData? icon;
  final String text;
  final Widget? action;
  const InfoBanner(
      {super.key, this.tone, this.icon, required this.text, this.action});

  @override
  Widget build(BuildContext context) {
    final s = StatusStyle.of(context, tone);
    return Semantics(
      liveRegion: true,
      container: true,
      child: Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(12),
        decoration:
            BoxDecoration(color: s.bg, borderRadius: BorderRadius.circular(14)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(icon ?? s.icon, color: s.fg, size: 20),
            const SizedBox(width: 10),
            Expanded(
                child: Text(text, style: TextStyle(color: s.fg, height: 1.35))),
          ]),
          if (action != null)
            Padding(padding: const EdgeInsets.only(top: 8), child: action),
        ]),
      ),
    );
  }
}

/// Numbered instruction row.
class StepRow extends StatelessWidget {
  final int n;
  final String text;
  const StepRow({super.key, required this.n, required this.text});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        CircleAvatar(
          radius: 12,
          backgroundColor: cs.primaryContainer,
          child: Text('$n',
              style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: cs.onPrimaryContainer)),
        ),
        const SizedBox(width: 10),
        Expanded(
            child: Padding(
                padding: const EdgeInsets.only(top: 2), child: Text(text))),
      ]),
    );
  }
}

/// Full-area spinner with an optional line of text.
class LoadingView extends StatelessWidget {
  final String text;
  const LoadingView({super.key, this.text = 'Loading…'});
  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Semantics(
            liveRegion: true,
            label: text,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const CircularProgressIndicator(),
              const SizedBox(height: 16),
              ExcludeSemantics(child: Text(text, textAlign: TextAlign.center)),
            ]),
          ),
        ),
      );
}

/// Placeholder rows shaped like the content that is loading (lists, cards). Reads as one
/// "Loading" to screen readers and pulses gently unless the OS asks to reduce motion.
class SkeletonList extends StatefulWidget {
  final int rows;
  final bool header;
  const SkeletonList({super.key, this.rows = 5, this.header = true});
  @override
  State<SkeletonList> createState() => _SkeletonListState();
}

class _SkeletonListState extends State<SkeletonList>
    with SingleTickerProviderStateMixin {
  late final _c = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 1100));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.maybeDisableAnimationsOf(context) == true) {
      _c.stop();
      _c.value = 0.5;
    } else if (!_c.isAnimating) {
      _c.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    Widget bar(double w, double h) => Container(
          width: w,
          height: h,
          decoration: BoxDecoration(
              color: cs.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(Radii.sm)),
        );
    return Semantics(
      label: 'Loading',
      liveRegion: true,
      child: ExcludeSemantics(
        child: FadeTransition(
          opacity: Tween(begin: 0.45, end: 1.0).animate(_c),
          child: ListView(
            physics: const NeverScrollableScrollPhysics(),
            padding: Space.page,
            children: [
              if (widget.header) ...[
                const SizedBox(height: Space.sm),
                bar(180, 22),
                const SizedBox(height: Space.lg),
              ],
              for (var i = 0; i < widget.rows; i++)
                Container(
                  margin: const EdgeInsets.only(bottom: Space.md),
                  padding: const EdgeInsets.all(Space.lg),
                  decoration: BoxDecoration(
                      color: cs.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(Radii.lg)),
                  child: Row(children: [
                    Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                            color: cs.surfaceContainerHighest,
                            shape: BoxShape.circle)),
                    const SizedBox(width: Space.md),
                    Expanded(
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            bar(i.isEven ? 160 : 120, 14),
                            const SizedBox(height: Space.sm),
                            bar(i.isEven ? 96 : 140, 12),
                          ]),
                    ),
                  ]),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Plain-language title, explanation and icon for an error, so people see "No connection"
/// rather than an exception string. The raw text stays available under "Details".
({IconData icon, String title, String text}) describeError(Object error) {
  if (error is ApiError) {
    switch (error.kind) {
      case ApiErrorKind.unreachable:
        return (
          icon: Icons.wifi_off_rounded,
          title: 'No connection',
          text: 'Check your internet connection, then try again.'
        );
      case ApiErrorKind.timeout:
        return (
          icon: Icons.hourglass_bottom_rounded,
          title: 'The server is waking up',
          text:
              'The free server sleeps when idle and can take up to a minute to start. Try again in a moment.'
        );
      case ApiErrorKind.unauthorized:
        return (
          icon: Icons.lock_outline,
          title: 'Please sign in again',
          text: 'Your session has ended on the server.'
        );
      case ApiErrorKind.server:
        return (
          icon: Icons.cloud_off_rounded,
          title: 'Server problem',
          text:
              'Something went wrong on our side. Your data is safe; try again shortly.'
        );
      case ApiErrorKind.rejected:
      case ApiErrorKind.conflict:
      case ApiErrorKind.other:
        return (
          icon: Icons.error_outline,
          title: 'Could not load',
          text: error.message
        );
    }
  }
  return (
    icon: Icons.error_outline,
    title: 'Could not load',
    text: 'Something unexpected happened. Please try again.'
  );
}

/// Error with a retry button and, for support, the full message under "Details".
class ErrorView extends StatelessWidget {
  final Object error;
  final VoidCallback onRetry;
  const ErrorView({super.key, required this.error, required this.onRetry});
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final d = describeError(error);
    return ListView(padding: const EdgeInsets.all(Space.xl), children: [
      const SizedBox(height: Space.xl),
      Center(
        child: CircleAvatar(
            radius: 34,
            backgroundColor: cs.errorContainer,
            child: Icon(d.icon, size: 32, color: cs.onErrorContainer)),
      ),
      const SizedBox(height: Space.lg),
      Semantics(
        header: true,
        liveRegion: true,
        child: Text(d.title,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.titleLarge),
      ),
      const SizedBox(height: Space.sm),
      Text(d.text,
          textAlign: TextAlign.center,
          style: TextStyle(color: cs.onSurfaceVariant)),
      const SizedBox(height: Space.xl),
      FilledButton.icon(
          onPressed: onRetry,
          icon: const Icon(Icons.refresh),
          label: const Text('Try again')),
      if (d.text != '$error')
        ExpansionTile(
          title: const Text('Details'),
          shape: const Border(),
          collapsedShape: const Border(),
          children: [
            SelectableText('$error',
                style: Theme.of(context).textTheme.bodySmall),
          ],
        ),
    ]);
  }
}

/// Friendly empty state with an optional call to action.
class EmptyView extends StatelessWidget {
  final IconData icon;
  final String title, text;
  final Widget? action;
  const EmptyView(
      {super.key,
      required this.icon,
      required this.title,
      required this.text,
      this.action});
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 40),
      child: Column(children: [
        CircleAvatar(
            radius: 34,
            backgroundColor: cs.primaryContainer,
            child: Icon(icon, size: 34, color: cs.onPrimaryContainer)),
        const SizedBox(height: 16),
        Text(title,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 8),
        Text(text,
            textAlign: TextAlign.center,
            style: TextStyle(color: cs.onSurfaceVariant, height: 1.4)),
        if (action != null) ...[const SizedBox(height: 18), action!],
      ]),
    );
  }
}

/// "low / medium / high confidence" (how many scans support a finding).
class ConfidenceChip extends StatelessWidget {
  final String? level;
  final int? n;
  const ConfidenceChip({super.key, required this.level, this.n});
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final c = switch (level) {
      'high' => StatusStyle.of(context, CaptureStatus.pass).fg,
      'medium' => StatusStyle.of(context, CaptureStatus.warning).fg,
      _ => cs.outline,
    };
    final dots = switch (level) { 'high' => 3, 'medium' => 2, _ => 1 };
    return Tooltip(
      message:
          'Confidence from the number of scans behind this finding (1 low, 2-3 medium, 4+ high)',
      excludeFromSemantics: true,
      child: Semantics(
        label:
            '${level ?? 'low'} confidence${n != null ? ', based on $n scans' : ''}',
        excludeSemantics: true,
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          for (var i = 0; i < 3; i++)
            Container(
              width: 7,
              height: 7,
              margin: const EdgeInsets.only(right: 2),
              decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: i < dots ? c : c.withAlpha(50)),
            ),
          const SizedBox(width: 4),
          Text('${level ?? 'low'}${n != null ? ' · n=$n' : ''}',
              style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
        ]),
      ),
    );
  }
}

/// Section heading inside long scrolling pages.
class SectionHeader extends StatelessWidget {
  final String title;
  final String? subtitle;
  final Widget? trailing;
  const SectionHeader(this.title, {super.key, this.subtitle, this.trailing});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 18, 4, 10),
        child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Semantics(
                header: true,
                child: Text(title,
                    style: Theme.of(context)
                        .textTheme
                        .titleLarge
                        ?.copyWith(fontWeight: FontWeight.w800)),
              ),
              if (subtitle != null)
                Text(subtitle!,
                    style: TextStyle(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                        fontSize: 13)),
            ]),
          ),
          if (trailing != null) trailing!,
        ]),
      );
}

/// Coloured dot + label for a scan type.
Color tagColor(String? tag) => switch (tag) {
      'Baseline' => const Color(0xFF2E7D32),
      'Post-Meal' => const Color(0xFFE2570B),
      'Post-Intervention' ||
      'Post-Vajrasana' ||
      'Pre-Yoga' =>
        const Color(0xFF5B5FC7),
      'Post-Exercise' => const Color(0xFF00838F),
      _ => const Color(0xFF8D6E63),
    };

IconData tagIcon(String? tag) => switch (tag) {
      'Baseline' => Icons.flag_outlined,
      'Post-Meal' => Icons.restaurant,
      'Post-Intervention' ||
      'Post-Vajrasana' ||
      'Pre-Yoga' =>
        Icons.self_improvement,
      'Post-Exercise' => Icons.directions_run,
      'Caffeine' => Icons.coffee_outlined,
      'Stress' => Icons.bolt,
      'Poor-Sleep' => Icons.bedtime_outlined,
      _ => Icons.favorite_border,
    };
