#include "CoreStream.h"

#include <cctype>
#include <cstdint>
#include <new>
#include <string>
#include <string_view>
#include <vector>

namespace {

struct MdBlock {
    uint64_t id = 0;
    uint32_t version = 1;
    ollamac_md_block_kind_t kind = OLLAMAC_MD_PARAGRAPH;
    int heading_level = 0;
    bool is_closed = false;
    std::string language;
    std::string text;
};

constexpr std::string_view kOpenThinkTag = "<think>";
constexpr std::string_view kCloseThinkTag = "</think>";

bool is_horizontal_rule_line(std::string_view line) {
    size_t i = 0;
    while (i < line.size() && line[i] == ' ') {
        if (i >= 3) return false;
        i++;
    }
    if (i >= line.size()) return false;
    char marker = line[i];
    if (marker != '-' && marker != '*' && marker != '_') {
        return false;
    }
    int count = 0;
    for (; i < line.size(); i++) {
        char c = line[i];
        if (c == marker) {
            count++;
        } else if (c != ' ' && c != '\t') {
            return false;
        }
    }
    return count >= 3;
}

bool parse_fence_open(std::string_view line, char &out_char, size_t &out_len, std::string &out_lang) {
    size_t i = 0;
    while (i < line.size() && line[i] == ' ' && i < 3) {
        i++;
    }
    if (i >= line.size()) return false;
    char ch = line[i];
    if (ch != '`' && ch != '~') return false;
    size_t start = i;
    while (i < line.size() && line[i] == ch) {
        i++;
    }
    size_t len = i - start;
    if (len < 3) return false;

    std::string_view rest = line.substr(i);
    if (ch == '`' && rest.find('`') != std::string_view::npos) {
        return false;
    }

    while (!rest.empty() && (rest.front() == ' ' || rest.front() == '\t')) {
        rest.remove_prefix(1);
    }
    while (!rest.empty() && (rest.back() == ' ' || rest.back() == '\t')) {
        rest.remove_suffix(1);
    }

    out_char = ch;
    out_len = len;
    out_lang.assign(rest);
    return true;
}

bool is_fence_close(std::string_view line, char fence_char, size_t min_len) {
    size_t i = 0;
    while (i < line.size() && line[i] == ' ' && i < 3) {
        i++;
    }
    size_t count = 0;
    while (i < line.size() && line[i] == fence_char) {
        count++;
        i++;
    }
    if (count < min_len) {
        return false;
    }
    while (i < line.size()) {
        if (line[i] != ' ' && line[i] != '\t') {
            return false;
        }
        i++;
    }
    return true;
}

bool parse_atx_heading(std::string_view line, int &out_level, std::string_view &out_text) {
    size_t i = 0;
    while (i < line.size() && line[i] == ' ' && i < 3) {
        i++;
    }
    int level = 0;
    while (i < line.size() && line[i] == '#' && level < 7) {
        level++;
        i++;
    }
    if (level < 1 || level > 6) {
        return false;
    }
    if (i < line.size() && line[i] != ' ' && line[i] != '\t') {
        return false;
    }
    while (i < line.size() && (line[i] == ' ' || line[i] == '\t')) {
        i++;
    }
    std::string_view body = line.substr(i);
    while (!body.empty() && (body.back() == ' ' || body.back() == '\t')) {
        body.remove_suffix(1);
    }
    out_level = level;
    out_text = body;
    return true;
}

bool parse_blockquote(std::string_view line, std::string_view &out_text) {
    size_t i = 0;
    while (i < line.size() && line[i] == ' ' && i < 3) {
        i++;
    }
    if (i >= line.size() || line[i] != '>') {
        return false;
    }
    i++;
    if (i < line.size() && line[i] == ' ') {
        i++;
    }
    out_text = line.substr(i);
    return true;
}

bool parse_bullet_list(std::string_view line) {
    size_t i = 0;
    while (i < line.size() && line[i] == ' ' && i < 3) {
        i++;
    }
    if (i + 1 >= line.size()) return false;
    char marker = line[i];
    if (marker != '-' && marker != '*' && marker != '+') {
        return false;
    }
    return line[i + 1] == ' ' || line[i + 1] == '\t';
}

bool parse_ordered_list(std::string_view line) {
    size_t i = 0;
    while (i < line.size() && line[i] == ' ' && i < 3) {
        i++;
    }
    size_t digits = 0;
    while (i < line.size() && std::isdigit(static_cast<unsigned char>(line[i])) && digits < 9) {
        digits++;
        i++;
    }
    if (digits == 0 || i + 1 >= line.size()) {
        return false;
    }
    if (line[i] != '.' && line[i] != ')') {
        return false;
    }
    return line[i + 1] == ' ' || line[i + 1] == '\t';
}

bool is_blank_line(std::string_view line) {
    for (char c : line) {
        if (c != ' ' && c != '\t' && c != '\r') {
            return false;
        }
    }
    return true;
}

std::string_view trim_ascii_ws(std::string_view sv) {
    while (!sv.empty() && (sv.front() == ' ' || sv.front() == '\t' || sv.front() == '\r')) {
        sv.remove_prefix(1);
    }
    while (!sv.empty() && (sv.back() == ' ' || sv.back() == '\t' || sv.back() == '\r')) {
        sv.remove_suffix(1);
    }
    return sv;
}

bool parse_math_single_line(std::string_view line, std::string_view &out_body) {
    size_t i = 0;
    while (i < line.size() && line[i] == ' ' && i < 3) {
        i++;
    }
    std::string_view rest = trim_ascii_ws(line.substr(i));
    if (rest.size() >= 4 && rest.substr(0, 2) == "$$" && rest.substr(rest.size() - 2) == "$$") {
        std::string_view inner = trim_ascii_ws(rest.substr(2, rest.size() - 4));
        if (!inner.empty()) {
            out_body = inner;
            return true;
        }
    }
    if (rest.size() >= 4 && rest.substr(0, 2) == "\\[" && rest.substr(rest.size() - 2) == "\\]") {
        std::string_view inner = trim_ascii_ws(rest.substr(2, rest.size() - 4));
        if (!inner.empty()) {
            out_body = inner;
            return true;
        }
    }
    return false;
}

bool parse_math_open(std::string_view line, int &out_kind, std::string_view &out_first_line) {
    size_t i = 0;
    while (i < line.size() && line[i] == ' ' && i < 3) {
        i++;
    }
    std::string_view rest = line.substr(i);
    if (rest.size() >= 2 && rest[0] == '$' && rest[1] == '$') {
        out_kind = 1;
        out_first_line = trim_ascii_ws(rest.substr(2));
        return true;
    }
    if (rest.size() >= 2 && rest[0] == '\\' && rest[1] == '[') {
        out_kind = 2;
        out_first_line = trim_ascii_ws(rest.substr(2));
        return true;
    }
    return false;
}

bool is_math_close(std::string_view line, int delim_kind, std::string_view &out_before) {
    std::string_view trimmed = trim_ascii_ws(line);
    std::string_view closing = (delim_kind == 1) ? std::string_view("$$") : std::string_view("\\]");
    if (trimmed.size() < closing.size()) {
        return false;
    }
    if (trimmed.substr(trimmed.size() - closing.size()) == closing) {
        out_before = trim_ascii_ws(trimmed.substr(0, trimmed.size() - closing.size()));
        return true;
    }
    return false;
}

} // namespace

