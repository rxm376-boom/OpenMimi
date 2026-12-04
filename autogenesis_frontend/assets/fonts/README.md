# Bundled typefaces

Mimi uses Montserrat for its wordmark and brand headings. It ships four static faces under the SIL Open Font License.

Roboto Regular and Bold come from the Flutter SDK's material_fonts package and are distributed under Apache License 2.0, included in Roboto_LICENSE.txt. Registering the family as Roboto in pubspec.yaml gives CanvasKit a local default on first paint. Authored fonts can then load from Mimi's font service while text remains readable.
