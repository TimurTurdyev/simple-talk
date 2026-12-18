#ifndef ST_DNSSD_H
#define ST_DNSSD_H
#include <stdint.h>
#include <wchar.h>

// Объявление службы в локальной сети (DNS-SD поверх mDNS) средствами Windows 10 1809+.
// NULL - не получилось; на других системах всегда NULL.
void *st_dnssd_register(const wchar_t *service, const wchar_t *host, uint16_t port,
                        const wchar_t **keys, const wchar_t **values, uint32_t count);
void st_dnssd_unregister(void *handle);

#endif