struct ollamac_md_lexer {
    std::vector<MdBlock> blocks;
    uint64_t next_id = 1;
    bool open_block = false;
    bool in_fence = false;
    char fence_char = '`';
    size_t fence_len = 3;
    bool in_math_block = false;
    int math_delim_kind = 0;

    // Live line state for markdown body
    std::string line_buf;
    size_t live_block_index = static_cast<size_t>(-1);
    size_t live_text_base_len = 0;

    // Thinking tag state
    bool in_think_tag = false;
    bool open_native_thinking = false;
    std::string pending_tag;

    void finalize_open_block() {
        if (!open_block || blocks.empty()) {
            open_block = false;
            live_block_index = static_cast<size_t>(-1);
            live_text_base_len = 0;
            return;
        }
        MdBlock &blk = blocks.back();
        if (!blk.is_closed) {
            blk.is_closed = true;
            blk.version++;
        }
        open_block = false;
        in_fence = false;
        in_math_block = false;
        math_delim_kind = 0;
        open_native_thinking = false;
        live_block_index = static_cast<size_t>(-1);
        live_text_base_len = 0;
    }

    size_t start_block(ollamac_md_block_kind_t kind, int heading_level = 0, std::string lang = {}) {
        finalize_open_block();
        MdBlock blk;
        blk.id = next_id++;
        blk.version = 1;
        blk.kind = kind;
        blk.heading_level = heading_level;
        blk.is_closed = false;
        blk.language = std::move(lang);
        blocks.push_back(std::move(blk));
        open_block = true;
        return blocks.size() - 1;
    }

