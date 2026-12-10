#include "CoreStream.h"

#include <cctype>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <string>
#include <string_view>

struct ollamac_ndjson_parser {
    std::string line_buf;
};

namespace {

class JsonCursor {
public:
    explicit JsonCursor(std::string_view src) : s_(src) {}

    void skip_ws() {
        while (pos_ < s_.size()) {
            char c = s_[pos_];
            if (c == ' ' || c == '\t' || c == '\r' || c == '\n') {
                pos_++;
            } else {
                break;
            }
        }
    }

    bool consume(char expected) {
        skip_ws();
        if (pos_ < s_.size() && s_[pos_] == expected) {
            pos_++;
            return true;
        }
        return false;
    }

    char peek() {
        skip_ws();
        return pos_ < s_.size() ? s_[pos_] : '\0';
    }

    bool parse_string(std::string &out) {
        skip_ws();
        if (pos_ >= s_.size() || s_[pos_] != '"') {
            return false;
        }
        pos_++;
        out.clear();

        while (pos_ < s_.size()) {
            char c = s_[pos_++];
            if (c == '"') {
                return true;
            }
            if (c == '\\') {
                if (pos_ >= s_.size()) {
                    return false;
                }
                char esc = s_[pos_++];
                switch (esc) {
                    case '"': out.push_back('"'); break;
                    case '\\': out.push_back('\\'); break;
                    case '/': out.push_back('/'); break;
                    case 'b': out.push_back('\b'); break;
                    case 'f': out.push_back('\f'); break;
                    case 'n': out.push_back('\n'); break;
                    case 'r': out.push_back('\r'); break;
                    case 't': out.push_back('\t'); break;
                    case 'u': {
                        uint32_t code = 0;
                        if (!parse_hex4(code)) {
                            return false;
                        }
                        if (code >= 0xD800 && code <= 0xDBFF) {
                            // Surrogate pair
                            if (pos_ + 6 <= s_.size() && s_[pos_] == '\\' && s_[pos_ + 1] == 'u') {
                                pos_ += 2;
                                uint32_t low = 0;
                                if (!parse_hex4(low)) {
                                    return false;
                                }
                                if (low >= 0xDC00 && low <= 0xDFFF) {
                                    code = 0x10000 + (((code - 0xD800) << 10) | (low - 0xDC00));
                                }
                            }
                        }
                        append_utf8(code, out);
                        break;
                    }
                    default:
                        return false;
                }
            } else {
                out.push_back(c);
            }
        }
        return false;
    }

    bool parse_bool(bool &out) {
        skip_ws();
        if (s_.substr(pos_).rfind("true", 0) == 0) {
            pos_ += 4;
            out = true;
            return true;
        }
        if (s_.substr(pos_).rfind("false", 0) == 0) {
            pos_ += 5;
            out = false;
            return true;
        }
        return false;
    }

    bool parse_int64(int64_t &out) {
        skip_ws();
        if (pos_ >= s_.size()) {
            return false;
        }
        size_t start = pos_;
        if (s_[pos_] == '-') {
            pos_++;
        }
        bool has_digits = false;
        while (pos_ < s_.size() && std::isdigit(static_cast<unsigned char>(s_[pos_]))) {
            has_digits = true;
            pos_++;
        }
        if (!has_digits) {
            pos_ = start;
            return false;
        }
        // Consume optional fractional/exponent part safely if present.
        if (pos_ < s_.size() && s_[pos_] == '.') {
            pos_++;
            while (pos_ < s_.size() && std::isdigit(static_cast<unsigned char>(s_[pos_]))) {
                pos_++;
            }
        }
        if (pos_ < s_.size() && (s_[pos_] == 'e' || s_[pos_] == 'E')) {
            pos_++;
            if (pos_ < s_.size() && (s_[pos_] == '+' || s_[pos_] == '-')) {
                pos_++;
            }
            while (pos_ < s_.size() && std::isdigit(static_cast<unsigned char>(s_[pos_]))) {
                pos_++;
            }
        }

        std::string num_str(s_.substr(start, pos_ - start));
        char *endptr = nullptr;
        long long v = std::strtoll(num_str.c_str(), &endptr, 10);
        if (endptr == num_str.c_str()) {
            return false;
        }
        out = static_cast<int64_t>(v);
        return true;
    }

