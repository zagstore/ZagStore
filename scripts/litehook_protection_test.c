// Run by scripts/test_runtime_security.py. Reproduces the Build 60 LiveProcess
// abort on this host's kernel: a symbol-pointer slot in __DATA_CONST (max
// protection rw-) can never be given execute permission, so restoring it with
// R|X fails; restoring its original protection succeeds and leaves it read-only.
#include <stdio.h>
#include <mach/mach.h>
#include <mach-o/getsect.h>
#include <mach-o/dyld.h>
static int failures = 0;
static void check(int ok, const char *label) { printf("%s %s\n", ok ? "ok  " : "FAIL", label); if (!ok) failures++; }
static kern_return_t region(vm_address_t a, vm_prot_t *prot, vm_prot_t *maxp) {
    vm_size_t sz; vm_region_basic_info_data_64_t info; mach_msg_type_number_t c = VM_REGION_BASIC_INFO_COUNT_64; mach_port_t o;
    kern_return_t kr = vm_region_64(mach_task_self(), &a, &sz, VM_REGION_BASIC_INFO_64, (vm_region_info_t)&info, &c, &o);
    if (kr == KERN_SUCCESS) { *prot = info.protection; *maxp = info.max_protection; }
    return kr;
}
int main(void) {
    unsigned long size = 0;
    void **got = (void **)getsectiondata((const struct mach_header_64 *)_dyld_get_image_header(0), "__DATA_CONST", "__got", &size);
    if (!got || size < sizeof(void *)) { puts("SKIP no __DATA_CONST,__got"); return 0; }
    vm_address_t slot = (vm_address_t)got;
    vm_prot_t orig = 0, maxp = 0, now = 0, nowMax = 0;
    check(region(slot, &orig, &maxp) == KERN_SUCCESS, "original protection readable");
    check(!(maxp & VM_PROT_EXECUTE), "data segment max protection excludes execute");
    check(vm_protect(mach_task_self(), slot, sizeof(void *), false, VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY) == KERN_SUCCESS, "unprotect (R|W|COPY)");
    void *saved = got[0]; got[0] = saved;
    check(vm_protect(mach_task_self(), slot, sizeof(void *), false, VM_PROT_READ | VM_PROT_EXECUTE) == KERN_PROTECTION_FAILURE,
          "Build 60 restore (R|X) is refused: KERN_PROTECTION_FAILURE");
    check(vm_protect(mach_task_self(), slot, sizeof(void *), false, orig & (VM_PROT_READ | VM_PROT_WRITE)) == KERN_SUCCESS,
          "Build 61 restore (original protection) succeeds");
    check(region(slot, &now, &nowMax) == KERN_SUCCESS && now == orig, "slot page back to its original protection");
    check(!(now & VM_PROT_EXECUTE), "slot page never executable");
    printf("%s\n", failures ? "RESULT FAIL" : "RESULT PASS");
    return failures ? 1 : 0;
}
