#ifdef _WIN32
#define COBJMACROS
#include <windows.h>
#include <mmdeviceapi.h>
#include <audioclient.h>
#include <audiopolicy.h>
#include <tlhelp32.h>
#include <stdlib.h>

#include "wasapi.h"

// Свои копии GUID: в C заголовки только объявляют их, а uuid.lib в сборке Swift не подключена.
static const CLSID ClsidEnumerator = {0xBCDE0395, 0xE52F, 0x467C, {0x8E, 0x3D, 0xC4, 0x57, 0x92, 0x91, 0x69, 0x2E}};
static const IID IidEnumerator = {0xA95664D2, 0x9614, 0x4F35, {0xA7, 0x46, 0xDE, 0x8D, 0xB6, 0x36, 0x17, 0xE6}};
static const IID IidClient = {0x1CB9AD4C, 0xDBFA, 0x4C32, {0xB1, 0x78, 0xC2, 0xF5, 0x68, 0xA7, 0x03, 0xB2}};
static const IID IidCapture = {0xC8ADBD64, 0xE71E, 0x48A0, {0xA4, 0xDE, 0x18, 0x5C, 0x39, 0x5C, 0xD3, 0x17}};
static const GUID SubtypeFloat = {0x00000003, 0x0000, 0x0010, {0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71}};
static const IID IidSessions = {0x77AA99A0, 0x1BD6, 0x484F, {0x8B, 0xC7, 0x2C, 0x65, 0x4C, 0x9A, 0x9B, 0x6F}};
static const IID IidSession2 = {0xBFB7FF88, 0x7239, 0x4FC9, {0x8F, 0xA2, 0x07, 0xC9, 0x50, 0xBE, 0x9C, 0x6D}};
static const IID IidUnknown = {0x00000000, 0x0000, 0x0000, {0xC0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46}};
static const IID IidAgile = {0x94EA2B94, 0xE9CC, 0x49E0, {0xC0, 0xFF, 0xEE, 0x64, 0xCA, 0x8F, 0x5B, 0x90}};
static const IID IidActivated = {0x41D949AB, 0x9862, 0x444A, {0x80, 0xF6, 0xC2, 0x61, 0x33, 0x4D, 0xA5, 0xEB}};

struct wasapi {
    IAudioClient *client;
    IAudioCaptureClient *capture;
    int channels, rate, bits, block, isFloat;
};

int wasapi_init(void)
{
    HRESULT hr = CoInitializeEx(NULL, COINIT_MULTITHREADED);
    return SUCCEEDED(hr) ? 0 : (int)hr;
}

void wasapi_done(void)
{
    CoUninitialize();
}

wasapi *wasapi_open(int loopback, long *err)
{
    IMMDeviceEnumerator *en = NULL;
    IMMDevice *dev = NULL;
    IAudioClient *client = NULL;
    IAudioCaptureClient *capture = NULL;
    WAVEFORMATEX *fmt = NULL;
    wasapi *w = NULL;

    HRESULT hr = CoCreateInstance(&ClsidEnumerator, NULL, CLSCTX_ALL, &IidEnumerator, (void **)&en);
    if (SUCCEEDED(hr))
        hr = IMMDeviceEnumerator_GetDefaultAudioEndpoint(en, loopback ? eRender : eCapture, eConsole, &dev);
    if (SUCCEEDED(hr))
        hr = IMMDevice_Activate(dev, &IidClient, CLSCTX_ALL, NULL, (void **)&client);
    if (SUCCEEDED(hr))
        hr = IAudioClient_GetMixFormat(client, &fmt);
    // Буфер на секунду: читаем раз в 10 мс, запас на случай, когда поток надолго занят.
    if (SUCCEEDED(hr))
        hr = IAudioClient_Initialize(client, AUDCLNT_SHAREMODE_SHARED, loopback ? AUDCLNT_STREAMFLAGS_LOOPBACK : 0,
                                     10000000, 0, fmt, NULL);
    if (SUCCEEDED(hr))
        hr = IAudioClient_GetService(client, &IidCapture, (void **)&capture);
    if (SUCCEEDED(hr))
        hr = IAudioClient_Start(client);

    if (SUCCEEDED(hr)) {
        w = calloc(1, sizeof *w);
        w->client = client;
        w->capture = capture;
        w->channels = fmt->nChannels;
        w->rate = (int)fmt->nSamplesPerSec;
        w->bits = fmt->wBitsPerSample;
        w->block = fmt->nBlockAlign;
        w->isFloat = fmt->wFormatTag == WAVE_FORMAT_IEEE_FLOAT
            || (fmt->wFormatTag == WAVE_FORMAT_EXTENSIBLE && IsEqualGUID(&((WAVEFORMATEXTENSIBLE *)fmt)->SubFormat, &SubtypeFloat));
    } else {
        if (capture)
            IAudioCaptureClient_Release(capture);
        if (client)
            IAudioClient_Release(client);
        if (err)
            *err = (long)hr;
    }
    if (fmt)
        CoTaskMemFree(fmt);
    if (dev)
        IMMDevice_Release(dev);
    if (en)
        IMMDeviceEnumerator_Release(en);
    return w;
}

