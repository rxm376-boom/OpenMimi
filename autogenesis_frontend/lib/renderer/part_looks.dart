// COMPONENT-CONTRACT-PLAN §5 – THE PLATFORM PARTS' LOOKS.
//
// A part the platform draws (the RSVP, the date vote, the next meeting card,
// the guestbook…) keeps its core and opens a PRESET: a named look for the
// whole part that never changes what it does, shows the host or stores. Some
// parts also open SLOTS – role-named areas that take the host's display
// blocks – and every preset draws every slot.
//
// The table lives on the server (`@part_contracts` in component_reference.ex),
// where the model is taught it, the enum repair holds it and the host's style
// door checks it. This is its mirror for the two readers on this side – the
// renderer (which look to draw) and the edit sheet's Look section (the looks
// a host can pick, in the words they read). `part_looks_parity_test.dart`
// holds the two tables to each other, name for name.

/// One look of a part: its name in the tree and the word a host reads.
class PartLook {
  final String id;
  final String label;
  const PartLook(this.id, this.label);
}

class PartContract {
  /// The look drawn when the tree names none (or one the part does not have).
  final String fallback;
  final List<PartLook> looks;

  /// The part's slots, in drawing order; empty for a part that takes
  /// presets only.
  final List<String> slots;

  const PartContract(this.fallback, this.looks, [this.slots = const []]);

  List<String> get ids => [for (final l in looks) l.id];
}

const _heading = ['header', 'aside', 'footer'];

const Map<String, PartContract> kPartContracts = {
  'Rsvp': PartContract('card', [
    PartLook('card', 'Card'),
    PartLook('compact', 'Compact'),
    PartLook('poster', 'Poster'),
    PartLook('list', 'Names first'),
  ], _heading),
  'DatePoll': PartContract('list', [
    PartLook('list', 'List'),
    PartLook('calendar', 'Calendar'),
    PartLook('poster', 'Poster'),
    PartLook('compact', 'Compact'),
  ], _heading),
  // The place's date vote (owner, Sep 25 2026): "cards" is its calendar.
  'PlaceVote': PartContract('list', [
    PartLook('list', 'List'),
    PartLook('cards', 'Cards'),
    PartLook('poster', 'Poster'),
    PartLook('compact', 'Compact'),
  ], _heading),
  'NextUp': PartContract('card', [
    PartLook('card', 'Card'),
    PartLook('ticket', 'Ticket'),
    PartLook('banner', 'Banner'),
    PartLook('line', 'One line'),
  ], _heading),
  'Guestbook': PartContract('card', [
    PartLook('card', 'Card'),
    PartLook('notes', 'Notes'),
    PartLook('open', 'Open'),
  ]),
  'QABox': PartContract('open', [
    PartLook('open', 'Open'),
    PartLook('card', 'Card'),
    PartLook('list', 'List'),
  ]),
  'StickerWall': PartContract('scatter', [
    PartLook('scatter', 'Scattered'),
    PartLook('grid', 'Tidy rows'),
    PartLook('band', 'On colour'),
  ]),
  'PayButton': PartContract('button', [
    PartLook('button', 'Button'),
    PartLook('card', 'Card'),
    PartLook('link', 'Link'),
  ]),
  'Countdown': PartContract('number', [
    PartLook('number', 'Number'),
    PartLook('tile', 'Tile'),
    PartLook('line', 'One line'),
  ]),
  // The host header's seven layouts are its presets (§5).
  'ProfileHeader': PartContract('banner', [
    PartLook('banner', 'Banner'),
    PartLook('poster', 'Poster'),
    PartLook('polaroid', 'Photo print'),
    PartLook('minimal', 'Just the name'),
    PartLook('centered', 'Centred'),
    PartLook('compact', 'Compact'),
    PartLook('split', 'Side by side'),
  ]),
  'PhotoDrop': PartContract('sheet', [
    PartLook('sheet', 'Contact sheet'),
    PartLook('wall', 'Big photos'),
    PartLook('strip', 'One row'),
  ], ['header', 'footer']),
  'WeatherCard': PartContract('card', [
    PartLook('card', 'Card'),
    PartLook('strip', 'One line'),
    PartLook('big', 'Big'),
  ]),
  'AirQualityCard': PartContract('card', [
    PartLook('card', 'Card'),
    PartLook('strip', 'One line'),
    PartLook('big', 'Big'),
  ]),
  'Scoreboard': PartContract('cards', [
    PartLook('cards', 'Cards'),
    PartLook('rows', 'Rows'),
    PartLook('hero', 'Big match'),
  ]),
  'Map': PartContract('card', [
    PartLook('card', 'Card'),
    PartLook('wide', 'Wide'),
    PartLook('tall', 'Tall'),
  ]),
};

/// The look a part node is drawn in. Its "preset" when the part has that
/// look; otherwise the older spelling a tree may still carry ("layout" on
/// the RSVP and the host header, which the server's repair turns into the
/// preset); otherwise the part's own default. '' for a node that is not a
/// platform part.
String partPreset(Map node) {
  final type = '${node['type'] ?? ''}';
  final contract = kPartContracts[type];
  if (contract == null) return '';
  final ids = contract.ids;
  final p = '${node['preset'] ?? ''}';
  if (ids.contains(p)) return p;
  final layout = '${node['layout'] ?? ''}';
  if (type == 'Rsvp' && layout == 'compact') return 'compact';
  if (type == 'ProfileHeader' && ids.contains(layout)) return layout;
  return contract.fallback;
}

/// The words on a slot's add area, per part: where the block will land.
String partSlotAddLabel(String type, String slot) {
  switch (type) {
    case 'DatePoll':
      return switch (slot) {
        'header' => 'Add above the question',
        'aside' => 'Add beside the days',
        _ => 'Add under the vote',
      };
    case 'PlaceVote':
      return switch (slot) {
        'header' => 'Add above the question',
        'aside' => 'Add beside the places',
        _ => 'Add under the vote',
      };
    case 'PhotoDrop':
      return slot == 'header' ? 'Add above the photos' : 'Add under the photos';
    case 'NextUp':
      return switch (slot) {
        'header' => 'Add above the date',
        'aside' => 'Add beside the date',
        _ => 'Add under the card',
      };
    default:
      return switch (slot) {
        'header' => 'Add above the question',
        'aside' => 'Add beside the answer',
        'footer' => 'Add under the card',
        _ => 'Add block',
      };
  }
}

/// COVER-PLAN §4 – the opening banner's cover: where it goes against the
/// banner's words and how big it is, in the words a host reads ('' = Auto).
/// The banner is not a platform part (the same block makes every coloured
/// section on a page), so these are two of its props rather than a preset,
/// read only on the opening banner like its "fill". The server's component
/// table holds the values (`"Band"` in @prop_enums); `cover_layout_test.dart`
/// holds the two to each other.
const List<(String, String)> kCoverLayouts = [
  ('', 'Auto'),
  ('top', 'On top'),
  ('left', 'On the left'),
  ('right', 'On the right'),
  ('card', 'As a card'),
  ('over', 'Words on it'),
  ('none', 'Not in the banner'),
];

const List<(String, String)> kCoverSizes = [
  ('', 'Auto'),
  ('small', 'Small'),
  ('medium', 'Medium'),
  ('large', 'Large'),
  ('full', 'Full'),
];
