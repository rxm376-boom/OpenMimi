// WALK-LOG journey 7: selecting a name field on a device captioned the
// docked toolbar "TextInput", and its buttons read "Remove TextInput" to a
// screen reader. A host reads the block's name, never the component's.

import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/ast_renderer.dart';

void main() {
  test('blocks are named in the host\'s words', () {
    expect(blockDisplayName('TextInput'), 'Text box');
    expect(blockDisplayName('Image'), 'Picture');
    expect(blockDisplayName('Rsvp'), 'RSVP');
    expect(blockDisplayName('Band'), 'Banner');
    expect(blockDisplayName('Section'), 'Section');
  });

  test('an unlisted type reads as its words, never as one joined name', () {
    expect(blockDisplayName('PhotoGallery'), 'Photo gallery');
    expect(blockDisplayName('ReactionBar'), 'Reaction bar');
    expect(blockDisplayName('Heading'), 'Heading');
    expect(blockDisplayName(''), 'Block');
  });
}
