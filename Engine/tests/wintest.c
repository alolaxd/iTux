/* SPDX-License-Identifier: GPL-2.0-or-later */
/* x86-64 Windows test program: TEB, threads, sync, TLS, memory, SEH, files. */
#include <stdio.h>
#include <string.h>
#include <windows.h>

static int failed;
static void check(const char *name, int ok) {
  printf("win %-12s %s\n", name, ok ? "ok" : "FAIL");
  fflush(stdout);
  if (!ok) failed++;
}

static __thread int tls_value = 41;
static volatile LONG counter, tls_bad;
static CRITICAL_SECTION cs;
static int guarded;

static DWORD WINAPI worker(void *arg) {
  for (int i = 0; i < 20000; i++) {
    InterlockedIncrement(&counter);
    EnterCriticalSection(&cs);
    guarded++;
    LeaveCriticalSection(&cs);
  }
  tls_value += (int)(INT_PTR)arg;
  if (tls_value != 41 + (int)(INT_PTR)arg) InterlockedIncrement(&tls_bad);
  return GetCurrentThreadId() == ((DWORD *)NtCurrentTeb())[0x48 / 4] ? 7 : 8;
}

static LONG WINAPI handler(EXCEPTION_POINTERS *p) {
  if (p->ExceptionRecord->ExceptionCode != EXCEPTION_ACCESS_VIOLATION) return EXCEPTION_CONTINUE_SEARCH;
  DWORD old;
  VirtualProtect((void *)(p->ExceptionRecord->ExceptionInformation[1] & ~0xfffULL), 0x1000, PAGE_READWRITE, &old);
  return EXCEPTION_CONTINUE_EXECUTION;
}

int main(void) {
  HANDLE th[4];
  DWORD code, got;
  char buf[64] = {0}, path[MAX_PATH];

  printf("win hello from x86-64 Windows code\n");
  InitializeCriticalSection(&cs);
  for (int i = 0; i < 4; i++) th[i] = CreateThread(NULL, 0, worker, (void *)(INT_PTR)(i + 1), 0, NULL);
  check("wait", WaitForMultipleObjects(4, th, TRUE, 30000) == WAIT_OBJECT_0);
  int codes = 1;
  for (int i = 0; i < 4; i++) codes &= GetExitCodeThread(th[i], &code) && code == 7;
  check("threads", codes && counter == 80000 && guarded == 80000);
  check("tls", !tls_bad && tls_value == 41);

  HANDLE ev = CreateEventA(NULL, FALSE, FALSE, "itux-event");
  SetEvent(ev);
  check("event", WaitForSingleObject(ev, 1000) == WAIT_OBJECT_0 && WaitForSingleObject(ev, 10) == WAIT_TIMEOUT);

  SYSTEM_INFO si;
  GetSystemInfo(&si);
  check("page4k", si.dwPageSize == 4096);
  char *p = VirtualAlloc(NULL, 0x10000, MEM_RESERVE | MEM_COMMIT, PAGE_READWRITE);
  memset(p, 1, 0x10000);
  check("subpage", VirtualProtect(p + 0x3000, 0x1000, PAGE_READONLY, &code) && (p[0x2fff] = 2) && p[0x3000] == 1);
  MEMORY_BASIC_INFORMATION mbi;
  VirtualQuery(p + 0x3000, &mbi, sizeof(mbi));
  check("query4k", mbi.RegionSize == 0x1000 && mbi.Protect == PAGE_READONLY);

  void *veh = AddVectoredExceptionHandler(1, handler);
  char *q = VirtualAlloc(NULL, 0x10000, MEM_RESERVE | MEM_COMMIT, PAGE_READONLY);
  *(volatile char *)q = 5;
  check("fault", *(volatile char *)q == 5);
  RemoveVectoredExceptionHandler(veh);

  /* Code written at run time, then rewritten in place. */
  static const unsigned char mov1[] = {0xb8, 1, 0, 0, 0, 0xc3};
  unsigned char *x = VirtualAlloc(NULL, 0x1000, MEM_RESERVE | MEM_COMMIT, PAGE_EXECUTE_READWRITE);
  memcpy(x, mov1, 6);
  int smc = 1;
  for (int i = 1; i <= 50; i++) {
    x[1] = (unsigned char)i;
    FlushInstructionCache(GetCurrentProcess(), x, 6);
    if (((int (*)(void))x)() != i) smc = 0;
  }
  check("smc-flush", smc);
  smc = 1;
  for (int i = 1; i <= 50; i++) {
    x[1] = (unsigned char)i;
    if (((int (*)(void))x)() != i) smc = 0;
  }
  check("smc-noflush", smc);

  GetTempPathA(sizeof(path), path);
  strcat(path, "itux.txt");
  HANDLE f = CreateFileA(path, GENERIC_READ | GENERIC_WRITE, 0, NULL, CREATE_ALWAYS, 0, NULL);
  WriteFile(f, "penguin", 7, &got, NULL);
  SetFilePointer(f, 0, NULL, FILE_BEGIN);
  ReadFile(f, buf, 63, &got, NULL);
  CloseHandle(f);
  check("file", got == 7 && !strcmp(buf, "penguin") && DeleteFileA(path));

  LARGE_INTEGER a, b, hz;
  QueryPerformanceFrequency(&hz);
  QueryPerformanceCounter(&a);
  Sleep(20);
  QueryPerformanceCounter(&b);
  check("timer", (b.QuadPart - a.QuadPart) * 1000 / hz.QuadPart >= 19);

  printf("win %s\n", failed ? "FAILED" : "PASS");
  return failed ? 1 : 42;
}
