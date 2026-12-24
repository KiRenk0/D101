// mbedTLS 需要的单调时钟，单位毫秒
#include <mach/mach_time.h>
#include <mbedtls/platform_time.h>

mbedtls_ms_time_t mbedtls_ms_time(void) {
    mach_timebase_info_data_t base;
    mach_timebase_info(&base);
    return (mbedtls_ms_time_t)((double)mach_absolute_time() * base.numer / base.denom / 1e6);
}