// Ждёт ActivateAudioInterfaceAsync: объект обязан быть "проворным" (IAgileObject), иначе Windows его не примет.
typedef struct {
    IActivateAudioInterfaceCompletionHandlerVtbl *lpVtbl;
    LONG refs;
    HANDLE done;
} activation;

static ULONG STDMETHODCALLTYPE activation_addref(IActivateAudioInterfaceCompletionHandler *self)
{
    return (ULONG)InterlockedIncrement(&((activation *)self)->refs);
}

static ULONG STDMETHODCALLTYPE activation_release(IActivateAudioInterfaceCompletionHandler *self)
{
    activation *a = (activation *)self;
    LONG n = InterlockedDecrement(&a->refs);
    if (n == 0) {
        CloseHandle(a->done);
        free(a);
    }
    return (ULONG)n;
}

static HRESULT STDMETHODCALLTYPE activation_query(IActivateAudioInterfaceCompletionHandler *self, REFIID riid, void **out)
{
    if (IsEqualIID(riid, &IidUnknown) || IsEqualIID(riid, &IidActivated) || IsEqualIID(riid, &IidAgile)) {
        *out = self;
        activation_addref(self);
        return S_OK;
    }
    *out = NULL;
    return E_NOINTERFACE;
}

static HRESULT STDMETHODCALLTYPE activation_completed(IActivateAudioInterfaceCompletionHandler *self, IActivateAudioInterfaceAsyncOperation *op)
{
    (void)op;
    SetEvent(((activation *)self)->done);
    return S_OK;
}

static IActivateAudioInterfaceCompletionHandlerVtbl activationVtbl = {
    activation_query, activation_addref, activation_release, activation_completed,
};

wasapi *wasapi_open_process(unsigned int pid, long *err)
{
    // AUDIOCLIENT_ACTIVATION_PARAMS: петля процесса (1) вместе с его дочерними процессами (0).
    struct { int type; DWORD pid; int mode; } params = {1, pid, 0};
    PROPVARIANT pv;
    ZeroMemory(&pv, sizeof pv);
    pv.vt = VT_BLOB;
    pv.blob.cbSize = sizeof params;
    pv.blob.pBlobData = (BYTE *)&params;

    activation *a = calloc(1, sizeof *a);
    if (!a)
        return NULL;
    a->lpVtbl = &activationVtbl;
    a->refs = 1;
    a->done = CreateEventW(NULL, FALSE, FALSE, NULL);

    IActivateAudioInterfaceAsyncOperation *op = NULL;
    IUnknown *unk = NULL;
    IAudioClient *client = NULL;
    IAudioCaptureClient *capture = NULL;
    wasapi *w = NULL;
    HRESULT hr = ActivateAudioInterfaceAsync(L"VAD\\Process_Loopback", &IidClient, &pv,
                                             (IActivateAudioInterfaceCompletionHandler *)a, &op);
    if (SUCCEEDED(hr) && WaitForSingleObject(a->done, 5000) != WAIT_OBJECT_0)
        hr = HRESULT_FROM_WIN32(ERROR_TIMEOUT);
    if (SUCCEEDED(hr)) {
        HRESULT activated = E_FAIL;
        hr = IActivateAudioInterfaceAsyncOperation_GetActivateResult(op, &activated, &unk);
        if (SUCCEEDED(hr))
            hr = activated;
    }
    if (SUCCEEDED(hr))
        hr = IUnknown_QueryInterface(unk, &IidClient, (void **)&client);
    // У петли процесса нет своего формата: просим стерео float 48 кГц, Windows пересчитает сама.
    WAVEFORMATEX fmt = {WAVE_FORMAT_IEEE_FLOAT, 2, 48000, 48000 * 8, 8, 32, 0};
    if (SUCCEEDED(hr))
        hr = IAudioClient_Initialize(client, AUDCLNT_SHAREMODE_SHARED,
                                     AUDCLNT_STREAMFLAGS_LOOPBACK | AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM | AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY,
                                     10000000, 0, &fmt, NULL);
    if (SUCCEEDED(hr))
        hr = IAudioClient_GetService(client, &IidCapture, (void **)&capture);
    if (SUCCEEDED(hr))
        hr = IAudioClient_Start(client);
    if (SUCCEEDED(hr) && (w = calloc(1, sizeof *w))) {
        w->client = client;
        w->capture = capture;
        w->channels = 2;
        w->rate = 48000;
        w->bits = 32;
        w->block = 8;
        w->isFloat = 1;
    } else {
        if (capture)
            IAudioCaptureClient_Release(capture);
        if (client)
            IAudioClient_Release(client);
        if (err)
            *err = (long)hr;
    }
    if (unk)
        IUnknown_Release(unk);
    if (op)
        IActivateAudioInterfaceAsyncOperation_Release(op);
    activation_release((IActivateAudioInterfaceCompletionHandler *)a);
    return w;
}

