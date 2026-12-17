#import <Foundation/Foundation.h>

#include "sillon_decode.h"

int sillon_try(void (__attribute__((noescape)) ^block)(void)) {
    @try {
        block();
        return 1;
    } @catch (NSException *exception) {
        return 0;
    }
}
