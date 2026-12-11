#include "win/windows_video_buffer_wipe.hpp"

#ifdef _WIN32

#include <algorithm>
#include <cstdlib>
#include <iostream>
#include <utility>
#include <vector>

namespace {

void require(bool condition, const char* message) {
    if (!condition) {
        std::cerr << "FAIL: " << message << '\n';
        std::exit(1);
    }
}

bool all_zero(const std::vector<std::uint8_t>& bytes) {
    return std::ranges::all_of(bytes, [](std::uint8_t byte) { return byte == 0; });
}

}  // namespace

int main() {
    std::vector<std::uint8_t> explicitBytes{1, 2, 3, 4, 5};
    superconnect::windows_video_wipe_bytes(explicitBytes);
    require(explicitBytes.size() == 5 && all_zero(explicitBytes),
            "explicit wipe must overwrite every owned byte without clearing size");

    std::vector<std::uint8_t> scopedBytes{9, 8, 7, 6};
    {
        superconnect::WindowsVideoScopedByteWipe wipe(&scopedBytes);
        require(!all_zero(scopedBytes), "scoped bytes remain usable during ownership");
    }
    require(scopedBytes.size() == 4 && all_zero(scopedBytes),
            "scope exit must overwrite every owned byte");

    std::vector<std::uint8_t> inputBytes{11, 12, 13};
    std::vector<std::uint8_t> queuedBytes;
    {
        superconnect::WindowsVideoScopedByteWipe inputWipe(&inputBytes);
        queuedBytes = std::move(inputBytes);
    }
    require(queuedBytes.size() == 3 && !all_zero(queuedBytes),
            "moving input must transfer live bytes to the queue owner");
    {
        superconnect::WindowsVideoScopedByteWipe queueWipe(&queuedBytes);
    }
    require(all_zero(queuedBytes), "the final queue owner must wipe transferred bytes");

    std::cout << "PASS: Windows video byte owners explicitly wipe their storage\n";
}

#else

int main() { return 77; }

#endif
