// Linux/glibc diagnostic loaded only for untimed allocation verification.
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>

extern void *__libc_malloc(size_t);
extern void __libc_free(void *);

static const size_t workspace_size = 56344;
static void *workspace;
static unsigned allocations, frees;

void *malloc(size_t size) {
    void *p = __libc_malloc(size);
    if (p && size == workspace_size) {
        if (workspace) abort();
        workspace = p;
        allocations++;
    }
    return p;
}

void free(void *p) {
    if (p && p == workspace) {
        workspace = NULL;
        frees++;
    }
    __libc_free(p);
}

__attribute__((destructor)) static void report(void) {
    fprintf(stderr, "workspace_bytes=%zu allocations=%u frees=%u live=%u\n",
            workspace_size, allocations, frees, workspace != NULL);
}
