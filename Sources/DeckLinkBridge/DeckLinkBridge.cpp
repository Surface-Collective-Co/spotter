#include "DeckLinkBridge.h"
#include "sdk/DeckLinkAPI.h"

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <condition_variable>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <string>
#include <vector>

namespace {

// MARK: Loading Blackmagic's driver library
//
// The library is loaded only when Spotter first asks, so Spotter works on Macs without it.
// Every question below goes through `driver()`, which does the loading: nothing may assume
// it has already happened.

typedef IDeckLinkDiscovery *(*CreateDiscoveryFn)(void);
typedef IDeckLinkAPIInformation *(*CreateInfoFn)(void);

// MARK: The inputs, each connected to once and kept
//
// Blackmagic's driver (seen in 14.5) closes a device's connection in the wrong order: the message
// port goes before macOS has finished with the listener on it, which can crash the app ("monitored
// resource vanished"). Listing devices with an IDeckLinkIterator opens and closes at least one
// connection per device every time, and the program feed used to do that each minute.
// So the driver's discovery service hands over each device once, and Spotter never lets go of one:
// not between uses, and not when it's unplugged (a little memory, once per unplugging).
// Never use an IDeckLinkIterator here, and never Release an IDeckLink.

typedef std::chrono::steady_clock Clock;

class Devices final : public IDeckLinkDeviceNotificationCallback {
public:
    /// Every device the driver has now. Right after starting, waits briefly for them to be reported.
    std::vector<IDeckLink *> all() {
        std::unique_lock<std::mutex> hold(lock);
        while (Clock::now() < giveUp) {
            Clock::time_point until = present.empty() ? giveUp : std::min(giveUp, lastArrival + kSettle);
            if (Clock::now() >= until) break;
            changed.wait_until(hold, until);
        }
        return present;
    }

