// Minimal sanity test. The substantive coverage lives in
// render_robustness_test.dart (renders every template + adversarial ASTs across
// the cross-device viewport matrix and asserts nothing throws).

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:autogenesis_frontend/renderer/design_tokens.dart';

void main() {
  test('DesignTokens.fromThemeBlock tolerates a missing/partial theme', () {
    // No theme block at all.
    expect(
      () => DesignTokens.fromThemeBlock(null, Brightness.light),
      returnsNormally,
    );
    // Garbage values should coerce to defaults, never throw.
    expect(
      () => DesignTokens.fromThemeBlock(
        {'accent': 'not-a-color', 'font': 'nonsense', 'style': '???'},
        Brightness.dark,
      ),
      returnsNormally,
    );
  });
}
