// SPDX-License-Identifier: GPL-2.0-or-later
// iTux: Darwin versions of the few FEXCore utilities that are Linux-only.
#include <FEXCore/Utils/Allocator.h>
#include <FEXCore/Utils/AllocatorHooks.h>
#include <FEXCore/Utils/FileUtils.h>
#include <FEXCore/fextl/memory_resource.h>

#include <TargetConditionals.h>
#include <dirent.h>
#include <filesystem>
#include <libkern/OSCacheControl.h>
#include <string>

namespace fextl::pmr {
static fextl::pmr::default_resource FEXDefaultResource;
std::pmr::memory_resource* get_default_resource() {
  return &FEXDefaultResource;
}
} // namespace fextl::pmr

namespace FEXCore::Allocator {
MMAP_Hook mmap {::mmap};
MUNMAP_Hook munmap {::munmap};

void VirtualName(const char*, void*, size_t) {}
size_t GetHostVABits() {
  return 47;
}
fextl::vector<MemoryRegion> StealMemoryRegion(uintptr_t, uintptr_t) {
  return {};
}
void ReclaimMemoryRegion(const fextl::vector<MemoryRegion>&) {}
fextl::vector<MemoryRegion> Setup48BitAllocatorIfExists(size_t) {
  return {};
}
void RegisterTLSData(FEXCore::Core::InternalThreadState*) {}
void UninstallTLSData(FEXCore::Core::InternalThreadState*) {}
bool TryGrowMainThreadStack(uintptr_t) {
  return false;
}
void LockBeforeFork(FEXCore::Core::InternalThreadState*) {}
void UnlockAfterFork(FEXCore::Core::InternalThreadState*, bool) {}
} // namespace FEXCore::Allocator

namespace FEXCore::FileUtils {
bool RecursiveRemoveDirectory(const fextl::string& Directory) {
  std::error_code Error;
  std::filesystem::remove_all(Directory.c_str(), Error);
  return !Error;
}

void WalkDirectory(std::string_view Directory, fextl::move_only_function<void(std::string_view, bool, const void*)> Callback,
                   const void* user_data) {
  DIR* Dir = opendir(std::string(Directory).c_str());
  if (!Dir) {
    return;
  }
  while (const dirent* Entry = readdir(Dir)) {
    const std::string_view Name {Entry->d_name};
    if (Name != "." && Name != "..") {
      Callback(Name, Entry->d_type == DT_DIR, user_data);
    }
  }
  closedir(Dir);
}
} // namespace FEXCore::FileUtils

#if TARGET_OS_IOS
// iOS's compiler runtime doesn't have it.
extern "C" void __clear_cache(void* Begin, void* End) {
  sys_icache_invalidate(Begin, static_cast<char*>(End) - static_cast<char*>(Begin));
}
#endif