    void append_thinking_raw(std::string_view sv) {
        if (sv.empty()) return;
        if (!open_block || blocks.empty() || blocks.back().kind != OLLAMAC_MD_THINKING || blocks.back().is_closed) {
            start_block(OLLAMAC_MD_THINKING);
        }
        MdBlock &blk = blocks.back();
        blk.text.append(sv);
        blk.version++;
    }

    void close_thinking_if_open() {
        if (open_block && !blocks.empty() && blocks.back().kind == OLLAMAC_MD_THINKING) {
            finalize_open_block();
        }
    }

    void update_live_line() {
        if (line_buf.empty()) {
            return;
        }
        std::string_view line(line_buf);
        if (!line.empty() && line.back() == '\r') {
            line.remove_suffix(1);
        }

        if (in_fence && open_block && !blocks.empty() && blocks.back().kind == OLLAMAC_MD_CODE_BLOCK) {
            // While streaming inside a fenced code block, avoid flashing a potential closing fence prematurely,
            // otherwise show live code line immediately.
            MdBlock &blk = blocks.back();
            if (live_block_index != blocks.size() - 1) {
                live_block_index = blocks.size() - 1;
                live_text_base_len = blk.text.size();
            }
            if (!is_fence_close(line, fence_char, fence_len)) {
                blk.text.resize(live_text_base_len);
                if (live_text_base_len > 0) {
                    blk.text.push_back('\n');
                }
                blk.text.append(line);
                blk.version++;
            }
            return;
        }

        if (in_math_block && open_block && !blocks.empty() && blocks.back().kind == OLLAMAC_MD_MATH_BLOCK) {
            MdBlock &blk = blocks.back();
            if (live_block_index != blocks.size() - 1) {
                live_block_index = blocks.size() - 1;
                live_text_base_len = blk.text.size();
            }
            std::string_view before_close;
            if (is_math_close(line, math_delim_kind, before_close)) {
                blk.text.resize(live_text_base_len);
                if (!before_close.empty()) {
                    if (live_text_base_len > 0) {
                        blk.text.push_back('\n');
                    }
                    blk.text.append(before_close);
                }
                blk.version++;
            } else {
                blk.text.resize(live_text_base_len);
                if (live_text_base_len > 0) {
                    blk.text.push_back('\n');
                }
                blk.text.append(line);
                blk.version++;
            }
            return;
        }

        if (is_blank_line(line)) {
            return;
        }

        int h_level = 0;
        std::string_view h_body;
        std::string_view bq_body;
        std::string_view math_body;
        int m_kind = 0;
        char f_ch = '`';
        size_t f_len = 3;
        std::string f_lang;

        ollamac_md_block_kind_t desired_kind = OLLAMAC_MD_PARAGRAPH;
        std::string_view display_text = line;
        std::string desired_lang;

        if (parse_fence_open(line, f_ch, f_len, f_lang)) {
            desired_kind = OLLAMAC_MD_CODE_BLOCK;
            display_text = "";
            desired_lang = std::move(f_lang);
        } else if (parse_math_single_line(line, math_body)) {
            desired_kind = OLLAMAC_MD_MATH_BLOCK;
            display_text = math_body;
        } else if (parse_math_open(line, m_kind, math_body)) {
            desired_kind = OLLAMAC_MD_MATH_BLOCK;
            display_text = math_body;
        } else if (is_horizontal_rule_line(line)) {
            desired_kind = OLLAMAC_MD_HORIZONTAL_RULE;
            display_text = "---";
        } else if (parse_atx_heading(line, h_level, h_body)) {
            desired_kind = OLLAMAC_MD_HEADING;
            display_text = h_body;
        } else if (parse_blockquote(line, bq_body)) {
            desired_kind = OLLAMAC_MD_BLOCKQUOTE;
            display_text = bq_body;
        } else if (parse_bullet_list(line)) {
            desired_kind = OLLAMAC_MD_BULLET_LIST;
        } else if (parse_ordered_list(line)) {
            desired_kind = OLLAMAC_MD_ORDERED_LIST;
        }

        // Can this live line attach to the currently open block?
        bool can_attach = open_block && !blocks.empty() && !blocks.back().is_closed &&
                          (blocks.back().kind == desired_kind) &&
                          (desired_kind == OLLAMAC_MD_PARAGRAPH ||
                           desired_kind == OLLAMAC_MD_BLOCKQUOTE ||
                           desired_kind == OLLAMAC_MD_BULLET_LIST ||
                           desired_kind == OLLAMAC_MD_ORDERED_LIST);

        if (live_block_index == static_cast<size_t>(-1)) {
            if (can_attach) {
                live_block_index = blocks.size() - 1;
                live_text_base_len = blocks.back().text.size();
            } else {
                live_block_index = start_block(desired_kind, h_level, desired_lang);
                live_text_base_len = 0;
            }
        } else {
            MdBlock &blk = blocks[live_block_index];
            if (blk.kind != desired_kind) {
                if (live_text_base_len == 0) {
                    blk.kind = desired_kind;
                    blk.heading_level = h_level;
                    blk.language = desired_lang;
                } else {
                    // Revert the partial line from the previous block and split into a new block.
                    blk.text.resize(live_text_base_len);
                    blk.version++;
                    live_block_index = start_block(desired_kind, h_level, desired_lang);
                    live_text_base_len = 0;
                }
            } else if (desired_kind == OLLAMAC_MD_HEADING) {
                blk.heading_level = h_level;
            } else if (desired_kind == OLLAMAC_MD_CODE_BLOCK) {
                blk.language = desired_lang;
            }
        }

        MdBlock &target = blocks[live_block_index];
        target.text.resize(live_text_base_len);
        if (desired_kind != OLLAMAC_MD_CODE_BLOCK) {
            if (live_text_base_len > 0 && !display_text.empty()) {
                target.text.push_back('\n');
            }
            target.text.append(display_text);
        }
        target.version++;
    }

