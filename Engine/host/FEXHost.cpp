// SPDX-License-Identifier: GPL-2.0-or-later
#include "FEXHost.h"

#include <FEXCore/Core/CoreState.h>
#include <FEXCore/Utils/ArchHelpers/Arm64.h>
#include <FEXCore/Utils/LongJump.h>
#include <FEXCore/Utils/TypeDefines.h>

#include <atomic>
#include <cstdio>
#include <mutex>
#include <signal.h>
#include <sys/mman.h>
#include <sys/sysctl.h>
#include <sys/ucontext.h>
#include <vector>

namespace iTux::FEXHost {
namespace {
  constexpr size_t Guard = FEXCore::Utils::FEX_GUARD_SIZE;
  constexpr size_t CallRetSize = FEXCore::Core::InternalThreadState::CALLRET_STACK_SIZE;
  using CPU = FEXCore::Core::CPUState;

  // constinit + no destructor: plain TLS, safe to read from a signal handler
  // once this thread has touched it.
  constinit thread_local FEXCore::Core::InternalThreadState* Current = nullptr;
  std::atomic<uint64_t> CallRetFaults, JITGuardFaults, UnalignedFaults;
  std::mutex ThreadsLock;
  std::vector<FEXCore::Core::InternalThreadState*> Threads;
  struct sigaction OldSegv, OldBus;
  std::atomic<bool> Installed {};

  // Guest descriptor table; identical for all threads.
  CPU::gdt_segment* Gdt() {
    static CPU::gdt_segment Table[32] {};
    auto* Cs = &Table[CPU::DEFAULT_USER_CS];
    CPU::SetGDTBase(Cs, 0);
    CPU::SetGDTLimit(Cs, 0xFFFFF);
    Cs->L = 1; // 64-bit code
    Cs->D = 0;
    Cs->P = 1;
    return Table;
  }

  bool Feat(const char* Name) {
    char Key[64];
    snprintf(Key, sizeof(Key), "hw.optional.arm.%s", Name);
    int Value = 0;
    size_t Size = sizeof(Value);
    return sysctlbyname(Key, &Value, &Size, nullptr, 0) == 0 && Value;
  }