    HRESULT DeckLinkDeviceArrived(IDeckLink *d) override {
        if (!d) return S_OK;
        d->AddRef();   // kept for the life of the app
        std::lock_guard<std::mutex> hold(lock);
        present.push_back(d);
        lastArrival = Clock::now();
        changed.notify_all();
        return S_OK;
    }
    HRESULT DeckLinkDeviceRemoved(IDeckLink *d) override {
        std::lock_guard<std::mutex> hold(lock);
        present.erase(std::remove(present.begin(), present.end(), d), present.end());
        return S_OK;
    }
    HRESULT QueryInterface(REFIID, LPVOID *ppv) override { *ppv = nullptr; return E_NOINTERFACE; }
    // Lives as long as the app, like the devices.
    ULONG AddRef() override { return 1; }
    ULONG Release() override { return 1; }

private:
    static constexpr std::chrono::milliseconds kSettle{300}, kLongest{2000};
    std::mutex lock;
    std::condition_variable changed;
    std::vector<IDeckLink *> present;
    Clock::time_point lastArrival{};
    const Clock::time_point giveUp = Clock::now() + kLongest;
};

struct Driver {
    bool installed = false;        // the library's folder is there
    std::string loadError;         // why it wouldn't load, if it wouldn't
    Devices *devices = nullptr;    // never freed
    CreateInfoFn createInfo = nullptr;
    bool usable() const { return devices != nullptr; }
};

std::mutex gLoadLock;
bool gLoaded = false;
std::string gPath = "/Library/Frameworks/DeckLinkAPI.framework";
Driver gDriver;

std::string utf8(CFStringRef s) {
    if (!s) return "";
    char buf[512];
    std::string out = CFStringGetCString(s, buf, sizeof buf, kCFStringEncodingUTF8) ? buf : "";
    CFRelease(s);
    return out;
}

Driver driver() {
    std::lock_guard<std::mutex> hold(gLoadLock);
    if (gLoaded) return gDriver;
    gLoaded = true;
    gDriver = Driver();
    CFStringRef path = CFStringCreateWithCString(nullptr, gPath.c_str(), kCFStringEncodingUTF8);
    CFURLRef url = path ? CFURLCreateWithFileSystemPath(nullptr, path, kCFURLPOSIXPathStyle, true) : nullptr;
    if (path) CFRelease(path);
    if (!url) return gDriver;
    CFBundleRef bundle = CFBundleCreate(nullptr, url);   // kept for the life of the app
    CFRelease(url);
    if (!bundle) return gDriver;
    gDriver.installed = true;
    CFErrorRef error = nullptr;
    if (!CFBundleLoadExecutableAndReturnError(bundle, &error)) {
        gDriver.loadError = error ? utf8(CFErrorCopyDescription(error)) : "macOS wouldn't load it";
        if (error) CFRelease(error);
        return gDriver;
    }
    gDriver.createInfo = (CreateInfoFn)CFBundleGetFunctionPointerForName(bundle, CFSTR("CreateDeckLinkAPIInformationInstance_0001"));
    auto createDiscovery = (CreateDiscoveryFn)CFBundleGetFunctionPointerForName(bundle, CFSTR("CreateDeckLinkDiscoveryInstance_0003"));
    if (!createDiscovery) {
        gDriver.loadError = "it doesn't offer the connection Spotter uses";
        return gDriver;
    }
    IDeckLinkDiscovery *discovery = createDiscovery();   // kept for the life of the app
    auto *devices = new Devices();
    if (discovery && discovery->InstallDeviceNotifications(devices) == S_OK) gDriver.devices = devices;
    else gDriver.loadError = "it wouldn't start looking for inputs";
    return gDriver;
}

std::string driverVersion(const Driver &d) {
    if (!d.createInfo) return "";
    IDeckLinkAPIInformation *info = d.createInfo();
    if (!info) return "";
    CFStringRef v = nullptr;
    std::string out = info->GetString(BMDDeckLinkAPIVersion, &v) == S_OK ? utf8(v) : "";
    info->Release();
    return out;
}

std::string displayName(IDeckLink *d) {
    CFStringRef name = nullptr;
    return d->GetDisplayName(&name) == S_OK ? utf8(name) : "";
}

/// "Blackmagic DeckLink Quad (8)" (macOS's name) and "DeckLink Quad (8)" (the driver's) are the same input.
std::string normalized(std::string s) {
    for (auto &c : s) c = (char)tolower((unsigned char)c);
    const std::string prefix = "blackmagic ";
    if (s.rfind(prefix, 0) == 0) s = s.substr(prefix.size());
    return s;
}

/// A format as people write it: "1080i59.94" (fields a second when interlaced).
struct Mode {
    BMDDisplayMode id = 0;
    std::string label, name;
    int preference = 0;   // among modes with the same label: ordinary widescreen and true progressive first
};

Mode describe(IDeckLinkDisplayMode *m) {
    Mode out;
    out.id = m->GetDisplayMode();
    BMDTimeValue duration = 0;
    BMDTimeScale scale = 0;
    m->GetFrameRate(&duration, &scale);
    double rate = duration > 0 ? (double)scale / (double)duration : 0;
    BMDFieldDominance fd = m->GetFieldDominance();
    bool interlaced = fd == bmdLowerFieldFirst || fd == bmdUpperFieldFirst;
    if (interlaced) rate *= 2;
    long w = m->GetWidth(), h = m->GetHeight();
    char r[24];
    if (fabs(rate - round(rate)) < 0.005) snprintf(r, sizeof r, "%d", (int)round(rate));
    else snprintf(r, sizeof r, "%.2f", rate);
    out.label = std::to_string(h) + (interlaced ? "i" : "p") + r;
    CFStringRef name = nullptr;
    out.name = m->GetName(&name) == S_OK ? utf8(name) : out.label;
    out.preference = ((w * 9 == h * 16 || h <= 576) ? 2 : 0) + (fd != bmdProgressiveSegmentedFrame ? 1 : 0);
    return out;
}

std::string modeName(IDeckLinkDisplayMode *m) {
    return m ? describe(m).label : "an unknown format";
}

std::vector<Mode> modes(IDeckLinkInput *input) {
    std::vector<Mode> out;
    IDeckLinkDisplayModeIterator *it = nullptr;
    if (input->GetDisplayModeIterator(&it) != S_OK || !it) return out;
    IDeckLinkDisplayMode *m = nullptr;
    while (it->Next(&m) == S_OK) {
        out.push_back(describe(m));
        m->Release();
    }
    it->Release();
    return out;
}

/// The input with this name (not the caller's to release), and the names of the others.
IDeckLink *find(const Driver &drv, const char *name, std::string *others) {
    if (!drv.devices) return nullptr;
    std::string want = normalized(name ? name : "");
    IDeckLink *found = nullptr;
    for (IDeckLink *d : drv.devices->all()) {
        std::string n = displayName(d);
        if (!found && normalized(n) == want) { found = d; continue; }
        if (others) *others += (others->empty() ? "" : ", ") + n;
    }
    return found;
}

void put(char *err, int len, const std::string &s) {
    if (err && len > 0) snprintf(err, (size_t)len, "%s", s.c_str());
}

class Callback final : public IDeckLinkInputCallback {
public:
    Callback(IDeckLinkInput *input, void *ctx, DLFrameFn frame, DLNoteFn note)
        : input(input), ctx(ctx), frame(frame), note(note) {}

