/* Builds an invoice through the C ABI; run by `zig build test`. */
#include <stdio.h>
#include <string.h>
#include "zigferd.h"

static const char *json =
    "{\"invoiceNumber\":\"RE-1\",\"issueDate\":\"2024-06-01\","
    "\"seller\":{\"name\":\"Muster GmbH\"},\"buyer\":{\"name\":\"Kunde AG\"},"
    "\"items\":[{\"description\":\"Beratung\",\"quantity\":2,\"unitPrice\":100,\"taxRate\":19}]}";

int main(void) {
    zigferd_result out;
    int status = zigferd_generate((const uint8_t *)json, strlen(json), &out);
    if (status != 0) {
        fprintf(stderr, "%s\n", zigferd_error_message(status));
        return 1;
    }
    int ok = out.len > 4 && memcmp(out.data, "%PDF", 4) == 0;
    zigferd_free(out.data, out.len);

    status = zigferd_totals((const uint8_t *)"{}", 2, &out);
    if (status == 0 || strcmp(zigferd_error_name(status), "MissingInvoiceNumber") != 0) return 1;

    if (!ok) return 1;
    puts("ok");
    return 0;
}
