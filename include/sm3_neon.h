#ifndef SM3_NEON_H
#define SM3_NEON_H

#include "sm3.h"

#include <stddef.h>
#include <stdint.h>

/*
 * Hash four equal-length messages. Lane i in messages maps to lane i in
 * digests. Message pointers may be NULL only when len is zero.
 */
int sm3_hash4_neon(const uint8_t *messages[4], size_t len,
                   uint8_t digests[4][SM3_DIGEST_SIZE]);

#endif