    bool skip_value() {
        char c = peek();
        if (c == '\0') {
            return false;
        }
        if (c == '"') {
            std::string dummy;
            return parse_string(dummy);
        }
        if (c == '{') {
            pos_++;
            if (consume('}')) {
                return true;
            }
            std::string key;
            for (;;) {
                if (!parse_string(key) || !consume(':') || !skip_value()) {
                    return false;
                }
                if (consume('}')) {
                    return true;
                }
                if (!consume(',')) {
                    return false;
                }
            }
        }
        if (c == '[') {
            pos_++;
            if (consume(']')) {
                return true;
            }
            for (;;) {
                if (!skip_value()) {
                    return false;
                }
                if (consume(']')) {
                    return true;
                }
                if (!consume(',')) {
                    return false;
                }
            }
        }
        if (c == 't' || c == 'f') {
            bool b = false;
            return parse_bool(b);
        }
        if (c == 'n') {
            if (s_.substr(pos_).rfind("null", 0) == 0) {
                pos_ += 4;
                return true;
            }
            return false;
        }
        if (c == '-' || std::isdigit(static_cast<unsigned char>(c))) {
            int64_t v = 0;
            return parse_int64(v);
        }
        return false;
    }

private:
    bool parse_hex4(uint32_t &out) {
        if (pos_ + 4 > s_.size()) {
            return false;
        }
        uint32_t val = 0;
        for (int i = 0; i < 4; i++) {
            char c = s_[pos_++];
            val <<= 4;
            if (c >= '0' && c <= '9') val |= static_cast<uint32_t>(c - '0');
            else if (c >= 'a' && c <= 'f') val |= static_cast<uint32_t>(10 + c - 'a');
            else if (c >= 'A' && c <= 'F') val |= static_cast<uint32_t>(10 + c - 'A');
            else return false;
        }
        out = val;
        return true;
    }

    static void append_utf8(uint32_t cp, std::string &out) {
        if (cp <= 0x7F) {
            out.push_back(static_cast<char>(cp));
        } else if (cp <= 0x7FF) {
            out.push_back(static_cast<char>(0xC0 | ((cp >> 6) & 0x1F)));
            out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
        } else if (cp <= 0xFFFF) {
            out.push_back(static_cast<char>(0xE0 | ((cp >> 12) & 0x0F)));
            out.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
            out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
        } else {
            out.push_back(static_cast<char>(0xF0 | ((cp >> 18) & 0x07)));
            out.push_back(static_cast<char>(0x80 | ((cp >> 12) & 0x3F)));
            out.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
            out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
        }
    }

