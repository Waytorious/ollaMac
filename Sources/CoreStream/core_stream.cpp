#include "CoreStream.h"

extern "C" int ollamac_core_stream_abi_version(void) {
    return 1;
}

extern "C" size_t ollamac_core_stream_cpp_standard(void) {
    return static_cast<size_t>(__cplusplus);
}
