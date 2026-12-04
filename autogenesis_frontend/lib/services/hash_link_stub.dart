// Devices have no address bar: a link arrives through the OS and is read as a
// whole. The web build swaps in hash_link_web.dart via main.dart's
// conditional import, keeping package:web out of native builds.
void adoptHashLink() {}
