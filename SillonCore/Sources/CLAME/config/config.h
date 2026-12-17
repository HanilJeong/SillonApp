/* Ce que « ./configure » aurait généré pour LAME 3.100, écrit à la main pour macOS
   (Apple Silicon et Intel). Seules les options utiles à l'encodeur de libmp3lame sont définies. */
#ifndef SILLON_LAME_CONFIG_H
#define SILLON_LAME_CONFIG_H

#define STDC_HEADERS 1
#define HAVE_ERRNO_H 1
#define HAVE_FCNTL_H 1
#define HAVE_INTTYPES_H 1
#define HAVE_LIMITS_H 1
#define HAVE_MEMCPY 1
#define HAVE_STDINT_H 1
#define HAVE_STDLIB_H 1
#define HAVE_STRCHR 1
#define HAVE_STRING_H 1
#define HAVE_UNISTD_H 1

#define HAVE_INT8_T 1
#define HAVE_UINT8_T 1
#define HAVE_INT16_T 1
#define HAVE_UINT16_T 1
#define HAVE_INT32_T 1
#define HAVE_UINT32_T 1
#define HAVE_INT64_T 1
#define HAVE_UINT64_T 1

#define SIZEOF_DOUBLE 8
#define SIZEOF_FLOAT 4
#define SIZEOF_INT 4
#define SIZEOF_LONG 8
#define SIZEOF_LONG_LONG 8
#define SIZEOF_SHORT 2
#define SIZEOF_UNSIGNED_INT 4
#define SIZEOF_UNSIGNED_LONG 8
#define SIZEOF_UNSIGNED_LONG_LONG 8
#define SIZEOF_UNSIGNED_SHORT 2

/* Les types à virgule flottante que machine.h attend. */
typedef float ieee754_float32_t;
typedef double ieee754_float64_t;

#define LAME_LIBRARY_BUILD 1
#define NOANALYSIS 1
#define PACKAGE "lame"
#define PACKAGE_VERSION "3.100"
#define TAKEHIRO_IEEE754_HACK 1

#endif
