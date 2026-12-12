#ifndef RUNNER_ISLAND_WINDOW_H_
#define RUNNER_ISLAND_WINDOW_H_

#include <flutter_linux/flutter_linux.h>

// The desktop "island": a small floating panel that is the control surface of
// the meeting recorder (the meeting that was detected and where it is saved,
// Record, the recording clock, Stop, the saved file or the error).
//
// It is its own undecorated, transparent, always-on-top top-level window,
// separate from the main window, so it stays on screen when the main window
// is minimised or in the background. The window is exactly as big as the island.
// It hosts a second, short-lived Flutter view that runs the app's own Dart
// code with --subconscious-island-view and only draws the island. The main
// engine owns the meeting state: it opens, updates and closes this window over
// the "company.ancilla.subconscious/island" channel and gets the user's button
// presses and the island's position back on the same channel. The view resizes
// the window for the state it shows with the "resize" call.
//
// Creates the host on |messenger| (the main engine's messenger). The host
// lives for the rest of the process.
void island_host_new(FlBinaryMessenger* messenger);

#endif  // RUNNER_ISLAND_WINDOW_H_
