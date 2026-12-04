// SPDX-License-Identifier: GPL-2.0-or-later
// Runs x86-64 kernels through FEXCore from the iTuxJIT pool and compares
// results and speed with the same source compiled natively.
#include "FEXHost.h"

#include <FEXCore/Config/Config.h>
#include <FEXCore/Core/Context.h>
#include <FEXCore/Core/CoreState.h>
#include <FEXCore/Core/HostFeatures.h>
#include <FEXCore/Core/SignalDelegator.h>
#include <FEXCore/Debug/InternalThreadState.h>
#include <FEXCore/HLE/SyscallHandler.h>
#include <FEXCore/Utils/LogManager.h>
#include <FEXCore/fextl/memory.h>

#include <cstdarg>
#include <cstdio>
#include <cstring>
#include <elf.h>
#include <iTuxJIT.h>
#include <atomic>
#include <thread>
#include <vector>

struct Syscalls final : FEXCore::HLE::SyscallHandler {
  void HandleSyscall(FEXCore::Core::CpuStateFrame*) override { fprintf(stderr, "unexpected guest syscall\n"); abort(); }
  FEXCore::HLE::ExecutableRangeInfo QueryGuestExecutableRange(FEXCore::Core::InternalThreadState*, uint64_t) override { return {0, UINT64_MAX, true}; }
  std::optional<FEXCore::ExecutableFileSectionInfo> LookupExecutableFileSection(FEXCore::Core::InternalThreadState*, uint64_t) override { return std::nullopt; }
};
struct Signals final : FEXCore::SignalDelegator {};

// Output goes to stdout, and to the app's text view when there is one.
static void (*Sink)(const char*);
__attribute__((format(printf, 1, 2))) static void Print(const char* Fmt, ...) {
  char Line[512];
  va_list Args;
  va_start(Args, Fmt);
  vsnprintf(Line, sizeof(Line), Fmt, Args);
  va_end(Args);
  fputs(Line, stdout);
  fflush(stdout);
  if (Sink) Sink(Line);
}

static double Now() { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) * 1e-9; }

using Fn = uint64_t (*)(long);
extern "C" { uint64_t k_int(long), k_branch(long), k_ptrchase(long), k_double(long), k_mat4(long), k_vecint(long), k_loadstore(long), k_callind(long), k_fib(long), k_unaligned(long), k_deep(long), k_divsd(long), k_atomic(long), k_bigblock(long); }
static const struct { const char* Name; Fn Native; long N; } Kernels[] = {
  {"k_int", k_int, 100000000}, {"k_branch", k_branch, 100000000}, {"k_ptrchase", k_ptrchase, 50000000}, {"k_double", k_double, 50000000},
  {"k_mat4", k_mat4, 50000000}, {"k_vecint", k_vecint, 100000000}, {"k_loadstore", k_loadstore, 50000000}, {"k_callind", k_callind, 50000000}, {"k_fib", k_fib, 38}, {"k_unaligned", k_unaligned, 20000000}, {"k_deep", k_deep, 90000}, {"k_divsd", k_divsd, 20000000}, {"k_atomic", k_atomic, 20000000}, {"k_bigblock", k_bigblock, 100000}};

