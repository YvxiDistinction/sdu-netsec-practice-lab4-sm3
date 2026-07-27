#ifndef SM3_AVX2_H
#define SM3_AVX2_H

#include "sm3.h"

#include <stddef.h>
#include <stdint.h>

/*
 * Hash eight equal-length messages. Lane i in messages maps to lane i in
 * digests. Message pointers may be NULL only when len is zero.
 */
int sm3_hash8_avx2(const uint8_t *messages[8], size_t len,
                   uint8_t digests[8][SM3_DIGEST_SIZE]);

#endif
