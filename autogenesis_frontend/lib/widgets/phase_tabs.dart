// lib/widgets/phase_tabs.dart
//
// COMPONENT-CONTRACT-PLAN §1 — THE PAGE TABS: Plans and Memories.
//
// An event has two pages and each is its own screen: Plans (the screen the
// event opens on) and Memories (the screen named "after"), which replaces
// Plans once the event is over. Edit mode shows one tab per page, and a tab
// simply draws – and edits – its own page. Nothing is shared between the two
// on top; everything underneath (the event's facts, state, actions, records)
// is.
//
// WHAT THE TABS BUY. A host can see and build their Memories page while they
// are still planning. "Plans for now, memories for later" is half a promise a
// host cannot look at until it is too late to arrange it; the Memories tab is
// that half, on screen, at the moment the event is made.
//
// NOT A SEPARATE PREVIEW SURFACE, on purpose: the tab IS the page – same
// renderer, same tree, drawn at that page's moment.
//
// NO SWITCH (owner, Sep 25 2026): Memories is not turned off. Turning it off
// never stopped the after phase (the gallery, the photos, the wrap) – it only
// hid the page built for it. The host's after-the-event controls are in the
// event's settings under Photos.
//
// WHICH TABS APPEAR is the SERVER's answer (`host_tabs`).
//
// (Until Sep 24 2026 the tabs were "Beforehand" and "Afterwards" over ONE
// page whose blocks said which tabs they showed on, with a count of what was
// hidden on each. Each page is its own screen now, so nothing is hidden.)

import 'package:flutter/material.dart';

import '../renderer/design_tokens.dart';
import 'event_panel.dart';
import 'mimi_ui.dart';
import 'house_palette.dart';

/// No page tab: outside edit mode, or a preview. Edit mode is always on a
/// page.
const String kDeclaredTab = '';

/// What a page is called to a host.
String phaseTabLabel(String phase) => switch (phase) {
  'after' => 'Memories',
  _ => 'Plans',
};

/// One line under the strip saying what the host is looking at.
String phaseTabHint(String phase) => switch (phase) {
  'after' => 'What guests see once it is over – the photos, the thanks. Set it up now; nobody comes back to build one.',
  _ => 'What guests see until it is over, the day itself included.',
};

/// The page tabs.
///
/// [tabs] is the server's `host_tabs` (Plans, Memories).
class PhaseTabs extends StatelessWidget {
  const PhaseTabs({
    super.key,
    required this.tokens,
    required this.tabs,
    required this.selected,
    required this.onSelect,
    this.onAsGuest,
  });

  final DesignTokens tokens;
  final List<String> tabs;
  final String selected;
  final ValueChanged<String> onSelect;

  /// UX-AUDIT-6 M5 – "As a guest", at the end of the strip: opens a guest's
  /// real copy of the event. Null draws nothing – the caller passes it only
  /// when a guest's copy actually differs from the host's (owner, Sep 19
  /// 2026: a view that is the same most of the time taxes the UI).
  ///
  /// NO CALLER PASSES IT SINCE ONE-PANEL-PLAN §3 (owner, Sep 26 2026): it is
  /// "Guest view" now, inside Preview, showing the host's unsaved changes.
  /// Kept plumbed, per the house rule.
  final VoidCallback? onAsGuest;

  // No Memories switch (owner, Sep 25 2026): every event shows its Memories
  // page once it is over.

  @override
  Widget build(BuildContext context) {
    // Plans and Memories – the event's two pages.
    final all = tabs.isEmpty ? const ['before', 'after'] : tabs;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final t in all) ...[
                  _Tab(
                    tokens: tokens,
                    label: phaseTabLabel(t),
                    selected: t == selected,
                    onTap: () => onSelect(t),
                  ),
                  const SizedBox(width: 6),
                ],
                if (onAsGuest != null)
                  _AsGuestTab(onTap: onAsGuest!),
              ],
            ),
          ),
          const SizedBox(height: 6),
          Text(
            phaseTabHint(selected),
            style: TextStyle(fontSize: MimiType.caption, color: context.house.ink.withValues(alpha: 0.55)),
          ),
        ],
      ),
    );
  }
}

/// THE PAGE SWITCH, IN MAKE IT YOURS (owner, Sep 27 2026): "I don't want
/// anything on the event page itself but the event page." Which page the host
/// is editing is the panel's business, so the switch is the first thing on
/// its first screen (and at the top of Add to it, which adds to that page);
/// the event beside it shows the page and nothing else. [PhaseTabs] above the
/// page is no longer drawn – kept, plumbed.
///
/// Two equal halves in the panel's own colours. [hint] adds the line saying
/// what the page is for; [compact] is the one-line form for inside a page.
class PageSwitch extends StatelessWidget {
  const PageSwitch({
    super.key,
    required this.tokens,
    required this.tabs,
    required this.selected,
    required this.onSelect,
    this.hint = true,
    this.compact = false,
  });