    void commit_complete_line() {
        std::string_view line(line_buf);
        if (!line.empty() && line.back() == '\r') {
            line.remove_suffix(1);
        }

        // First update live state with the full line content before newline.
        if (in_fence && open_block && !blocks.empty() && blocks.back().kind == OLLAMAC_MD_CODE_BLOCK) {
            if (is_fence_close(line, fence_char, fence_len)) {
                MdBlock &blk = blocks.back();
                if (live_block_index == blocks.size() - 1) {
                    blk.text.resize(live_text_base_len);
                }
                finalize_open_block();
            } else {
                MdBlock &blk = blocks.back();
                if (live_block_index != blocks.size() - 1) {
                    live_block_index = blocks.size() - 1;
                    live_text_base_len = blk.text.size();
                }
                blk.text.resize(live_text_base_len);
                if (live_text_base_len > 0) {
                    blk.text.push_back('\n');
                }
                blk.text.append(line);
                blk.version++;
                live_block_index = static_cast<size_t>(-1);
                live_text_base_len = 0;
            }
            line_buf.clear();
            return;
        }

        if (in_math_block && open_block && !blocks.empty() && blocks.back().kind == OLLAMAC_MD_MATH_BLOCK) {
            std::string_view before_close;
            MdBlock &blk = blocks.back();
            if (live_block_index != blocks.size() - 1) {
                live_block_index = blocks.size() - 1;
                live_text_base_len = blk.text.size();
            }
            if (is_math_close(line, math_delim_kind, before_close)) {
                blk.text.resize(live_text_base_len);
                if (!before_close.empty()) {
                    if (live_text_base_len > 0) {
                        blk.text.push_back('\n');
                    }
                    blk.text.append(before_close);
                    blk.version++;
                }
                finalize_open_block();
            } else {
                blk.text.resize(live_text_base_len);
                if (live_text_base_len > 0) {
                    blk.text.push_back('\n');
                }
                blk.text.append(line);
                blk.version++;
                live_block_index = static_cast<size_t>(-1);
                live_text_base_len = 0;
            }
            line_buf.clear();
            return;
        }

        if (is_blank_line(line)) {
            if (open_block && !blocks.empty() && blocks.back().kind != OLLAMAC_MD_CODE_BLOCK && blocks.back().kind != OLLAMAC_MD_MATH_BLOCK) {
                finalize_open_block();
            }
            line_buf.clear();
            return;
        }

        update_live_line();

        char f_ch = '`';
        size_t f_len = 3;
        std::string f_lang;
        if (!blocks.empty() && blocks.back().kind == OLLAMAC_MD_CODE_BLOCK &&
            parse_fence_open(line, f_ch, f_len, f_lang)) {
            in_fence = true;
            fence_char = f_ch;
            fence_len = f_len;
            blocks.back().language = std::move(f_lang);
            blocks.back().version++;
            live_block_index = static_cast<size_t>(-1);
            live_text_base_len = 0;
            line_buf.clear();
            return;
        }

        std::string_view m_body;
        int m_kind = 0;
        if (!blocks.empty() && blocks.back().kind == OLLAMAC_MD_MATH_BLOCK) {
            if (parse_math_single_line(line, m_body)) {
                finalize_open_block();
                line_buf.clear();
                return;
            } else if (parse_math_open(line, m_kind, m_body)) {
                in_math_block = true;
                math_delim_kind = m_kind;
                live_block_index = static_cast<size_t>(-1);
                live_text_base_len = 0;
                line_buf.clear();
                return;
            }
        }

        if (!blocks.empty() &&
            (blocks.back().kind == OLLAMAC_MD_HEADING ||
             blocks.back().kind == OLLAMAC_MD_HORIZONTAL_RULE)) {
            finalize_open_block();
        } else {
            live_block_index = static_cast<size_t>(-1);
            live_text_base_len = 0;
        }
        line_buf.clear();
    }

