#include "stream_shape.h"

#include <algorithm>
#include <array>
#include <vector>

namespace {
constexpr int kMaxSide = 16384;

class AnnexB {
public:
    AnnexB(const uint8_t *data, size_t len) : data_(data), len_(len), start_(find(0)) {}

    bool next(size_t &start, size_t &end) {
        while (start_ != len_) {
            start = start_ + 3;
            start_ = find(start);
            end = start_;
            while (end > start && data_[end - 1] == 0) --end;
            if (start < end) return true;
        }
        return false;
    }

private:
    size_t find(size_t from) const {
        for (size_t i = from; len_ - i >= 3; ++i) {
            if (data_[i] == 0 && data_[i + 1] == 0 && data_[i + 2] == 1) return i;
        }
        return len_;
    }

    const uint8_t *data_;
    size_t len_;
    size_t start_;
};

struct InvalidSps {};

class Bits {
public:
    Bits(const uint8_t *begin, const uint8_t *end) {
        int zeros = 0;
        for (auto p = begin; p != end; ++p) {
            if (zeros == 2 && *p == 3) {
                zeros = 0;
                continue;
            }
            rbsp_.push_back(*p);
            zeros = *p == 0 ? std::min(zeros + 1, 2) : 0;
        }
    }

    int bit() {
        if (pos_ / 8 >= rbsp_.size()) throw InvalidSps{};
        int value = (rbsp_[pos_ / 8] >> (7 - pos_ % 8)) & 1;
        ++pos_;
        return value;
    }

    int read(int count) {
        int value = 0;
        for (int i = 0; i < count; ++i) value = (value << 1) | bit();
        return value;
    }

    void skip(size_t count) {
        pos_ += count;
        if (pos_ > rbsp_.size() * 8) throw InvalidSps{};
    }

    int ue() {
        int zeros = 0;
        while (bit() == 0) {
            if (++zeros > 30) throw InvalidSps{};
        }
        return (1 << zeros) - 1 + read(zeros);
    }

    int se() {
        int value = ue();
        return value % 2 ? (value + 1) / 2 : -(value / 2);
    }

private:
    std::vector<uint8_t> rbsp_;
    size_t pos_ = 0;
};

int nalType(bool hevc, uint8_t header) {
    return hevc ? (header >> 1) & 0x3f : header & 0x1f;
}

struct Crop {
    int64_t horizontal = 0;
    int64_t vertical = 0;
};

Crop readCrop(Bits &bits) {
    if (!bits.bit()) return {};
    int left = bits.ue();
    int right = bits.ue();
    int top = bits.ue();
    int bottom = bits.ue();
    return {int64_t{left} + right, int64_t{top} + bottom};
}

StreamShape shape(int64_t width, int64_t height, int chroma, int depth) {
    if (width <= 0 || width > kMaxSide || height <= 0 || height > kMaxSide) return {};
    return {static_cast<int>(width), static_cast<int>(height), chroma == 3, depth};
}

StreamShape parseAvc(Bits &bits) {
    constexpr std::array<int, 13> highProfiles = {100, 110, 122, 244, 44, 83, 86, 118, 128, 138, 139, 134, 135};
    int profile = bits.read(8);
    bits.skip(16);
    bits.ue();
    int chroma = 1;
    int chromaArray = 1;
    int depth = 8;
    if (std::find(highProfiles.begin(), highProfiles.end(), profile) != highProfiles.end()) {
        chroma = bits.ue();
        if (chroma > 3) return {};
        chromaArray = chroma == 3 && bits.bit() ? 0 : chroma;
        depth += bits.ue();
        bits.ue();
        bits.skip(1);
        if (bits.bit()) {
            for (int i = 0; i < (chroma == 3 ? 12 : 8); ++i) {
                if (!bits.bit()) continue;
                int last = 8;
                int next = 8;
                for (int j = 0; j < (i < 6 ? 16 : 64); ++j) {
                    if (next != 0) next = (last + bits.se()) & 255;
                    if (next != 0) last = next;
                }
            }
        }
    }
    bits.ue();
    switch (bits.ue()) {
        case 0:
            bits.ue();
            break;
        case 1: {
            bits.skip(1);
            bits.se();
            bits.se();
            int count = bits.ue();
            if (count > 255) return {};
            for (int i = 0; i < count; ++i) bits.se();
            break;
        }
        case 2:
            break;
        default:
            return {};
    }
    bits.ue();
    bits.skip(1);
    int64_t widthMbs = int64_t{bits.ue()} + 1;
    int64_t heightUnits = int64_t{bits.ue()} + 1;
    int rows = 2 - bits.bit();
    if (rows == 2) bits.skip(1);
    bits.skip(1);
    Crop crop = readCrop(bits);
    int cropX = chromaArray == 1 || chromaArray == 2 ? 2 : 1;
    int cropY = (chromaArray == 1 ? 2 : 1) * rows;
    return shape(widthMbs * 16 - cropX * crop.horizontal,
                 heightUnits * 16 * rows - cropY * crop.vertical, chroma, depth);
}

StreamShape parseHevc(Bits &bits) {
    bits.skip(4);
    int subLayers = bits.read(3);
    bits.skip(97);
    std::array<int, 7> present{};
    for (int i = 0; i < subLayers; ++i) present[i] = bits.read(2);
    if (subLayers > 0) bits.skip(2 * (8 - subLayers));
    for (int i = 0; i < subLayers; ++i) {
        if (present[i] & 2) bits.skip(88);
        if (present[i] & 1) bits.skip(8);
    }
    bits.ue();
    int chroma = bits.ue();
    if (chroma > 3) return {};
    if (chroma == 3) bits.skip(1);
    int width = bits.ue();
    int height = bits.ue();
    Crop crop = readCrop(bits);
    int depth = 8 + bits.ue();
    int cropX = chroma == 1 || chroma == 2 ? 2 : 1;
    int cropY = chroma == 1 ? 2 : 1;
    return shape(width - cropX * crop.horizontal, height - cropY * crop.vertical, chroma, depth);
}
}

bool StreamShape::valid() const {
    return width > 0 && width <= kMaxSide && height > 0 && height <= kMaxSide && bitDepth >= 8 && bitDepth <= 16;
}

std::optional<StreamShape> parseStreamShape(bool hevc, const uint8_t *data, size_t len) {
    if (!data) return std::nullopt;
    AnnexB units(data, len);
    size_t start, end;
    size_t header = hevc ? 2 : 1;
    while (units.next(start, end)) {
        if (end - start <= header || nalType(hevc, data[start]) != (hevc ? 33 : 7)) continue;
        try {
            Bits bits(data + start + header, data + end);
            StreamShape parsed = hevc ? parseHevc(bits) : parseAvc(bits);
            if (parsed.valid()) return parsed;
        } catch (const InvalidSps &) {
            return std::nullopt;
        }
    }
    return std::nullopt;
}

bool isAnnexBKeyframe(bool hevc, const uint8_t *data, size_t len) {
    if (!data) return false;
    AnnexB units(data, len);
    size_t start, end;
    while (units.next(start, end)) {
        int type = nalType(hevc, data[start]);
        if (hevc ? end - start > 2 && type >= 16 && type <= 21 : end - start > 1 && type == 5) return true;
    }
    return false;
}