  final DesignTokens tokens;
  final List<String> tabs;
  final String selected;
  final ValueChanged<String> onSelect;
  final bool hint;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final t = tokens;
    final all = tabs.isEmpty ? const ['before', 'after'] : tabs;
    // THE HOUSE SWITCH (Sep 27 2026; it was a black filled pill, the loudest
    // thing on the panel). It leads by being first and full width, with the
    // line under it saying what the page is for – not by its fill.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        MimiSwitch<String>(
          value: selected,
          expand: true,
          compact: compact,
          tokens: t,
          onChanged: onSelect,
          segments: [
            for (final p in all) MimiSegment(p, phaseTabLabel(p), key: ValueKey('page-switch-$p')),
          ],
        ),
        if (hint) ...[
          const SizedBox(height: 6),
          Text(phaseTabHint(selected), style: roleStyle(TextRole.caption, tokens: t, house: context.house)),
        ],
      ],
    );
  }
}

/// PLANS ▾ – THE PAGE MENU, IN MAKE IT YOURS' TITLE ROW (owner, Sep 29 2026).
/// Which page sits beside the panel decides where anything new lands (from
/// either door) and which suggestions Ask offers, so it governs the whole
/// panel and sits in its title row as a chip rather than a full-width switch
/// over the first screen. The line saying what each page is for moved into
/// the menu. [PageSwitch] stays, plumbed.
class PageMenuChip extends StatelessWidget {
  const PageMenuChip({
    super.key,
    required this.tokens,
    required this.tabs,
    required this.selected,
    required this.onSelect,
  });

  final DesignTokens tokens;
  final List<String> tabs;
  final String selected;
  final ValueChanged<String> onSelect;

  @override
  Widget build(BuildContext context) {
    final t = tokens;
    final all = tabs.isEmpty ? const ['before', 'after'] : tabs;
    final ink = eventPanelInk(t, house: context.house);
    // ON A DEVICE THE TITLE ROW IS FULL (Journey 21: "Make it …"): the page's
    // name gives way to its icon, the menu's own rows still say it.
    final compact = MediaQuery.sizeOf(context).width < 430;
    return PopupMenuButton<String>(
      key: const ValueKey('page-menu'),
      tooltip: 'Which page you are editing',
      position: PopupMenuPosition.under,
      onSelected: onSelect,
      itemBuilder: (context) => [
        for (final p in all)
          PopupMenuItem<String>(
            key: ValueKey('page-switch-$p'),
            value: p,
            child: SizedBox(
              width: 240,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(phaseTabLabel(p), style: roleStyle(TextRole.rowTitle, tokens: t, house: context.house)),
                        const SizedBox(height: 2),
                        Text(phaseTabHint(p), style: roleStyle(TextRole.rowLine, tokens: t, house: context.house)),
                      ],
                    ),
                  ),
                  if (p == selected) ...[
                    const SizedBox(width: 8),
                    Icon(Icons.check_rounded, size: 18, color: t.accent),
                  ],
                ],
              ),
            ),
          ),
      ],
      child: Container(
        height: 36,
        padding: EdgeInsets.fromLTRB(compact ? 10 : 14, 0, compact ? 4 : 8, 0),
        decoration: BoxDecoration(color: eventPanelGround(t, house: context.house), borderRadius: BorderRadius.circular(999)),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (compact)
              Semantics(
                label: phaseTabLabel(selected),
                child: Icon(selected == 'after' ? Icons.photo_library_outlined : Icons.event_note_outlined, size: 18, color: ink),
              )
            else
              Text(phaseTabLabel(selected), style: roleStyle(TextRole.rowTitle, tokens: t, color: ink, house: context.house)),
            const SizedBox(width: 2),
            Icon(Icons.expand_more_rounded, size: 20, color: ink),
          ],
        ),
      ),
    );
  }
}

/// Not a page and never "selected": it leaves the editor for a guest's copy,
/// so it is drawn as a door (outlined, with the eye) rather than a tab.
class _AsGuestTab extends StatelessWidget {
  const _AsGuestTab({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final fg = context.house.ink.withValues(alpha: 0.8);
    return Material(
      color: Colors.transparent,
      shape: StadiumBorder(side: BorderSide(color: context.house.ink.withValues(alpha: 0.25))),
      child: InkWell(
        key: const ValueKey('phase-as-guest'),
        customBorder: const StadiumBorder(),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.visibility_outlined, size: 15, color: fg),
              const SizedBox(width: 5),
              Text('As a guest', style: TextStyle(fontSize: MimiType.rowLine, color: fg, fontWeight: FontWeight.w500)),
            ],
          ),
        ),
      ),
    );
  }
}

class _Tab extends StatelessWidget {
  const _Tab({
    required this.tokens,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final DesignTokens tokens;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    // PLATFORM CHROME, not the app's accent: this acts ON the build rather
    // than inside it, the same call the Publish button makes.
    final fg = selected ? Colors.white : context.house.ink.withValues(alpha: 0.75);

    return Material(
      color: selected ? context.house.ink : context.house.ink.withValues(alpha: 0.06),
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
          child: Text(
            label,
            style: TextStyle(
              fontSize: MimiType.rowLine,
              color: fg,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}
