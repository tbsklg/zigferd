/* zigferd: create ZUGFeRD / Factur-X (BASIC) e-invoices.
 *
 * Input is invoice JSON (see docs/library.md). All output buffers are owned by
 * the caller and must be released with zigferd_free(data, len). Functions
 * returning int return 0 on success or a status code; pass it to
 * zigferd_error_name / zigferd_error_message. Status codes are stable.
 */
#ifndef ZIGFERD_H
#define ZIGFERD_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    uint8_t *data;      /* NULL on error */
    size_t len;
    int32_t error_item; /* on error: 0-based index of the failing line item, else -1 */
} zigferd_result;

/* Buffers for callers that cannot use malloc, e.g. WebAssembly hosts. */
uint8_t *zigferd_alloc(size_t len);
void zigferd_free(uint8_t *data, size_t len);

/* Invoice JSON in, PDF with embedded factur-x.xml out. */
int zigferd_generate(const uint8_t *json, size_t json_len, zigferd_result *out);

/* Invoice JSON in, totals as JSON out:
 * {"currency","lineTotal","taxTotal","grandTotal","vat":[{"rate","basis","tax"}]}
 * with amounts as decimal strings. */
int zigferd_totals(const uint8_t *json, size_t json_len, zigferd_result *out);

/* Invoice JSON in, every problem that keeps it from being an invoice out,
 * as JSON (empty array when it is valid):
 * [{"status","name","message","item"}] with item -1 if not about a line item.
 * Returns non-zero only if the input is not invoice JSON. */
int zigferd_check(const uint8_t *json, size_t json_len, zigferd_result *out);

/* Static strings, never NULL. */
const char *zigferd_error_name(int status);
const char *zigferd_error_message(int status);

#ifdef __cplusplus
}
#endif

#endif
