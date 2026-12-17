// A pretend Blackmagic DeckLink driver, for testing Spotter's direct DeckLink connection on a Mac
// with no DeckLink card. scripts/fake-decklink.sh builds it into a DeckLinkAPI.framework look-alike.
//
// It offers two inputs:
//   "DeckLink Fake (1)": a moving test picture arriving as 1080i59.94 (or the format named in
//       FAKE_DECKLINK_INCOMING, e.g. "720p59.94"). Ask for another format and it says "no signal"
//       (as the real driver does), unless format detection is on, in which case it reports the
//       real format first.
//   "DeckLink Fake (2)": in use by another app (refuses with E_ACCESSDENIED).
//
// It also copies a mistake in the real driver (seen in 14.5): letting go of a device shuts its
// message port before macOS has finished with the listener on it, which now and then crashes the
// app ("monitored resource vanished"). Spotter must therefore never let go of one;
// FakeDeckLinkConnectionsClosed() counts how often it did.
#include "DeckLinkAPI.h"

#include <dispatch/dispatch.h>
#include <mach/mach.h>

#include <atomic>
#include <chrono>
#include <cstdlib>
#include <cstring>
#include <thread>
#include <vector>

namespace {

template <class T> struct Counted : T {
    std::atomic<int32_t> refs{1};
    ULONG AddRef() override { return (ULONG)++refs; }
    ULONG Release() override {
        int32_t r = --refs;
        if (r == 0) delete this;
        return (ULONG)r;
    }
    HRESULT QueryInterface(REFIID, LPVOID *ppv) override { *ppv = nullptr; return E_NOINTERFACE; }
    virtual ~Counted() = default;
};

bool same(REFIID a, REFIID b) { return memcmp(&a, &b, sizeof a) == 0; }

struct ModeSpec { BMDDisplayMode id; const char *name; long w, h; BMDTimeValue duration; BMDTimeScale scale; BMDFieldDominance fd; };
const ModeSpec kModes[] = {
    {bmdModeNTSC, "NTSC", 720, 486, 1001, 30000, bmdLowerFieldFirst},
    {bmdModeHD1080p2398, "1080p23.98", 1920, 1080, 1001, 24000, bmdProgressiveFrame},
    {bmdModeHD1080p2997, "1080p29.97", 1920, 1080, 1001, 30000, bmdProgressiveFrame},
    {bmdModeHD1080i50, "1080i50", 1920, 1080, 1000, 25000, bmdUpperFieldFirst},
    {bmdModeHD1080i5994, "1080i59.94", 1920, 1080, 1001, 30000, bmdUpperFieldFirst},
    {bmdModeHD1080p5994, "1080p59.94", 1920, 1080, 1001, 60000, bmdProgressiveFrame},
    {bmdModeHD720p5994, "720p59.94", 1280, 720, 1001, 60000, bmdProgressiveFrame},
};
BMDDisplayMode incoming() {
    if (const char *want = getenv("FAKE_DECKLINK_INCOMING"))
        for (const auto &s : kModes) if (strcmp(s.name, want) == 0) return s.id;
    return bmdModeHD1080i5994;
}

struct FakeMode final : Counted<IDeckLinkDisplayMode> {
    ModeSpec spec;
    explicit FakeMode(const ModeSpec &s) : spec(s) {}
    HRESULT GetName(CFStringRef *name) override { *name = CFStringCreateWithCString(nullptr, spec.name, kCFStringEncodingUTF8); return S_OK; }
    BMDDisplayMode GetDisplayMode() override { return spec.id; }
    long GetWidth() override { return spec.w; }
    long GetHeight() override { return spec.h; }
    HRESULT GetFrameRate(BMDTimeValue *d, BMDTimeScale *s) override { *d = spec.duration; *s = spec.scale; return S_OK; }
    BMDFieldDominance GetFieldDominance() override { return spec.fd; }
    BMDDisplayModeFlags GetFlags() override { return 0; }
};

struct FakeModeIterator final : Counted<IDeckLinkDisplayModeIterator> {
    size_t next = 0;
    HRESULT Next(IDeckLinkDisplayMode **m) override {
        if (next >= sizeof kModes / sizeof kModes[0]) { *m = nullptr; return S_FALSE; }
        *m = new FakeMode(kModes[next++]);
        return S_OK;
    }
};

struct FakeFrame final : Counted<IDeckLinkVideoInputFrame> {
    long w, h;
    bool noSignal;
    std::vector<uint8_t> bytes;
    FakeFrame(long w, long h, bool noSignal, int tick) : w(w), h(h), noSignal(noSignal), bytes((size_t)(w * h * 2)) {
        // '2vuy': Cb Y Cr Y. Grey bars that slide sideways, so a frozen picture is easy to tell apart.
        for (long y = 0; y < h; y++)
            for (long x = 0; x < w; x++) {
                size_t i = (size_t)((y * w + x) * 2);
                bytes[i] = 128;
                bytes[i + 1] = noSignal ? 16 : (uint8_t)(16 + (((x + tick * 8) / 120) % 2) * 180 + (y * 30 / h));
            }
    }
    long GetWidth() override { return w; }
    long GetHeight() override { return h; }
    long GetRowBytes() override { return w * 2; }
    BMDPixelFormat GetPixelFormat() override { return bmdFormat8BitYUV; }
    BMDFrameFlags GetFlags() override { return noSignal ? (BMDFrameFlags)bmdFrameHasNoInputSource : 0; }
    HRESULT GetBytes(void **b) override { *b = bytes.data(); return S_OK; }
    HRESULT GetTimecode(BMDTimecodeFormat, IDeckLinkTimecode **t) override { *t = nullptr; return E_FAIL; }
    HRESULT GetAncillaryData(IDeckLinkVideoFrameAncillary **a) override { *a = nullptr; return E_FAIL; }
    HRESULT GetStreamTime(BMDTimeValue *, BMDTimeValue *, BMDTimeScale) override { return E_FAIL; }
    HRESULT GetHardwareReferenceTimestamp(BMDTimeScale, BMDTimeValue *, BMDTimeValue *) override { return E_FAIL; }
};

struct FakeInput final : Counted<IDeckLinkInput> {
    bool busy;
    IDeckLinkInputCallback *callback = nullptr;
    BMDDisplayMode mode = 0;
    bool detect = false, enabled = false;
    std::atomic<bool> running{false};
    std::thread thread;
    explicit FakeInput(bool busy) : busy(busy) {}
    ~FakeInput() override { StopStreams(); }

