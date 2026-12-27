/* Fuzz Porter and Porter2 stemming with arbitrary input bytes. */

#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "stemmer.h"

enum { MAX_STEM_BYTES = 4096 };

int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
    char *porter_buf;
    char *porter2_buf;
    int len;

    if (size == 0) {
        return 0;
    }
    if (size > MAX_STEM_BYTES) {
        size = MAX_STEM_BYTES;
    }

    porter_buf = (char *)malloc(size);
    porter2_buf = (char *)malloc(size);
    if (!porter_buf || !porter2_buf) {
        free(porter_buf);
        free(porter2_buf);
        return 0;
    }

    memcpy(porter_buf, data, size);
    memcpy(porter2_buf, data, size);
    len = (int)size;

    /* Porter takes the last index; Porter2 takes the length. */
    (void)classifier_porter_stem(porter_buf, len - 1);
    (void)classifier_porter2_stem(porter2_buf, len);

    free(porter_buf);
    free(porter2_buf);
    return 0;
}
