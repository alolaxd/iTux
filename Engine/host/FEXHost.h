// SPDX-License-Identifier: GPL-2.0-or-later
// What FEXCore needs from its host process on Apple platforms.
#pragma once
#include <FEXCore/Core/Context.h>
#include <FEXCore/Core/HostFeatures.h>
#include <FEXCore/Debug/InternalThreadState.h>

namespace iTux::FEXHost {
// CPU features of this device.
FEXCore::HostFeatures DetectFeatures();

// Handles the faults translated code relies on. Once per process.
void InstallFaultHandler();

// A thread ready to run 64-bit guest code. The thread that calls it owns it.
FEXCore::Core::InternalThreadState* CreateThread(FEXCore::Context::Context* CTX);
void DestroyThread(FEXCore::Context::Context* CTX, FEXCore::Core::InternalThreadState* Thread);

// Guest code in [Start, Start + Length) changed: drops every translation of it.
// Call from any thread that isn't inside FEX compilation.
void InvalidateGuestCode(FEXCore::Context::Context* CTX, uint64_t Start, uint64_t Length);

struct FaultCounts {
  uint64_t CallRet, JITGuard, Unaligned;
};
FaultCounts GetFaultCounts();
} // namespace iTux::FEXHost
