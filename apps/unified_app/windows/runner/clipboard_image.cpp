#include "clipboard_image.h"

#include <cstring>
#include <utility>

namespace {

// Another app can hold the clipboard open for a moment (the Snipping Tool does
// right after a capture), so retry briefly before giving up.
bool OpenClipboardWithRetry(HWND owner) {
  for (int attempt = 0; attempt < 5; ++attempt) {
    if (::OpenClipboard(owner)) {
      return true;
    }
    ::Sleep(10);
  }
  return false;
}

// Copies a clipboard handle's bytes. Returns false for an empty or locked-out
// handle.
bool CopyGlobal(HANDLE handle, std::vector<uint8_t>* out) {
  if (handle == nullptr) {
    return false;
  }
  const SIZE_T size = ::GlobalSize(handle);
  if (size == 0) {
    return false;
  }
  const void* data = ::GlobalLock(handle);
  if (data == nullptr) {
    return false;
  }
  out->assign(static_cast<const uint8_t*>(data),
              static_cast<const uint8_t*>(data) + size);
  ::GlobalUnlock(handle);
  return true;
}

// Turns a packed DIB (CF_DIB: header, optional masks and colour table, then
// pixels) into a BMP file by prepending a BITMAPFILEHEADER.
bool DibToBmp(std::vector<uint8_t> dib, std::vector<uint8_t>* bmp) {
  if (dib.size() < sizeof(BITMAPINFOHEADER)) {
    return false;
  }
  BITMAPINFOHEADER header;
  std::memcpy(&header, dib.data(), sizeof(header));
  if (header.biSize < sizeof(BITMAPINFOHEADER) || header.biSize > dib.size()) {
    return false;
  }

  size_t pixel_offset = header.biSize;
  // A plain BITMAPINFOHEADER keeps its channel masks after the header; the V4
  // and V5 headers carry them inside.
  if (header.biSize == sizeof(BITMAPINFOHEADER)) {
    if (header.biCompression == BI_BITFIELDS) {
      pixel_offset += 3 * sizeof(DWORD);
    } else if (header.biCompression == 6 /* BI_ALPHABITFIELDS */) {
      pixel_offset += 4 * sizeof(DWORD);
    }
  }
  if (header.biClrUsed != 0) {
    pixel_offset += static_cast<size_t>(header.biClrUsed) * sizeof(RGBQUAD);
  } else if (header.biBitCount > 0 && header.biBitCount <= 8) {
    pixel_offset += (static_cast<size_t>(1) << header.biBitCount) *
                    sizeof(RGBQUAD);
  }
  if (pixel_offset >= dib.size()) {
    return false;
  }

  // Screenshots are often 32-bit BI_RGB with every alpha byte zero, which an
  // image decoder would read as fully transparent. Treat that as opaque.
  if (header.biBitCount == 32 && header.biCompression == BI_RGB) {
    bool any_alpha = false;
    for (size_t i = pixel_offset + 3; i < dib.size(); i += 4) {
      if (dib[i] != 0) {
        any_alpha = true;
        break;
      }
    }
    if (!any_alpha) {
      for (size_t i = pixel_offset + 3; i < dib.size(); i += 4) {
        dib[i] = 0xFF;
      }
    }
  }

  BITMAPFILEHEADER file_header = {};
  file_header.bfType = 0x4D42;  // "BM"
  file_header.bfSize = static_cast<DWORD>(sizeof(file_header) + dib.size());
  file_header.bfOffBits =
      static_cast<DWORD>(sizeof(file_header) + pixel_offset);

  bmp->resize(sizeof(file_header) + dib.size());
  std::memcpy(bmp->data(), &file_header, sizeof(file_header));
  std::memcpy(bmp->data() + sizeof(file_header), dib.data(), dib.size());
  return true;
}

}  // namespace

bool ReadClipboardImage(HWND owner, ClipboardImage* image) {
  // Text on the clipboard (a spreadsheet range also carries a bitmap) means
  // the user wants a text paste.
  if (::IsClipboardFormatAvailable(CF_UNICODETEXT)) {
    return false;
  }
  static const UINT png_format = ::RegisterClipboardFormatW(L"PNG");
  const bool has_png =
      png_format != 0 && ::IsClipboardFormatAvailable(png_format);
  const bool has_dib = ::IsClipboardFormatAvailable(CF_DIB) != 0;
  if (!has_png && !has_dib) {
    return false;
  }
  if (!OpenClipboardWithRetry(owner)) {
    return false;
  }

  bool found = false;
  if (has_png &&
      CopyGlobal(::GetClipboardData(png_format), &image->bytes)) {
    image->media_type = "image/png";
    found = true;
  }
  if (!found && has_dib) {
    std::vector<uint8_t> dib;
    if (CopyGlobal(::GetClipboardData(CF_DIB), &dib) &&
        DibToBmp(std::move(dib), &image->bytes)) {
      image->media_type = "image/bmp";
      found = true;
    }
  }
  ::CloseClipboard();
  return found;
}
