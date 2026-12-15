// A small C front for Blackmagic's DeckLink driver, so Swift can watch a DeckLink input directly
// (the way ProPresenter and OBS do) instead of through macOS's webcam system.
#ifndef DECKLINK_BRIDGE_H
#define DECKLINK_BRIDGE_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct DLCapture DLCapture;

/// One picture. `pixelFormat` is a four-letter code ('2vuy' or 'BGRA'). The bytes are only valid
/// during the call. `noSignal` is true when the driver says nothing is coming into the input
/// (which is also what it says when the input is set to a format the switcher isn't sending).
typedef void (*DLFrameFn)(void *ctx, const void *bytes, long width, long height, long rowBytes,
                          uint32_t pixelFormat, bool noSignal);
/// Something worth noting, in plain words (for example the format the switcher is sending).
typedef void (*DLNoteFn)(void *ctx, const char *message);

/// For tests: load the driver from this folder instead of /Library/Frameworks/DeckLinkAPI.framework.
void dl_use_framework(const char *path);

/// Whether Blackmagic Desktop Video's driver is installed on this Mac and Spotter could load it.
bool dl_driver_present(void);

/// The driver's state in plain words ("version 14.5", "not installed", why it wouldn't load).
/// Free with free().
char *dl_driver_note(void);

/// The driver's input names, one per line ("DeckLink Quad (8)"). Free with free(). NULL if none.
char *dl_input_names(void);

/// The formats this input can take in, one per line ("1080i59.94"). Free with free(). NULL if none.
char *dl_input_formats(const char *name);

/// Starts watching the input with this name. With `format` NULL or empty, Spotter follows whatever
/// format is coming in; otherwise it asks for exactly that one (a line from dl_input_formats).
/// On failure returns NULL and puts a plain reason in `err`.
DLCapture *dl_open(const char *name, const char *format, void *ctx, DLFrameFn frame, DLNoteFn note,
                   char *err, int errLength);

/// Stops watching. No callbacks arrive after this returns.
void dl_close(DLCapture *capture);

#ifdef __cplusplus
}
#endif

#endif