    HRESULT DoesSupportVideoMode(BMDVideoConnection, BMDDisplayMode, BMDPixelFormat, BMDVideoInputConversionMode,
                                 BMDSupportedVideoModeFlags, BMDDisplayMode *, bool *supported) override { *supported = true; return S_OK; }
    HRESULT GetDisplayMode(BMDDisplayMode id, IDeckLinkDisplayMode **m) override {
        for (const auto &s : kModes) if (s.id == id) { *m = new FakeMode(s); return S_OK; }
        *m = nullptr;
        return E_INVALIDARG;
    }
    HRESULT GetDisplayModeIterator(IDeckLinkDisplayModeIterator **it) override { *it = new FakeModeIterator(); return S_OK; }
    HRESULT SetScreenPreviewCallback(IDeckLinkScreenPreviewCallback *) override { return S_OK; }
    HRESULT EnableVideoInput(BMDDisplayMode m, BMDPixelFormat, BMDVideoInputFlags flags) override {
        if (busy) return E_ACCESSDENIED;
        mode = m;
        detect = (flags & bmdVideoInputEnableFormatDetection) != 0;
        enabled = true;
        return S_OK;
    }
    HRESULT DisableVideoInput() override { enabled = false; return S_OK; }
    HRESULT GetAvailableVideoFrameCount(uint32_t *n) override { *n = 0; return S_OK; }
    HRESULT SetVideoInputFrameMemoryAllocator(IDeckLinkMemoryAllocator *) override { return S_OK; }
    HRESULT EnableAudioInput(BMDAudioSampleRate, BMDAudioSampleType, uint32_t) override { return S_OK; }
    HRESULT DisableAudioInput() override { return S_OK; }
    HRESULT GetAvailableAudioSampleFrameCount(uint32_t *n) override { *n = 0; return S_OK; }
    HRESULT StartStreams() override {
        if (!enabled) return E_FAIL;
        if (running.exchange(true)) return S_OK;
        thread = std::thread([this] { run(); });
        return S_OK;
    }
    HRESULT StopStreams() override {
        running = false;
        if (thread.joinable() && thread.get_id() != std::this_thread::get_id()) thread.join();
        return S_OK;
    }
    HRESULT PauseStreams() override { return S_OK; }
    HRESULT FlushStreams() override { return S_OK; }
    HRESULT SetCallback(IDeckLinkInputCallback *cb) override {
        if (cb) cb->AddRef();
        if (callback) callback->Release();
        callback = cb;
        return S_OK;
    }
    HRESULT GetHardwareReferenceClock(BMDTimeScale, BMDTimeValue *, BMDTimeValue *, BMDTimeValue *) override { return E_FAIL; }

