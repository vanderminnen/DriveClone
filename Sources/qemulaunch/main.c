// qemulaunch
//
// Runs qemu-img from the copy that ships inside UTM.app. UTM stores qemu-img
// as a framework library, not as a program, so it cannot be started directly.
// This small launcher loads that library and calls its main() with the
// arguments it was given.
//
// Environment:
//   QEMU_IMG_LIB         path of UTM's qemu-img library file
//   DYLD_FRAMEWORK_PATH  UTM's Frameworks folder (to find the libraries it needs)
//
// Usage: qemulaunch convert -f raw -O vmdk in.img out.vmdk

#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>

int main(int argc, char **argv) {
    const char *lib = getenv("QEMU_IMG_LIB");
    if (lib == NULL) {
        fprintf(stderr, "qemulaunch: QEMU_IMG_LIB is not set\n");
        return 127;
    }
    void *handle = dlopen(lib, RTLD_NOW | RTLD_GLOBAL);
    if (handle == NULL) {
        fprintf(stderr, "qemulaunch: cannot load qemu-img: %s\n", dlerror());
        return 127;
    }
    int (*entry)(int, char **) = (int (*)(int, char **))dlsym(handle, "main");
    if (entry == NULL) {
        fprintf(stderr, "qemulaunch: qemu-img has no main: %s\n", dlerror());
        return 127;
    }
    return entry(argc, argv);
}
