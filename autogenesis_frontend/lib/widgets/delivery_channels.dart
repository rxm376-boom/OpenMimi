import 'package:flutter/material.dart';
import 'mimi_ui.dart';
import 'house_palette.dart';

/// The one delivery-channel control, shared by every surface that asks "where
/// should this go" — the alert editor, Add custom alert, and Notify others.
///
/// It was three different controls before (stacked switches, stacked
/// checkboxes, a chip row), which made the same three options read as three
/// different features. One row of chips: short, scannable, and the same
/// everywhere.
///
/// In-app is rendered as a selected, non-interactive chip rather than being
/// hidden: people need to see that the alert lands somewhere even when they
/// pick nothing else. [value] and [onChanged] carry the OPT-INS only
/// ("email" / "push") — in-app is implied and the server re-adds it.
class DeliveryChannels extends StatelessWidget {
  final Set<String> value;

  /// Null disables the whole row (mid-submit).
  final ValueChanged<Set<String>>? onChanged;

  final String label;
  final String? helper;

  const DeliveryChannels({
    super.key,
    required this.value,
    required this.onChanged,
    this.label = 'Where it goes',
    this.helper,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(fontSize: MimiType.body, fontWeight: FontWeight.w600),
        ),
        if (helper != null) ...[
          const SizedBox(height: 2),
          Text(
            helper!,
            style: TextStyle(fontSize: MimiType.micro, color: context.house.muted),
          ),
        ],
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _chip(
              context,
              icon: Icons.notifications_none,
              label: 'In-app',
              selected: true,
              onSelected: null,
            ),
            _chip(
              context,
              icon: Icons.mail_outline,
              label: 'Email',
              selected: value.contains('email'),
              onSelected: onChanged == null ? null : (v) => _set('email', v),
            ),
            _chip(
              context,
              icon: Icons.phone_iphone,
              label: 'Push',
              selected: value.contains('push'),
              onSelected: onChanged == null ? null : (v) => _set('push', v),
            ),
          ],
        ),
      ],
    );
  }

  void _set(String name, bool on) {
    final next = {...value};
    on ? next.add(name) : next.remove(name);
    onChanged!(next);
  }

  Widget _chip(
    BuildContext context, {
    required IconData icon,
    required String label,
    required bool selected,
    required ValueChanged<bool>? onSelected,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final locked = onSelected == null;

    return FilterChip(
      avatar: Icon(
        icon,
        size: 16,
        color: selected ? scheme.onPrimaryContainer : context.house.muted,
      ),
      label: Text(label),
      labelStyle: TextStyle(
        fontSize: MimiType.body,
        fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
        color: selected ? scheme.onPrimaryContainer : scheme.onSurface,
      ),
      selected: selected,
      // A locked chip still reads as ON, just not as something you can press.
      showCheckmark: false,
      selectedColor: scheme.primaryContainer,
      backgroundColor: context.house.card,
      side: BorderSide(
        color: selected ? scheme.primary : scheme.outlineVariant,
      ),
      visualDensity: VisualDensity.compact,
      onSelected: onSelected,
      // Locked chips shouldn't look broken, just settled.
      disabledColor: locked && selected
          ? scheme.primaryContainer
          : scheme.surfaceContainerHighest,
    );
  }
}
