#include "CoreSecureConnectionActiveBridge.h"

int main() {
    return sc_harmony_secure_connection_active_marker_v1() == 1 ? 0 : 1;
}