    std::atomic<bool> closing{false};

    HRESULT QueryInterface(REFIID iid, LPVOID *ppv) override {
        CFUUIDBytes unknown = CFUUIDGetUUIDBytes(IUnknownUUID);
        if (memcmp(&iid, &unknown, sizeof iid) == 0 || memcmp(&iid, &IID_IDeckLinkInputCallback, sizeof iid) == 0) {
            *ppv = this;
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    ULONG AddRef() override { return (ULONG)++refs; }
    ULONG Release() override {
        int32_t r = --refs;
        if (r == 0) delete this;
        return (ULONG)r;
    }

    /// The switcher's format differs from the one asked for: switch to what's actually coming in.
    HRESULT VideoInputFormatChanged(BMDVideoInputFormatChangedEvents, IDeckLinkDisplayMode *mode,
                                    BMDDetectedVideoInputFormatFlags flags) override {
        if (closing || !mode) return S_OK;
        BMDPixelFormat pf = (flags & bmdDetectedVideoInputRGB444) ? bmdFormat8BitBGRA : bmdFormat8BitYUV;
        input->PauseStreams();
        HRESULT r = input->EnableVideoInput(mode->GetDisplayMode(), pf, bmdVideoInputEnableFormatDetection);
        input->FlushStreams();
        input->StartStreams();
        std::string m = "The switcher is sending " + modeName(mode) + (r == S_OK ? "" : " (the driver wouldn't switch to it)");
        if (note) note(ctx, m.c_str());
        return S_OK;
    }

    HRESULT VideoInputFrameArrived(IDeckLinkVideoInputFrame *f, IDeckLinkAudioInputPacket *) override {
        if (closing || !f || !frame) return S_OK;
        bool noSignal = (f->GetFlags() & bmdFrameHasNoInputSource) != 0;
        void *bytes = nullptr;
        if (f->GetBytes(&bytes) != S_OK || !bytes) return S_OK;
        frame(ctx, bytes, f->GetWidth(), f->GetHeight(), f->GetRowBytes(), (uint32_t)f->GetPixelFormat(), noSignal);
        return S_OK;
    }

private:
    ~Callback() = default;
    std::atomic<int32_t> refs{1};
    IDeckLinkInput *input;
    void *ctx;
    DLFrameFn frame;
    DLNoteFn note;
};

} // namespace

struct DLCapture {
    IDeckLinkInput *input;
    Callback *callback;
};

extern "C" void dl_use_framework(const char *path) {
    std::lock_guard<std::mutex> hold(gLoadLock);
    gPath = path ? path : "";
    gLoaded = false;
}

extern "C" bool dl_driver_present(void) { return driver().usable(); }

extern "C" char *dl_driver_note(void) {
    Driver d = driver();
    std::string s;
    if (!d.installed) s = "not installed on this Mac";
    else if (!d.usable()) s = "installed, but Spotter couldn't use it: " + d.loadError;
    else {
        std::string v = driverVersion(d);
        s = v.empty() ? "installed" : "version " + v;
    }
    return strdup(s.c_str());
}

extern "C" char *dl_input_names(void) {
    Driver drv = driver();
    if (!drv.devices) return nullptr;
    std::string all;
    for (IDeckLink *d : drv.devices->all()) {
        IDeckLinkInput *in = nullptr;
        if (d->QueryInterface(IID_IDeckLinkInput, (void **)&in) == S_OK) {
            all += displayName(d) + "\n";
            in->Release();
        }
    }
    return all.empty() ? nullptr : strdup(all.c_str());
}

extern "C" char *dl_input_formats(const char *name) {
    IDeckLink *found = find(driver(), name, nullptr);
    if (!found) return nullptr;
    std::string all;
    IDeckLinkInput *input = nullptr;
    if (found->QueryInterface(IID_IDeckLinkInput, (void **)&input) == S_OK) {
        std::vector<std::string> seen;
        for (const Mode &m : modes(input)) {
            bool dup = false;
            for (const auto &s : seen) dup = dup || s == m.label;
            if (dup) continue;
            seen.push_back(m.label);
            all += m.label + "\n";
        }
        input->Release();
    }
    return all.empty() ? nullptr : strdup(all.c_str());
}

extern "C" DLCapture *dl_open(const char *name, const char *format, void *ctx, DLFrameFn frame, DLNoteFn note,
                              char *err, int errLength) {
    Driver drv = driver();
    if (!drv.installed) {
        put(err, errLength, "Blackmagic Desktop Video's driver isn't installed on this Mac");
        return nullptr;
    }
    if (!drv.usable()) {
        put(err, errLength, "Spotter couldn't use Blackmagic's driver: " + drv.loadError);
        return nullptr;
    }
    std::string names;
    IDeckLink *found = find(drv, name, &names);
    if (!found) {
        put(err, errLength, "Blackmagic's driver has no input called " + std::string(name ? name : "")
            + (names.empty() ? " (it lists no inputs at all)" : " (it has: " + names + ")"));
        return nullptr;
    }

    IDeckLinkInput *input = nullptr;
    if (found->QueryInterface(IID_IDeckLinkInput, (void **)&input) != S_OK) {
        put(err, errLength, "that DeckLink connection can't take pictures in");
        return nullptr;
    }
    bool detect = false;
    IDeckLinkProfileAttributes *attrs = nullptr;
    if (found->QueryInterface(IID_IDeckLinkProfileAttributes, (void **)&attrs) == S_OK) {
        attrs->GetFlag(BMDDeckLinkSupportsInputFormatDetection, &detect);
        attrs->Release();
    }

    // A format the person chose is asked for exactly. Otherwise start at 1080i59.94 (US church
    // video) and, where the input can tell, follow whatever is really coming in.
    std::string chosen = format ? format : "";
    BMDDisplayMode mode = bmdModeHD1080i5994;
    std::string asked = "1080i59.94";
    if (!chosen.empty()) {
        const Mode *best = nullptr;
        std::vector<Mode> all = modes(input);
        std::string offered;
        for (const Mode &m : all) {
            if (m.label == chosen && (!best || m.preference > best->preference)) best = &m;
            if (offered.find(m.label) == std::string::npos) offered += (offered.empty() ? "" : ", ") + m.label;
        }
        if (!best) {
            put(err, errLength, "this input has no " + chosen + " format (it has: " + offered + ")");
            input->Release();
            return nullptr;
        }
        mode = best->id;
        asked = best->label;
        detect = false;
    }

    auto *cb = new Callback(input, ctx, frame, note);
    input->SetCallback(cb);
    HRESULT r = input->EnableVideoInput(mode, bmdFormat8BitYUV,
                                        detect ? bmdVideoInputEnableFormatDetection : bmdVideoInputFlagDefault);
    if (r == S_OK) r = input->StartStreams();
    if (r != S_OK) {
        char code[16];
        snprintf(code, sizeof code, "0x%08X", (unsigned)r);
        put(err, errLength, r == E_ACCESSDENIED
            ? "another app is using this input (the driver lets one app at a time read it)"
            : std::string("the driver wouldn't start it (") + code + ")");
        input->SetCallback(nullptr);
        input->DisableVideoInput();
        input->Release();
        cb->Release();
        return nullptr;
    }
    if (note && !chosen.empty()) note(ctx, ("Asked for " + asked + ", as chosen in Setup").c_str());
    else if (note && !detect) note(ctx, "This input can't tell which format is coming in, so Spotter asked for 1080i59.94");
    return new DLCapture{input, cb};
}

extern "C" void dl_close(DLCapture *c) {
    if (!c) return;
    c->callback->closing = true;
    c->input->StopStreams();
    c->input->SetCallback(nullptr);
    c->input->DisableVideoInput();
    c->input->Release();
    c->callback->Release();
    delete c;
}
