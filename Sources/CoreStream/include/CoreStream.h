#ifndef CORE_STREAM_H
#define CORE_STREAM_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Returns the ABI version of the CoreStream C++ engine.
int ollamac_core_stream_abi_version(void);

/// Returns the C++ standard macro value used to compile CoreStream.
size_t ollamac_core_stream_cpp_standard(void);

#ifdef __cplusplus
}
#endif

#endif /* CORE_STREAM_H */
