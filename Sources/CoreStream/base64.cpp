#include "CoreStream.h"

#include <array>

namespace {

constexpr char kEncodeTable[] =
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

constexpr std::array<int8_t, 256> make_decode_table() {
    std::array<int8_t, 256> table{};
    for (auto &v : table) {
        v = -1;
    }
    for (int i = 0; i < 64; i++) {
        table[static_cast<uint8_t>(kEncodeTable[i])] = static_cast<int8_t>(i);
    }
    return table;
}

constexpr std::array<int8_t, 256> kDecodeTable = make_decode_table();

inline bool is_ascii_ws(char c) {
    return c == ' ' || c == '\t' || c == '\r' || c == '\n';
}

} // namespace

extern "C" size_t ollamac_base64_encoded_size(size_t input_len) {
    if (input_len == 0) {
        return 0;
    }
    return ((input_len + 2) / 3) * 4;
}

extern "C" size_t ollamac_base64_encode(
    const uint8_t *input,
    size_t input_len,
    char *output,
    size_t output_cap
) {
    const size_t needed = ollamac_base64_encoded_size(input_len);
    if (!output || output_cap < needed + 1) {
        return 0;
    }
    if (input_len == 0) {
        output[0] = '\0';
        return 0;
    }
    if (!input) {
        output[0] = '\0';
        return 0;
    }

    size_t i = 0;
    size_t o = 0;
    while (i + 3 <= input_len) {
        const uint32_t triple = (static_cast<uint32_t>(input[i]) << 16) |
                                (static_cast<uint32_t>(input[i + 1]) << 8) |
                                static_cast<uint32_t>(input[i + 2]);
        output[o++] = kEncodeTable[(triple >> 18) & 0x3F];
        output[o++] = kEncodeTable[(triple >> 12) & 0x3F];
        output[o++] = kEncodeTable[(triple >> 6) & 0x3F];
        output[o++] = kEncodeTable[triple & 0x3F];
        i += 3;
    }

    const size_t rem = input_len - i;
    if (rem == 1) {
        const uint32_t val = static_cast<uint32_t>(input[i]) << 16;
        output[o++] = kEncodeTable[(val >> 18) & 0x3F];
        output[o++] = kEncodeTable[(val >> 12) & 0x3F];
        output[o++] = '=';
        output[o++] = '=';
    } else if (rem == 2) {
        const uint32_t val = (static_cast<uint32_t>(input[i]) << 16) |
                             (static_cast<uint32_t>(input[i + 1]) << 8);
        output[o++] = kEncodeTable[(val >> 18) & 0x3F];
        output[o++] = kEncodeTable[(val >> 12) & 0x3F];
        output[o++] = kEncodeTable[(val >> 6) & 0x3F];
        output[o++] = '=';
    }

    output[o] = '\0';
    return o;
}

extern "C" int ollamac_base64_decode(
    const char *input,
    size_t input_len,
    uint8_t *output,
    size_t output_cap,
    size_t *out_written
) {
    if (!out_written) {
        return -1;
    }
    *out_written = 0;
    if (input_len == 0) {
        return 0;
    }
    if (!input) {
        return -1;
    }

    uint32_t quartet[4] = {0, 0, 0, 0};
    int qlen = 0;
    int pad = 0;
    bool seen_pad = false;
    size_t written = 0;

    for (size_t i = 0; i < input_len; i++) {
        char ch = input[i];
        if (is_ascii_ws(ch)) {
            continue;
        }
        if (ch == '=') {
            seen_pad = true;
            quartet[qlen++] = 0;
            pad++;
        } else {
            if (seen_pad) {
                return -1;
            }
            int8_t val = kDecodeTable[static_cast<uint8_t>(ch)];
            if (val < 0) {
                return -1;
            }
            quartet[qlen++] = static_cast<uint32_t>(val);
        }

        if (qlen == 4) {
            if (pad > 2) {
                return -1;
            }
            const size_t emit = static_cast<size_t>(3 - pad);
            if (!output || written + emit > output_cap) {
                return -1;
            }
            const uint32_t combined = (quartet[0] << 18) | (quartet[1] << 12) |
                                      (quartet[2] << 6) | quartet[3];
            output[written++] = static_cast<uint8_t>((combined >> 16) & 0xFF);
            if (emit >= 2) {
                output[written++] = static_cast<uint8_t>((combined >> 8) & 0xFF);
            }
            if (emit >= 3) {
                output[written++] = static_cast<uint8_t>(combined & 0xFF);
            }
            qlen = 0;
            pad = 0;
        }
    }

    if (qlen != 0) {
        return -1;
    }

    *out_written = written;
    return 0;
}