    void append_body_chars(std::string_view sv) {
        if (sv.empty()) return;
        if (open_native_thinking) {
            finalize_open_block();
        }
        for (char c : sv) {
            if (c == '\n') {
                commit_complete_line();
            } else {
                line_buf.push_back(c);
            }
        }
        if (!line_buf.empty()) {
            update_live_line();
        }
    }

    void emit_routed(std::string_view sv) {
        if (in_think_tag) {
            append_thinking_raw(sv);
        } else {
            append_body_chars(sv);
        }
    }

    void feed_with_think_tags(std::string_view sv) {
        size_t i = 0;
        while (i < sv.size()) {
            std::string_view target = in_think_tag ? kCloseThinkTag : kOpenThinkTag;
            if (!pending_tag.empty()) {
                pending_tag.push_back(sv[i++]);
                if (target.rfind(pending_tag, 0) == 0) {
                    if (pending_tag.size() == target.size()) {
                        pending_tag.clear();
                        if (!in_think_tag) {
                            // Entering <think>
                            if (!line_buf.empty()) {
                                commit_complete_line();
                            } else {
                                finalize_open_block();
                            }
                            in_think_tag = true;
                        } else {
                            // Leaving </think>
                            close_thinking_if_open();
                            in_think_tag = false;
                        }
                    }
                } else {
                    // Pending prefix didn't match; flush all except re-checking last char if it's '<'.
                    char last = pending_tag.back();
                    if (last == '<') {
                        std::string prefix = pending_tag.substr(0, pending_tag.size() - 1);
                        pending_tag.assign(1, '<');
                        emit_routed(prefix);
                    } else {
                        std::string flushed = std::move(pending_tag);
                        pending_tag.clear();
                        emit_routed(flushed);
                    }
                }
                continue;
            }

            size_t lt = sv.find('<', i);
            if (lt == std::string_view::npos) {
                emit_routed(sv.substr(i));
                break;
            }
            if (lt > i) {
                emit_routed(sv.substr(i, lt - i));
            }
            pending_tag.assign(1, '<');
            i = lt + 1;
        }
    }
};

