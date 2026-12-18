#pragma once

#ifdef _WIN32
#include <wchar.h>

// Захват звука WASAPI в общем режиме: микрофон или петля (то, что звучит в системе), моно float.
typedef struct wasapi wasapi;

// COM на потоке захвата: вызвать до wasapi_open и wasapi_done после wasapi_close на том же потоке.
int wasapi_init(void);
void wasapi_done(void);

// loopback = 1 - звук системы с устройства вывода по умолчанию, 0 - микрофон по умолчанию.
// NULL при ошибке, в err - HRESULT.
wasapi *wasapi_open(int loopback, long *err);
// Звук одной программы и её дочерних процессов (Windows 10 2004+ и 11), стерео 48 кГц. NULL - система не умеет.
wasapi *wasapi_open_process(unsigned int pid, long *err);
// Главный процесс той же программы: родитель с тем же exe, пока он есть.
unsigned int wasapi_process_root(unsigned int pid);
int wasapi_rate(const wasapi *w);
// Всё, что накопилось, сведённое в моно; больше max кадров не возвращает. -1 - устройство пропало.
int wasapi_read(wasapi *w, float *out, int max);
void wasapi_close(wasapi *w);

// Кто сейчас пишет с микрофонов: номера процессов с активным сеансом записи, не больше max.
int wasapi_mic_users(unsigned int *pids, int max);
// Путь к программе процесса и её название из описания файла (пусто, если описания нет). 0 - процесса нет.
int wasapi_process(unsigned int pid, wchar_t *path, int pathMax, wchar_t *name, int nameMax);
#endif
