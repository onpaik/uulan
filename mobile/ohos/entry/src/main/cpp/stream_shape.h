#pragma once

#include <cstddef>
#include <cstdint>
#include <optional>

struct StreamShape {
    int width = 0;
    int height = 0;
    bool chroma444 = false;
    int bitDepth = 8;

    bool valid() const;
};

std::optional<StreamShape> parseStreamShape(bool hevc, const uint8_t *data, size_t len);
bool isAnnexBKeyframe(bool hevc, const uint8_t *data, size_t len);
