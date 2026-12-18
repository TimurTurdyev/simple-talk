#include "dnssd.h"

#ifdef _WIN32
#include <windows.h>
#include <windns.h>
#include <stdlib.h>

typedef struct {
    DNS_SERVICE_REGISTER_REQUEST request;
    DNS_SERVICE_CANCEL cancel;
} Registration;

// Система возвращает свою копию описания службы: её надо освободить.
static VOID WINAPI registered(DWORD status, PVOID context, PDNS_SERVICE_INSTANCE instance) {
    (void)status;
    (void)context;
    if (instance) DnsServiceFreeInstance(instance);
}

void *st_dnssd_register(const wchar_t *service, const wchar_t *host, uint16_t port,
                        const wchar_t **keys, const wchar_t **values, uint32_t count) {
    PDNS_SERVICE_INSTANCE instance = DnsServiceConstructInstance(service, host, NULL, NULL, port, 0, 0, count,
                                                                 (PCWSTR *)keys, (PCWSTR *)values);
    if (!instance) return NULL;
    Registration *r = calloc(1, sizeof(Registration));
    if (!r) {
        DnsServiceFreeInstance(instance);
        return NULL;
    }
    r->request.Version = DNS_QUERY_REQUEST_VERSION1;
    r->request.InterfaceIndex = 0;
    r->request.pServiceInstance = instance;
    r->request.pRegisterCompletionCallback = registered;
    r->request.pQueryContext = NULL;
    r->request.hCredentials = NULL;
    r->request.unicastEnabled = FALSE;
    if (DnsServiceRegister(&r->request, &r->cancel) != DNS_REQUEST_PENDING) {
        DnsServiceFreeInstance(instance);
        free(r);
        return NULL;
    }
    return r;
}

// Снятие объявления асинхронное и бывает раз за запуск: описание и запрос не освобождаем.
void st_dnssd_unregister(void *handle) {
    Registration *r = handle;
    if (r) DnsServiceDeRegister(&r->request, NULL);
}

#else

void *st_dnssd_register(const wchar_t *service, const wchar_t *host, uint16_t port,
                        const wchar_t **keys, const wchar_t **values, uint32_t count) {
    (void)service; (void)host; (void)port; (void)keys; (void)values; (void)count;
    return 0;
}

void st_dnssd_unregister(void *handle) { (void)handle; }

#endif