    void run() {
        int tick = 0;
        bool told = false;
        while (running) {
            std::this_thread::sleep_for(std::chrono::milliseconds(33));
            IDeckLinkInputCallback *cb = callback;
            if (!cb) continue;
            bool wrong = mode != incoming();
            if (wrong && detect && !told) {
                // The real driver reports what's really coming in; the app then switches to it.
                told = true;
                for (const auto &s : kModes) if (s.id == incoming()) {
                    auto *m = new FakeMode(s);
                    cb->VideoInputFormatChanged(bmdVideoInputDisplayModeChanged, m, bmdDetectedVideoInputYCbCr422);
                    m->Release();
                }
                continue;
            }
            long w = 1920, h = 1080;
            for (const auto &s : kModes) if (s.id == mode) { w = s.w; h = s.h; }
            auto *f = new FakeFrame(w, h, wrong, tick++);
            cb->VideoInputFrameArrived(f, nullptr);
            f->Release();
        }
    }
};

struct FakeAttributes final : Counted<IDeckLinkProfileAttributes> {
    HRESULT GetFlag(BMDDeckLinkAttributeID id, bool *v) override { *v = id == BMDDeckLinkSupportsInputFormatDetection; return S_OK; }
    HRESULT GetInt(BMDDeckLinkAttributeID, int64_t *v) override { *v = 0; return E_INVALIDARG; }
    HRESULT GetFloat(BMDDeckLinkAttributeID, double *v) override { *v = 0; return E_INVALIDARG; }
    HRESULT GetString(BMDDeckLinkAttributeID, CFStringRef *v) override { *v = nullptr; return E_INVALIDARG; }
};

std::atomic<int32_t> gClosed{0};

/// The real driver's connection to a device, closed in the same wrong order.
struct Connection {
    mach_port_t port = MACH_PORT_NULL;
    dispatch_queue_t queue = dispatch_queue_create("fake-decklink", nullptr);
    dispatch_source_t source = nullptr;
    Connection() {
        mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &port);
        source = dispatch_source_create(DISPATCH_SOURCE_TYPE_MACH_RECV, port, 0, queue);
        dispatch_source_set_event_handler_f(source, [](void *) {});
        dispatch_resume(source);
    }
    ~Connection() {
        gClosed++;
        dispatch_barrier_sync(queue, ^{ dispatch_release(source); });   // never cancelled first
        dispatch_release(queue);
        mach_port_mod_refs(mach_task_self(), port, MACH_PORT_RIGHT_RECEIVE, -1);
    }
};

struct FakeDeckLink final : Counted<IDeckLink> {
    int number;
    Connection connection;
    explicit FakeDeckLink(int n) : number(n) {}
    HRESULT QueryInterface(REFIID iid, LPVOID *ppv) override {
        if (same(iid, IID_IDeckLinkInput)) { *ppv = static_cast<IDeckLinkInput *>(new FakeInput(number == 2)); return S_OK; }
        if (same(iid, IID_IDeckLinkProfileAttributes)) { *ppv = static_cast<IDeckLinkProfileAttributes *>(new FakeAttributes()); return S_OK; }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    HRESULT GetModelName(CFStringRef *n) override { *n = CFSTR("DeckLink Fake"); CFRetain(*n); return S_OK; }
    HRESULT GetDisplayName(CFStringRef *n) override {
        *n = CFStringCreateWithFormat(nullptr, nullptr, CFSTR("DeckLink Fake (%d)"), number);
        return S_OK;
    }
};

struct FakeIterator final : Counted<IDeckLinkIterator> {
    int next = 1;
    HRESULT Next(IDeckLink **d) override {
        if (next > 2) { *d = nullptr; return S_FALSE; }
        *d = new FakeDeckLink(next++);
        return S_OK;
    }
};

/// Hands over each device once, from the driver's own thread, as the real one does.
struct FakeDiscovery final : Counted<IDeckLinkDiscovery> {
    HRESULT InstallDeviceNotifications(IDeckLinkDeviceNotificationCallback *cb) override {
        if (!cb) return E_INVALIDARG;
        cb->AddRef();
        std::thread([cb] {
            for (int n = 1; n <= 2; n++) {
                std::this_thread::sleep_for(std::chrono::milliseconds(20));
                auto *d = new FakeDeckLink(n);
                cb->DeckLinkDeviceArrived(d);
                d->Release();
            }
        }).detach();
        return S_OK;
    }
    HRESULT UninstallDeviceNotifications() override { return S_OK; }
};

struct FakeInfo final : Counted<IDeckLinkAPIInformation> {
    HRESULT GetFlag(BMDDeckLinkAPIInformationID, bool *) override { return E_INVALIDARG; }
    HRESULT GetInt(BMDDeckLinkAPIInformationID, int64_t *) override { return E_INVALIDARG; }
    HRESULT GetFloat(BMDDeckLinkAPIInformationID, double *) override { return E_INVALIDARG; }
    HRESULT GetString(BMDDeckLinkAPIInformationID id, CFStringRef *v) override {
        if (id != BMDDeckLinkAPIVersion) return E_INVALIDARG;
        *v = CFSTR("0.0 (pretend)");
        CFRetain(*v);
        return S_OK;
    }
};

} // namespace

extern "C" __attribute__((visibility("default"))) IDeckLinkIterator *CreateDeckLinkIteratorInstance_0004(void) { return new FakeIterator(); }
extern "C" __attribute__((visibility("default"))) IDeckLinkDiscovery *CreateDeckLinkDiscoveryInstance_0003(void) { return new FakeDiscovery(); }
extern "C" __attribute__((visibility("default"))) int32_t FakeDeckLinkConnectionsClosed(void) { return gClosed; }
extern "C" __attribute__((visibility("default"))) IDeckLinkAPIInformation *CreateDeckLinkAPIInformationInstance_0001(void) { return new FakeInfo(); }