extern "C" ollamac_md_lexer_t *ollamac_md_create(void) {
    return new (std::nothrow) ollamac_md_lexer();
}

extern "C" void ollamac_md_destroy(ollamac_md_lexer_t *lexer) {
    delete lexer;
}

extern "C" void ollamac_md_reset(ollamac_md_lexer_t *lexer) {
    if (!lexer) return;
    lexer->blocks.clear();
    lexer->next_id = 1;
    lexer->open_block = false;
    lexer->in_fence = false;
    lexer->fence_char = '`';
    lexer->fence_len = 3;
    lexer->in_math_block = false;
    lexer->math_delim_kind = 0;
    lexer->line_buf.clear();
    lexer->live_block_index = static_cast<size_t>(-1);
    lexer->live_text_base_len = 0;
    lexer->in_think_tag = false;
    lexer->open_native_thinking = false;
    lexer->pending_tag.clear();
}

extern "C" void ollamac_md_append(ollamac_md_lexer_t *lexer, const char *bytes, size_t len) {
    if (!lexer || !bytes || len == 0) return;
    lexer->feed_with_think_tags(std::string_view(bytes, len));
}

extern "C" void ollamac_md_append_thinking(ollamac_md_lexer_t *lexer, const char *bytes, size_t len) {
    if (!lexer || !bytes || len == 0) return;
    if (!lexer->line_buf.empty()) {
        lexer->commit_complete_line();
    }
    lexer->open_native_thinking = true;
    lexer->append_thinking_raw(std::string_view(bytes, len));
}

extern "C" void ollamac_md_finish(ollamac_md_lexer_t *lexer) {
    if (!lexer) return;
    if (!lexer->pending_tag.empty()) {
        std::string flushed = std::move(lexer->pending_tag);
        lexer->pending_tag.clear();
        lexer->emit_routed(flushed);
    }
    if (!lexer->line_buf.empty()) {
        lexer->commit_complete_line();
    }
    lexer->finalize_open_block();
    lexer->in_think_tag = false;
}

extern "C" size_t ollamac_md_block_count(const ollamac_md_lexer_t *lexer) {
    return lexer ? lexer->blocks.size() : 0;
}

extern "C" int ollamac_md_get_block(
    const ollamac_md_lexer_t *lexer,
    size_t index,
    ollamac_md_block_t *out_block
) {
    if (!lexer || !out_block || index >= lexer->blocks.size()) {
        return -1;
    }
    const MdBlock &blk = lexer->blocks[index];
    out_block->id = blk.id;
    out_block->version = blk.version;
    out_block->kind = blk.kind;
    out_block->heading_level = blk.heading_level;
    out_block->is_closed = blk.is_closed ? 1 : 0;
    out_block->language = blk.language.c_str();
    out_block->text = blk.text.c_str();
    out_block->text_len = blk.text.size();
    return 0;
}
