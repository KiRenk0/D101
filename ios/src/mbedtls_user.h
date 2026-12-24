// 在 mbedTLS 默认配置上的改动：多线程安全，去掉调试与自检，自备单调时钟（iOS 6 没有 clock_gettime）
#define MBEDTLS_THREADING_C
#define MBEDTLS_THREADING_PTHREAD
#define MBEDTLS_PLATFORM_MS_TIME_ALT
#undef MBEDTLS_SELF_TEST
#undef MBEDTLS_DEBUG_C
