#ifndef SEAL_MOBILE_H
#define SEAL_MOBILE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct SealMobileBuffer {
  uint8_t *data;
  size_t len;
} SealMobileBuffer;

SealMobileBuffer seal_mobile_call(const uint8_t *input, size_t len);
void seal_mobile_free(SealMobileBuffer buffer);

#ifdef __cplusplus
}
#endif

#endif