// Needs a thread with a large stack (k_deep).
extern "C" int itux_fex_test(const char* Elf, const char* Tso, void (*Out)(const char*)) {
  Sink = Out;
  LogMan::Throw::InstallHandler([](const char* M) { Print("ASSERT %s\n", M); });
  LogMan::Msg::InstallHandler([](LogMan::DebugLevels, const char* M) { Print("FEX: %s\n", M); });
  auto St = itux_jit_init(256u << 20);
  if (St == ITUX_JIT_ALREADY) St = ITUX_JIT_OK;
  Print("jit: %s\n", itux_jit_status_text(St));
  if (St != ITUX_JIT_OK) return 1;

  // Load a static-PIE ELF.
  FILE* Fp = fopen(Elf, "rb");
  if (!Fp) { Print("can't open %s\n", Elf); return 1; }
  std::vector<uint8_t> File;
  for (int C; (C = fgetc(Fp)) != EOF;) File.push_back(uint8_t(C));
  fclose(Fp);
  auto* Eh = reinterpret_cast<Elf64_Ehdr*>(File.data());
  auto* Ph = reinterpret_cast<Elf64_Phdr*>(File.data() + Eh->e_phoff);
  const size_t Span = 16 << 20;
  auto* Image = static_cast<uint8_t*>(mmap(nullptr, Span, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0));
  for (int i = 0; i < Eh->e_phnum; ++i)
    if (Ph[i].p_type == PT_LOAD) memcpy(Image + Ph[i].p_vaddr, File.data() + Ph[i].p_offset, Ph[i].p_filesz);
  auto* Sh = reinterpret_cast<Elf64_Shdr*>(File.data() + Eh->e_shoff);
  for (int i = 0; i < Eh->e_shnum; ++i) {
    if (Sh[i].sh_type != SHT_RELA) continue;
    auto* R = reinterpret_cast<Elf64_Rela*>(File.data() + Sh[i].sh_offset);
    for (size_t k = 0; k < Sh[i].sh_size / sizeof(*R); ++k) {
      if (uint32_t(R[k].r_info) != R_X86_64_RELATIVE) { Print("unsupported relocation\n"); return 1; }
      *reinterpret_cast<uint64_t*>(Image + R[k].r_offset) = uint64_t(Image) + R[k].r_addend;
    }
  }
  auto Symbol = [&](const char* Name) -> uint64_t {
    for (int i = 0; i < Eh->e_shnum; ++i) {
      if (Sh[i].sh_type != SHT_SYMTAB && Sh[i].sh_type != SHT_DYNSYM) continue;
      auto* Sym = reinterpret_cast<Elf64_Sym*>(File.data() + Sh[i].sh_offset);
      auto* Str = reinterpret_cast<char*>(File.data() + Sh[Sh[i].sh_link].sh_offset);
      for (size_t k = 0; k < Sh[i].sh_size / sizeof(Elf64_Sym); ++k)
        if (!strcmp(Str + Sym[k].st_name, Name)) return uint64_t(Image) + Sym[k].st_value;
    }
    return 0;
  };
  const uint64_t Hlt = uint64_t(Image) + Span - 4096;
  *reinterpret_cast<uint8_t*>(Hlt) = 0xf4;
  auto* Stack = static_cast<uint8_t*>(mmap(nullptr, 8 << 20, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0));

  FEXCore::Config::Initialize();
  FEXCore::Config::Load();
  FEXCore::Config::Set(FEXCore::Config::CONFIG_IS64BIT_MODE, "1");
  FEXCore::Config::Set(FEXCore::Config::CONFIG_TSOENABLED, Tso);
  auto Features = iTux::FEXHost::DetectFeatures();
  auto CTX = FEXCore::Context::Context::CreateNewContext(Features);
  iTux::FEXHost::InstallFaultHandler();
  Signals Sig;
  Syscalls Sys;
  CTX->SetSignalDelegator(&Sig);
  CTX->SetSyscallHandler(&Sys);
  CTX->EnableExitOnHLT();
  if (!CTX->InitCore()) { Print("InitCore failed\n"); return 1; }
  auto* Thread = iTux::FEXHost::CreateThread(CTX.get());
  auto& S = Thread->CurrentFrame->State;

  int Bad = 0;
  Print("%-12s %10s %10s %7s  %s\n", "kernel", "native ms", "fex ms", "ratio", "result");
  for (auto& K : Kernels) {
    const uint64_t Addr = Symbol(K.Name);
    if (!Addr) { Print("%-12s missing\n", K.Name); ++Bad; continue; }
    uint64_t NativeR = 0, FexR = 0;
    double NativeT = 1e9, FexT = 1e9;
    for (int Rep = 0; Rep < 3; ++Rep) {
      double T = Now();
      NativeR = K.Native(K.N);
      NativeT = std::min(NativeT, Now() - T);
    }
    for (int Rep = 0; Rep < 3; ++Rep) {
      // k_loadstore keeps state between runs on both sides, so order matches.
      uint64_t Sp = (uint64_t(Stack) + (8 << 20) - 4096) & ~15ull;
      Sp -= 8;
      *reinterpret_cast<uint64_t*>(Sp) = Hlt;
      S.gregs[FEXCore::X86State::REG_RSP] = Sp;
      S.gregs[FEXCore::X86State::REG_RDI] = uint64_t(K.N);
      S.rip = Addr;
      double T = Now();
      CTX->ExecuteThread(Thread);
      FexT = std::min(FexT, Now() - T);
      FexR = S.gregs[FEXCore::X86State::REG_RAX];
    }
    const bool Ok = NativeR == FexR;
    Bad += !Ok;
    Print("%-12s %10.1f %10.1f %6.2fx  %s\n", K.Name, NativeT * 1e3, FexT * 1e3, FexT / NativeT, Ok ? "match" : "MISMATCH");
  }
  if (Bad) Print("FAILED (%d)\n", Bad); else Print("all results match\n");
  // Same code on several threads at once, compiling into the shared buffer.
  {
    std::atomic<int> Wrong {};
    std::vector<std::thread> Threads;
    for (int t = 0; t < 4; ++t) {
      Threads.emplace_back([&, t] {
        auto* Th = iTux::FEXHost::CreateThread(CTX.get());
        auto& TS = Th->CurrentFrame->State;
        auto* St = static_cast<uint8_t*>(mmap(nullptr, 8 << 20, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0));
        struct { const char* Name; Fn Native; long N; } Set[] = {{"k_fib", k_fib, 27}, {"k_branch", k_branch, 300000}, {"k_mat4", k_mat4, 300000}, {"k_callind", k_callind, 300000}};
        for (int r = 0; r < 200; ++r) {
          auto& K = Set[(r + t) & 3];
          const uint64_t Sp = uint64_t(St) + (8 << 20) - 4096 - 8;
          *reinterpret_cast<uint64_t*>(Sp) = Hlt;
          TS.gregs[FEXCore::X86State::REG_RSP] = Sp;
          TS.gregs[FEXCore::X86State::REG_RDI] = uint64_t(K.N + r);
          if (K.Native == k_fib) TS.gregs[FEXCore::X86State::REG_RDI] = 20;
          const long N = long(TS.gregs[FEXCore::X86State::REG_RDI]);
          TS.rip = Symbol(K.Name);
          CTX->ExecuteThread(Th);
          if (TS.gregs[FEXCore::X86State::REG_RAX] != K.Native(N)) ++Wrong;
          if (r % 40 == 39) iTux::FEXHost::InvalidateGuestCode(CTX.get(), uint64_t(Image), Span);
        }
        iTux::FEXHost::DestroyThread(CTX.get(), Th);
      });
    }
    for (auto& T : Threads) T.join();
    Print("4 threads, 800 runs with invalidation: %s (%d wrong)\n", Wrong ? "FAILED" : "ok", Wrong.load());
    Bad += Wrong != 0;
  }
  const auto Faults = iTux::FEXHost::GetFaultCounts();
  Print("faults handled: call-ret %llu, jit guard %llu, unaligned %llu\n", Faults.CallRet, Faults.JITGuard, Faults.Unaligned);
  iTux::FEXHost::DestroyThread(CTX.get(), Thread);
  return Bad != 0;
}

#ifndef ITUX_APP
int main(int argc, char** argv) {
  if (argc < 2) { fprintf(stderr, "usage: fexrun kernels.elf [tso 0|1]\n"); return 2; }
  return itux_fex_test(argv[1], argc > 2 ? argv[2] : "1", nullptr);
}
#endif
