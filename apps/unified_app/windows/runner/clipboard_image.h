#ifndef RUNNER_CLIPBOARD_IMAGE_H_
#define RUNNER_CLIPBOARD_IMAGE_H_

#include <windows.h>

#include <cstdint>
#include <string>
#include <vector>

// An image read from the Windows clipboard.
struct ClipboardImage {
  // Encoded image bytes: a PNG file, or a BMP file built from a DIB.
  std::vector<uint8_t> bytes;
  // "image/png" or "image/bmp".
  std::string media_type;
};

// Reads an image from the clipboard (a screenshot, or an image copied from a
// browser or an image editor). Prefers the registered "PNG" format, falling
// back to CF_DIB converted to a BMP file. Returns false when the clipboard
// holds text (so a normal text paste wins) or no image.
bool ReadClipboardImage(HWND owner, ClipboardImage* image);

#endif  // RUNNER_CLIPBOARD_IMAGE_H_
