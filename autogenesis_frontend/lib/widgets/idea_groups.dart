// lib/widgets/idea_groups.dart
//
// IDEAS COME IN TWO GROUPS, NAMED FOR THE EVENT'S TWO PAGES (owner, Sep 25
// 2026): "Add to Plans" and "Add to Memories". They were four groups named
// after the old phases ("Ideas for beforehand", "for the day", "for
// afterwards", "for the theme"), and the event has not had three phases since
// it became two pages – Plans and Memories (COMPONENT-CONTRACT-PLAN). A host
// reads an idea by where it lands, so that is how they are grouped.
//
// Each idea the server offers (`Shape.additions_for`) still carries the phase
// its block belongs to (`CapabilityCards.phase/1`); "after" is what the
// Memories page holds, and everything else – beforehand, the day, the theme's
// own ideas, any time – is the Plans page's. The desk's Ideas and the "Make it
// yours" panel both group by it, so the two say the same thing.
//
// The Memories group is the one a host least thinks to plan for on day one,
// and the one the memories half of the product depends on; its own group is
// what puts it in front of them.

/// The groups in the order they are shown: Plans, then Memories.
const List<String> kIdeaGroupOrder = ['plans', 'memories'];

/// The group an idea is shown under, from the phase the server gives it.
String ideaGroupOf(Map<String, dynamic> idea) => '${idea['phase'] ?? ''}' == 'after' ? 'memories' : 'plans';

/// The title of one group – the event's own page names.
String ideaGroupTitle(String group) => group == 'memories' ? 'Add to Memories' : 'Add to Plans';

/// Ideas grouped by the page they land on, groups in [kIdeaGroupOrder], each
/// keeping the server's ranking inside it – except that the ideas written for
/// the event's THEME lead Plans, as their own group used to lead the list
/// (the owner, Sep 23 2026). Empty groups are left out, so a group never
/// carries a title over nothing.
List<MapEntry<String, List<Map<String, dynamic>>>> groupIdeas(
  List<Map<String, dynamic>> ideas,
) {
  final byGroup = <String, List<Map<String, dynamic>>>{};
  final themed = [for (final i in ideas) if (i['phase'] == 'theme') i];
  for (final idea in [...themed, for (final i in ideas) if (i['phase'] != 'theme') i]) {
    (byGroup[ideaGroupOf(idea)] ??= []).add(idea);
  }
  return [
    for (final g in kIdeaGroupOrder)
      if (byGroup[g]?.isNotEmpty ?? false) MapEntry(g, byGroup[g]!),
  ];
}