unsigned int wasapi_process_root(unsigned int pid)
{
    HANDLE snap = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
    if (snap == INVALID_HANDLE_VALUE)
        return pid;
    // Поднимаемся к родителю, пока это та же программа: у браузера звук и микрофон в служебных процессах.
    for (int depth = 0; depth < 8; depth++) {
        PROCESSENTRY32W self = {sizeof self}, parent = {sizeof parent};
        BOOL foundSelf = FALSE, foundParent = FALSE;
        for (BOOL ok = Process32FirstW(snap, &self); ok; ok = Process32NextW(snap, &self))
            if (self.th32ProcessID == pid) {
                foundSelf = TRUE;
                break;
            }
        if (!foundSelf)
            break;
        for (BOOL ok = Process32FirstW(snap, &parent); ok; ok = Process32NextW(snap, &parent))
            if (parent.th32ProcessID == self.th32ParentProcessID) {
                foundParent = TRUE;
                break;
            }
        if (!foundParent || _wcsicmp(parent.szExeFile, self.szExeFile) != 0)
            break;
        pid = parent.th32ProcessID;
    }
    CloseHandle(snap);
    return pid;
}

int wasapi_rate(const wasapi *w)
{
    return w->rate;
}

static float sample(const wasapi *w, const BYTE *p)
{
    if (w->isFloat)
        return *(const float *)p;
    switch (w->bits) {
    case 16: return *(const short *)p / 32768.0f;
    case 24: return (int)((unsigned)p[0] << 8 | (unsigned)p[1] << 16 | (unsigned)p[2] << 24) / 2147483648.0f;
    case 32: return *(const int *)p / 2147483648.0f;
    }
    return 0;
}

int wasapi_read(wasapi *w, float *out, int max)
{
    int n = 0;
    while (n < max) {
        UINT32 packet = 0;
        if (FAILED(IAudioCaptureClient_GetNextPacketSize(w->capture, &packet)))
            return -1;
        if (packet == 0)
            break;
        BYTE *data = NULL;
        UINT32 frames = 0;
        DWORD flags = 0;
        if (FAILED(IAudioCaptureClient_GetBuffer(w->capture, &data, &frames, &flags, NULL, NULL)))
            return -1;
        for (UINT32 i = 0; i < frames && n < max; i++) {
            float s = 0;
            if (!(flags & AUDCLNT_BUFFERFLAGS_SILENT)) {
                const BYTE *frame = data + (size_t)i * w->block;
                for (int c = 0; c < w->channels; c++)
                    s += sample(w, frame + c * (w->bits / 8));
                s /= (float)w->channels;
            }
            out[n++] = s;
        }
        IAudioCaptureClient_ReleaseBuffer(w->capture, frames);
    }
    return n;
}