  void OnFault(int Signal, siginfo_t* Info, void* UContext) {
    auto* Thread = Current;
    auto& Ctx = *static_cast<ucontext_t*>(UContext)->uc_mcontext;
    // x0-x28, fp, lr, sp, pc are contiguous, as FEX expects.
    auto* GPRs = reinterpret_cast<uint64_t*>(&Ctx.__ss.__x[0]);
    const auto Addr = reinterpret_cast<uintptr_t>(Info->si_addr);

    if (Thread) {
      // Emitted code ran past its temporary buffer: FEX retries with a larger one.
      if (Thread->JITGuardPage && Addr >= Thread->JITGuardPage && Addr < Thread->JITGuardPage + Guard) {
        ++JITGuardFaults;
        FEXCore::UncheckedLongJump::ManuallyLoadJumpBuf(Thread->RestartJump, Thread->JITGuardOverflowArgument, GPRs,
                                                        reinterpret_cast<__uint128_t*>(&Ctx.__ns.__v[0]), &Ctx.__ss.__pc);
        return;
      }
      // The call-return prediction stack (x25) over- or underflowed: restart it.
      const auto Base = reinterpret_cast<uintptr_t>(Thread->CallRetStackBase);
      if (Base && Addr >= Base - Guard && Addr < Base + CallRetSize + Guard) {
        ++CallRetFaults;
        GPRs[25] = Base + CallRetSize / 4;
        return;
      }
      if (Signal == SIGBUS && Thread->CTX->IsAddressInCodeBuffer(Thread, Ctx.__ss.__pc)) {
        if (auto Offset = FEXCore::ArchHelpers::Arm64::HandleUnalignedAccess(
              Thread, FEXCore::ArchHelpers::Arm64::UnalignedHandlerType::HalfBarrier, Ctx.__ss.__pc, GPRs)) {
          ++UnalignedFaults;
          Ctx.__ss.__pc += *Offset;
          return;
        }
      }
    }

    const auto& Old = Signal == SIGSEGV ? OldSegv : OldBus;
    if (Old.sa_flags & SA_SIGINFO) {
      Old.sa_sigaction(Signal, Info, UContext);
    } else if (Old.sa_handler != SIG_DFL && Old.sa_handler != SIG_IGN) {
      Old.sa_handler(Signal);
    } else {
      signal(Signal, SIG_DFL); // re-executes the fault and crashes normally
    }
  }
} // namespace

FEXCore::HostFeatures DetectFeatures() {
  FEXCore::HostFeatures F {};
  F.DCacheLineLog2 = 4; // 64 bytes
  F.SupportsCacheMaintenanceOps = 1;
  F.SupportsAES = Feat("FEAT_AES");
  F.SupportsCRC = Feat("FEAT_CRC32") || Feat("armv8_crc32");
  F.SupportsCLZERO = 1;
  F.SupportsAtomics = Feat("FEAT_LSE");
  F.SupportsRCPC = Feat("FEAT_LRCPC");
  F.SupportsTSOImm9 = Feat("FEAT_LRCPC2");
  F.SupportsSHA = Feat("FEAT_SHA1") && Feat("FEAT_SHA256");
  F.SupportsPMULL_128Bit = Feat("FEAT_PMULL");
  F.SupportsFCMA = Feat("FEAT_FCMA");
  F.SupportsFlagM = Feat("FEAT_FlagM");
  F.SupportsFlagM2 = Feat("FEAT_FlagM2");
  F.SupportsRPRES = Feat("FEAT_RPRES");
  F.SupportsFRINTTS = Feat("FEAT_FRINTTS");
  F.SupportsWFXT = Feat("FEAT_WFxT");
  F.SupportsI8MM = Feat("FEAT_I8MM");
  F.SupportsDotProd = Feat("FEAT_DotProd");
  F.SupportsBF16 = Feat("FEAT_BF16");
  F.SupportsAFP = Feat("FEAT_AFP");
  F.Supports3DNow = F.SupportsSSE4a = 1;
  F.SupportsAES256 = F.SupportsAES;
  F.ProcessFeatures.HostType = FEXCore::HostFeatures::HostTypeEnum::Linux;
  F.ProcessFeatures.Is64BitMode = 1;
  F.ProcessFeatures.SupportsAVX = 1;
  return F;
}

void InstallFaultHandler() {
  if (Installed.exchange(true)) {
    return;
  }
  struct sigaction Action {};
  Action.sa_sigaction = OnFault;
  Action.sa_flags = SA_SIGINFO | SA_ONSTACK;
  sigaction(SIGSEGV, &Action, &OldSegv);
  sigaction(SIGBUS, &Action, &OldBus);
}

FEXCore::Core::InternalThreadState* CreateThread(FEXCore::Context::Context* CTX) {
  const size_t Total = CallRetSize + 2 * Guard;
  void* Alloc = ::mmap(nullptr, Total, PROT_NONE, MAP_PRIVATE | MAP_ANON, -1, 0);
  if (Alloc == MAP_FAILED) {
    return nullptr;
  }
  auto* Base = static_cast<uint8_t*>(Alloc) + Guard;
  if (::mprotect(Base, CallRetSize, PROT_READ | PROT_WRITE) != 0) {
    ::munmap(Alloc, Total);
    return nullptr;
  }
  auto* Thread = CTX->CreateThread();
  Thread->CallRetStackBase = Base;
  auto& State = Thread->CurrentFrame->State;
  State.callret_sp = reinterpret_cast<uint64_t>(Base) + CallRetSize / 4;
  State.segment_arrays[0] = State.segment_arrays[1] = Gdt();
  State.cs_idx = CPU::DEFAULT_USER_CS << 3;
  State.cs_cached = 0;
  Current = Thread;
  std::lock_guard Lock {ThreadsLock};
  Threads.push_back(Thread);
  return Thread;
}

void DestroyThread(FEXCore::Context::Context* CTX, FEXCore::Core::InternalThreadState* Thread) {
  if (Current == Thread) {
    Current = nullptr;
  }
  {
    std::lock_guard Lock {ThreadsLock};
    std::erase(Threads, Thread);
  }
  auto* Base = static_cast<uint8_t*>(Thread->CallRetStackBase);
  CTX->DestroyThread(Thread);
  ::munmap(Base - Guard, CallRetSize + 2 * Guard);
}

void InvalidateGuestCode(FEXCore::Context::Context* CTX, uint64_t Start, uint64_t Length) {
  std::lock_guard Lock {ThreadsLock};
  std::unique_lock Code {CTX->GetCodeInvalidationMutex()};
  CTX->InvalidateCodeBuffersCodeRange(Start, Length);
  for (auto* Thread : Threads) {
    CTX->InvalidateThreadCachedCodeRange(Thread, Start, Length);
  }
}

FaultCounts GetFaultCounts() {
  return {CallRetFaults, JITGuardFaults, UnalignedFaults};
}
} // namespace iTux::FEXHost
