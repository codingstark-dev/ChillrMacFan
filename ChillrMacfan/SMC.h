#ifndef SMC_h
#define SMC_h

#include <stdint.h>

typedef struct {
    uint8_t b0, b1, b2, b3, b4, b5, b6, b7,
            b8, b9, b10, b11, b12, b13, b14, b15,
            b16, b17, b18, b19, b20, b21, b22, b23,
            b24, b25, b26, b27, b28, b29, b30, b31;
} SMCBytes_t;

typedef struct {
    uint32_t dataSize;
    uint32_t dataType;
    uint8_t  dataAttributes;
} SMCKeyDataKeyInfo_t;

typedef struct {
    uint32_t key;
    uint32_t vers;
    uint32_t pLimitData[4];
    SMCKeyDataKeyInfo_t keyInfo;
    uint16_t padding;
    uint8_t  result;
    uint8_t  status;
    uint8_t  data8;
    uint32_t data32;
    SMCBytes_t bytes;
} SMCKeyData_t;

#endif /* SMC_h */
