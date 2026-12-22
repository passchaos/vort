#define _GNU_SOURCE
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <zstd.h>

static uint64_t clock_ns(clockid_t id) {
    struct timespec t;
    if (clock_gettime(id, &t) != 0) abort();
    return (uint64_t)t.tv_sec * 1000000000 + (uint64_t)t.tv_nsec;
}

static unsigned char *load(const char *path, size_t *length) {
    FILE *f = fopen(path, "rb");
    if (!f || fseek(f, 0, SEEK_END) != 0) abort();
    long bytes = ftell(f);
    if (bytes <= 0 || fseek(f, 0, SEEK_SET) != 0) abort();
    *length = (size_t)bytes;
    unsigned char *data = malloc(*length);
    if (!data || fread(data, 1, *length, f) != *length || fclose(f)) abort();
    return data;
}

int main(int argc, char **argv) {
    if (argc != 5) return 1;
    size_t wire_len, size;
    unsigned char *wire = load(argv[2], &wire_len), *plain = load(argv[3], &size);
    int reps = atoi(argv[4]);
    if (reps < 1) return 2;
    unsigned char *src = malloc(wire_len), *storage = malloc(size + 128);
    if (!src || !storage) return 3;
    memcpy(src, wire, wire_len);
    unsigned char guards[64];
    memset(guards, 0xa5, sizeof guards);
    void *module = NULL, *ctx = NULL;
    ZSTD_DCtx *ref = NULL;
    void (*release)(void *) = NULL;
    size_t (*frame_decode)(void *, const unsigned char *, size_t, unsigned char *, size_t) = NULL;
    if (strcmp(argv[1], "libzstd") == 0) {
        ref = ZSTD_createDCtx();
        if (!ref) return 4;
    } else {
        module = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
        if (!module) return 5;
        void *(*create)(void) = dlsym(module, "frameCreate");
        frame_decode = dlsym(module, "frameDecode");
        release = dlsym(module, "frameFree");
        if (!create || !frame_decode || !release || !(ctx = create())) return 6;
    }
    printf("[");
    for (int j = -1; j < reps; ++j) {
        memset(storage, 0xa5, size + 128);
        uint64_t cpu = clock_ns(CLOCK_THREAD_CPUTIME_ID);
        uint64_t t = clock_ns(CLOCK_MONOTONIC);
        size_t decoded = ref ? ZSTD_decompressDCtx(ref, storage + 64, size, src, wire_len)
                             : frame_decode(ctx, src, wire_len, storage + 64, size);
        uint64_t ns = clock_ns(CLOCK_MONOTONIC) - t;
        cpu = clock_ns(CLOCK_THREAD_CPUTIME_ID) - cpu;
        if (decoded != size || memcmp(storage + 64, plain, size) || memcmp(src, wire, wire_len) ||
            memcmp(storage, guards, sizeof guards) || memcmp(storage + size + 64, guards, sizeof guards))
            return 7;
        if (j >= 0) printf("%s{\"wall_ns\":%llu,\"thread_ns\":%llu}",j ? "," : "",
                           (unsigned long long)ns, (unsigned long long)cpu);
    }
    puts("]");
    if (ref) ZSTD_freeDCtx(ref);
    else {release(ctx); dlclose(module);}
    free(storage); free(src); free(plain); free(wire);
    return 0;
}
