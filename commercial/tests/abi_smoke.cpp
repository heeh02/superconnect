#include "superconnect_commercial.h"
#include <type_traits>

static_assert(std::is_standard_layout_v<ScCommercialVerifiedGrantV1>);
static_assert(sizeof(ScCommercialVerifiedGrantV1) == 40);

int main() {
    ScCommercialVerifiedGrantV1 grant{};
    return grant.validity != 0;
}
