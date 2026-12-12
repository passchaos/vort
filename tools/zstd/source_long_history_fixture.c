/* Generate the --long-history Source fixtures with libzstd 1.6.0,
 * upstream revision 01b7154f1172432f8abe9b3bb9909e14a1176b7d.
 *
 * From the Vort root, with ZSTD pointing to that built checkout:
 *   fixtures=$(mktemp -d)
 *   xxd -r -p src/zstd/testdata/libzstd-trained-repeat.dict.hex "$fixtures/catalog.dict"
 *   cc -std=c99 -O2 -Wall -Wextra -Werror -I"$ZSTD/lib" \
 *     tools/zstd/source_long_history_fixture.c "$ZSTD/lib/libzstd.a" -pthread \
 *     -o "$fixtures/generate"
 *   "$fixtures/generate" "$fixtures/far.zst" "$fixtures/catalog.zst" "$fixtures/catalog.dict"
 */
#define ZSTD_STATIC_LINKING_ONLY
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <zstd.h>

enum {
    block_size = 128 * 1024,
    distance = 64 * 1024 * 1024 + 8,
    match_len = 128,
    plain_len = distance + match_len,
    dictionary_len = 256,
    reference_version = 10600
};

static size_t checked(size_t result)
{
    if (ZSTD_isError(result)) {
        fprintf(stderr, "libzstd: %s\n", ZSTD_getErrorName(result));
        exit(EXIT_FAILURE);
    }
    return result;
}

static void write_fixture(const char *path, const void *wire, size_t len)
{
    FILE *file = fopen(path, "wb");
    if (!file || fwrite(wire, 1, len, file) != len || fclose(file) != 0) {
        perror(path);
        exit(EXIT_FAILURE);
    }
}

static void generate(const char *path, const unsigned char *dictionary,
                     unsigned char *plain, unsigned char *wire, size_t capacity)
{
    ZSTD_CCtx *context = ZSTD_createCCtx();
    if (!context) exit(EXIT_FAILURE);

    ZSTD_Sequence sequences[distance / block_size + 6] = {0};
    size_t count = 0;
    if (dictionary) {
        checked(ZSTD_CCtx_loadDictionary(context, dictionary, dictionary_len));
        memcpy(plain, dictionary + dictionary_len - match_len, match_len);
        sequences[count++] = (ZSTD_Sequence){ .offset = match_len, .matchLength = match_len };
        sequences[count++] = (ZSTD_Sequence){0};
    } else {
        for (unsigned i = 0; i < match_len; ++i)
            plain[i] = (unsigned char)(i * 23 + 137);
        sequences[count++] = (ZSTD_Sequence){ .litLength = match_len };
    }
    memcpy(plain + distance, plain, match_len);

    /* Explicit boundaries keep the zero-filled prefix literal-only and the
     * final block a single independently inspectable long-distance sequence. */
    for (size_t remaining = distance - match_len; remaining; ) {
        const size_t amount = remaining < block_size ? remaining : block_size;
        sequences[count++] = (ZSTD_Sequence){ .litLength = (unsigned)amount };
        remaining -= amount;
    }
    sequences[count++] = (ZSTD_Sequence){ .offset = distance, .matchLength = match_len };
    sequences[count++] = (ZSTD_Sequence){0};

    checked(ZSTD_CCtx_setParameter(context, ZSTD_c_compressionLevel, 1));
    checked(ZSTD_CCtx_setParameter(context, ZSTD_c_windowLog, 27));
    checked(ZSTD_CCtx_setParameter(context, ZSTD_c_hashLog, 16));
    checked(ZSTD_CCtx_setParameter(context, ZSTD_c_enableLongDistanceMatching, ZSTD_ps_disable));
    checked(ZSTD_CCtx_setParameter(context, ZSTD_c_contentSizeFlag, 0));
    checked(ZSTD_CCtx_setParameter(context, ZSTD_c_checksumFlag, 1));
    checked(ZSTD_CCtx_setParameter(context, ZSTD_c_blockDelimiters, ZSTD_sf_explicitBlockDelimiters));
    checked(ZSTD_CCtx_setParameter(context, ZSTD_c_validateSequences, 1));
    const size_t len = checked(ZSTD_compressSequences(
        context, wire, capacity, sequences, count, plain, plain_len));
    write_fixture(path, wire, len);
    printf("libzstd=%s wire=%zu decoded=%u dictionary_id=%u path=%s\n",
           ZSTD_versionString(), len, (unsigned)plain_len, ZSTD_getDictID_fromFrame(wire, len), path);
    ZSTD_freeCCtx(context);
}

int main(int argc, char **argv)
{
    if (argc != 4) {
        fprintf(stderr, "Usage: %s FAR.zst CATALOG.zst CATALOG.dict\n", argv[0]);
        return EXIT_FAILURE;
    }
    if (ZSTD_VERSION_NUMBER != reference_version || ZSTD_versionNumber() != reference_version) {
        fprintf(stderr, "Fixture generation requires libzstd 1.6.0 headers and library\n");
        return EXIT_FAILURE;
    }
    unsigned char dictionary[dictionary_len];
    FILE *file = fopen(argv[3], "rb");
    if (!file) {
        perror(argv[3]);
        return EXIT_FAILURE;
    }
    const size_t read = fread(dictionary, 1, sizeof(dictionary), file);
    const int trailing = fgetc(file);
    const int read_error = ferror(file);
    if (fclose(file) != 0 || read != sizeof(dictionary) || trailing != EOF || read_error ||
        ZSTD_getDictID_fromDict(dictionary, sizeof(dictionary)) != 2080808269U) {
        fprintf(stderr, "Unexpected catalog fixture contents: %s\n", argv[3]);
        return EXIT_FAILURE;
    }

    const size_t capacity = checked(ZSTD_compressBound(plain_len));
    unsigned char *plain = calloc(plain_len, 1);
    unsigned char *wire = malloc(capacity);
    if (!plain || !wire) {
        free(plain);
        free(wire);
        return EXIT_FAILURE;
    }
    generate(argv[1], NULL, plain, wire, capacity);
    generate(argv[2], dictionary, plain, wire, capacity);
    free(wire);
    free(plain);
    return EXIT_SUCCESS;
}