void wasapi_close(wasapi *w)
{
    if (!w)
        return;
    IAudioClient_Stop(w->client);
    IAudioCaptureClient_Release(w->capture);
    IAudioClient_Release(w->client);
    free(w);
}
// Активные сеансы записи всех микрофонов: процессы, которые сейчас берут звук.
static int session_pids(IMMDevice *dev, unsigned int *pids, int n, int max)
{
    IAudioSessionManager2 *mgr = NULL;
    IAudioSessionEnumerator *list = NULL;
    int count = 0;
    if (FAILED(IMMDevice_Activate(dev, &IidSessions, CLSCTX_ALL, NULL, (void **)&mgr)))
        return n;
    if (SUCCEEDED(IAudioSessionManager2_GetSessionEnumerator(mgr, &list)) && SUCCEEDED(IAudioSessionEnumerator_GetCount(list, &count))) {
        for (int i = 0; i < count && n < max; i++) {
            IAudioSessionControl *c = NULL;
            IAudioSessionControl2 *c2 = NULL;
            AudioSessionState state = AudioSessionStateInactive;
            DWORD pid = 0;
            if (FAILED(IAudioSessionEnumerator_GetSession(list, i, &c)))
                continue;
            if (SUCCEEDED(IAudioSessionControl_QueryInterface(c, &IidSession2, (void **)&c2))) {
                if (SUCCEEDED(IAudioSessionControl2_GetState(c2, &state)) && state == AudioSessionStateActive
                    && SUCCEEDED(IAudioSessionControl2_GetProcessId(c2, &pid)) && pid != 0)
                    pids[n++] = (unsigned int)pid;
                IAudioSessionControl2_Release(c2);
            }
            IAudioSessionControl_Release(c);
        }
    }
    if (list)
        IAudioSessionEnumerator_Release(list);
    IAudioSessionManager2_Release(mgr);
    return n;
}

int wasapi_mic_users(unsigned int *pids, int max)
{
    // Поток может быть уже в другом режиме COM: тогда работаем в нём и не закрываем чужое.
    HRESULT init = CoInitializeEx(NULL, COINIT_MULTITHREADED);
    IMMDeviceEnumerator *en = NULL;
    IMMDeviceCollection *devs = NULL;
    UINT count = 0;
    int n = 0;
    if (SUCCEEDED(CoCreateInstance(&ClsidEnumerator, NULL, CLSCTX_ALL, &IidEnumerator, (void **)&en))
        && SUCCEEDED(IMMDeviceEnumerator_EnumAudioEndpoints(en, eCapture, DEVICE_STATE_ACTIVE, &devs))
        && SUCCEEDED(IMMDeviceCollection_GetCount(devs, &count))) {
        for (UINT i = 0; i < count && n < max; i++) {
            IMMDevice *dev = NULL;
            if (FAILED(IMMDeviceCollection_Item(devs, i, &dev)))
                continue;
            n = session_pids(dev, pids, n, max);
            IMMDevice_Release(dev);
        }
    }
    if (devs)
        IMMDeviceCollection_Release(devs);
    if (en)
        IMMDeviceEnumerator_Release(en);
    if (SUCCEEDED(init))
        CoUninitialize();
    return n;
}

int wasapi_process(unsigned int pid, wchar_t *path, int pathMax, wchar_t *name, int nameMax)
{
    HANDLE p = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
    DWORD len = (DWORD)pathMax;
    if (!p)
        return 0;
    BOOL ok = QueryFullProcessImageNameW(p, 0, path, &len);
    CloseHandle(p);
    if (!ok)
        return 0;
    name[0] = 0;
    // Название из описания файла: "Telegram Desktop", "Google Chrome", "Zoom Workplace".
    DWORD handle = 0, size = GetFileVersionInfoSizeW(path, &handle);
    void *info = size ? malloc(size) : NULL;
    if (info && GetFileVersionInfoW(path, 0, size, info)) {
        struct { WORD lang, page; } *tr = NULL;
        UINT trLen = 0;
        if (VerQueryValueW(info, L"\\VarFileInfo\\Translation", (void **)&tr, &trLen) && trLen >= sizeof *tr) {
            wchar_t key[64];
            wchar_t *value = NULL;
            UINT valueLen = 0;
            swprintf(key, 64, L"\\StringFileInfo\\%04x%04x\\FileDescription", tr->lang, tr->page);
            if (VerQueryValueW(info, key, (void **)&value, &valueLen) && valueLen > 1) {
                wcsncpy(name, value, (size_t)nameMax - 1);
                name[nameMax - 1] = 0;
            }
        }
    }
    free(info);
    return 1;
}
#endif