    std::string_view s_;
    size_t pos_ = 0;
};

struct ParsedLine {
    std::string content;
    std::string thinking;
    std::string done_reason;
    std::string status;
    std::string digest;
    std::string error;
    bool has_error = false;
    bool has_message = false;
    bool has_status = false;
    bool has_done = false;
    bool done = false;
    int64_t total = 0;
    int64_t completed = 0;
    int64_t eval_count = 0;
    int64_t eval_duration = 0;
};

bool parse_message_object(JsonCursor &cur, ParsedLine &out) {
    if (!cur.consume('{')) {
        return false;
    }
    if (cur.consume('}')) {
        return true;
    }
    std::string key;
    for (;;) {
        if (!cur.parse_string(key) || !cur.consume(':')) {
            return false;
        }
        if (key == "content" && cur.peek() == '"') {
            if (!cur.parse_string(out.content)) return false;
        } else if (key == "thinking" && cur.peek() == '"') {
            if (!cur.parse_string(out.thinking)) return false;
        } else {
            if (!cur.skip_value()) return false;
        }
        if (cur.consume('}')) {
            return true;
        }
        if (!cur.consume(',')) {
            return false;
        }
    }
}

bool parse_ndjson_object(std::string_view line, ParsedLine &out) {
    JsonCursor cur(line);
    if (!cur.consume('{')) {
        return false;
    }
    if (cur.consume('}')) {
        return true;
    }

    std::string key;
    for (;;) {
        if (!cur.parse_string(key) || !cur.consume(':')) {
            return false;
        }

        if (key == "error" && cur.peek() == '"') {
            if (!cur.parse_string(out.error)) return false;
            out.has_error = true;
        } else if (key == "message" && cur.peek() == '{') {
            out.has_message = true;
            if (!parse_message_object(cur, out)) return false;
        } else if (key == "response" && cur.peek() == '"') {
            out.has_message = true;
            if (!cur.parse_string(out.content)) return false;
        } else if (key == "thinking" && cur.peek() == '"') {
            if (!cur.parse_string(out.thinking)) return false;
        } else if (key == "done") {
            bool b = false;
            if (!cur.parse_bool(b)) return false;
            out.has_done = true;
            out.done = b;
        } else if (key == "done_reason" && cur.peek() == '"') {
            if (!cur.parse_string(out.done_reason)) return false;
        } else if (key == "status" && cur.peek() == '"') {
            if (!cur.parse_string(out.status)) return false;
            out.has_status = true;
        } else if (key == "digest" && cur.peek() == '"') {
            if (!cur.parse_string(out.digest)) return false;
        } else if (key == "total") {
            if (!cur.parse_int64(out.total)) return false;
        } else if (key == "completed") {
            if (!cur.parse_int64(out.completed)) return false;
        } else if (key == "eval_count") {
            if (!cur.parse_int64(out.eval_count)) return false;
        } else if (key == "eval_duration") {
            if (!cur.parse_int64(out.eval_duration)) return false;
        } else {
            if (!cur.skip_value()) return false;
        }

        if (cur.consume('}')) {
            return true;
        }
        if (!cur.consume(',')) {
            return false;
        }
    }
}

void emit_line(
    std::string_view line,
    ollamac_ndjson_callback_t callback,
    void *user_data
) {
    while (!line.empty() && (line.back() == '\r' || line.back() == ' ' || line.back() == '\t')) {
        line.remove_suffix(1);
    }
    while (!line.empty() && (line.front() == ' ' || line.front() == '\t')) {
        line.remove_prefix(1);
    }
    if (line.empty()) {
        return;
    }

    ParsedLine parsed;
    if (!parse_ndjson_object(line, parsed)) {
        ollamac_ndjson_event_t ev{};
        ev.kind = OLLAMAC_EVENT_ERROR;
        ev.error = "Malformed JSON line in Ollama stream";
        callback(&ev, user_data);
        return;
    }

    ollamac_ndjson_event_t ev{};
    ev.content = parsed.content.c_str();
    ev.thinking = parsed.thinking.c_str();
    ev.done_reason = parsed.done_reason.c_str();
    ev.status = parsed.status.c_str();
    ev.digest = parsed.digest.c_str();
    ev.error = parsed.error.c_str();
    ev.done = parsed.done ? 1 : 0;
    ev.total = parsed.total;
    ev.completed = parsed.completed;
    ev.eval_count = parsed.eval_count;
    ev.eval_duration = parsed.eval_duration;

    if (parsed.has_error) {
        ev.kind = OLLAMAC_EVENT_ERROR;
    } else if (parsed.has_status && !parsed.has_message && !parsed.has_done) {
        ev.kind = OLLAMAC_EVENT_PULL_PROGRESS;
    } else {
        ev.kind = OLLAMAC_EVENT_CHAT_DELTA;
    }

    callback(&ev, user_data);
}

} // namespace

extern "C" ollamac_ndjson_parser_t *ollamac_ndjson_create(void) {
    return new (std::nothrow) ollamac_ndjson_parser();
}

extern "C" void ollamac_ndjson_destroy(ollamac_ndjson_parser_t *parser) {
    delete parser;
}

extern "C" void ollamac_ndjson_reset(ollamac_ndjson_parser_t *parser) {
    if (parser) {
        parser->line_buf.clear();
    }
}

extern "C" int ollamac_ndjson_feed(
    ollamac_ndjson_parser_t *parser,
    const char *bytes,
    size_t len,
    ollamac_ndjson_callback_t callback,
    void *user_data
) {
    if (!parser || !callback) {
        return -1;
    }
    if (len == 0) {
        return 0;
    }
    if (!bytes) {
        return -1;
    }

    std::string_view chunk(bytes, len);
    size_t start = 0;

    while (start < chunk.size()) {
        size_t nl = chunk.find('\n', start);
        if (nl == std::string_view::npos) {
            parser->line_buf.append(chunk.substr(start));
            break;
        }
        if (parser->line_buf.empty()) {
            emit_line(chunk.substr(start, nl - start), callback, user_data);
        } else {
            parser->line_buf.append(chunk.substr(start, nl - start));
            emit_line(parser->line_buf, callback, user_data);
            parser->line_buf.clear();
        }
        start = nl + 1;
    }

    return 0;
}

extern "C" int ollamac_ndjson_finish(
    ollamac_ndjson_parser_t *parser,
    ollamac_ndjson_callback_t callback,
    void *user_data
) {
    if (!parser || !callback) {
        return -1;
    }
    if (!parser->line_buf.empty()) {
        emit_line(parser->line_buf, callback, user_data);
        parser->line_buf.clear();
    }
    return 0;
}
