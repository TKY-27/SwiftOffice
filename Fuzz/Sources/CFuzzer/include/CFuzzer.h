// The part of libFuzzer's interface that the Swift code calls. The library comes with `-sanitize=fuzzer`.
#include <stddef.h>
#include <stdint.h>

size_t LLVMFuzzerMutate(uint8_t *data, size_t size, size_t maxSize);
