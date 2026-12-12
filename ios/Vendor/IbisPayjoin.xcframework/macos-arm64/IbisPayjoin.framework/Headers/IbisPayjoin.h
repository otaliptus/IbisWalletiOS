#ifndef IBIS_PAYJOIN_H
#define IBIS_PAYJOIN_H

#include <stdint.h>
#include <stddef.h>

typedef struct IbisPayjoinHandle IbisPayjoinHandle;

/// The caller owns each non-null result and releases it once with ibis_pj_free.
/// Inputs are borrowed for the synchronous call only.
IbisPayjoinHandle *ibis_pj_run(const uint8_t *input, size_t length);
IbisPayjoinHandle *ibis_pj_respond(IbisPayjoinHandle *exchange, const uint8_t *body, size_t length);

/// This borrowed buffer remains valid until the handle is freed.
const uint8_t *ibis_pj_bytes(const IbisPayjoinHandle *handle, size_t *length);
void ibis_pj_free(IbisPayjoinHandle *handle);

#endif
