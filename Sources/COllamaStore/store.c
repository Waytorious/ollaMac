#include "COllamaStore.h"
#include <sqlite3.h>

const char *ollamac_store_sqlite_version(void) {
    return sqlite3_libversion();
}
