#ifndef CORE_STREAM_H
#define CORE_STREAM_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Returns the ABI version of the CoreStream C++ engine.
int ollamac_core_stream_abi_version(void);

/// Returns the C++ standard macro value used to compile CoreStream.
size_t ollamac_core_stream_cpp_standard(void);

/* --- Fast Base64 --- */

/// Returns the exact Base64 character length (excluding NUL terminator) for `input_len` bytes.
size_t ollamac_base64_encoded_size(size_t input_len);

/// Encodes `input_len` bytes into `output` (writing a trailing NUL if `output_cap >= encoded_size + 1`).
/// Returns the number of Base64 characters written (excluding NUL), or 0 on insufficient `output_cap` when `input_len > 0`.
size_t ollamac_base64_encode(const uint8_t *input, size_t input_len, char *output, size_t output_cap);

/// Decodes Base64 `input` (ignoring ASCII whitespace) into `output`.
/// Returns 0 on success and writes byte count to `out_written`, or -1 on invalid input / insufficient capacity.
int ollamac_base64_decode(
    const char *input,
    size_t input_len,
    uint8_t *output,
    size_t output_cap,
    size_t *out_written
);

/* --- Incremental NDJSON Stream Parser --- */

typedef enum {
    OLLAMAC_EVENT_CHAT_DELTA = 1,
    OLLAMAC_EVENT_PULL_PROGRESS = 2,
    OLLAMAC_EVENT_ERROR = 3
} ollamac_ndjson_event_kind_t;

typedef struct {
    ollamac_ndjson_event_kind_t kind;
    const char *content;
    const char *thinking;
    const char *done_reason;
    const char *status;
    const char *digest;
    const char *error;
    int done;
    int64_t total;
    int64_t completed;
    int64_t eval_count;
    int64_t eval_duration;
} ollamac_ndjson_event_t;

typedef void (*ollamac_ndjson_callback_t)(const ollamac_ndjson_event_t *event, void *user_data);

typedef struct ollamac_ndjson_parser ollamac_ndjson_parser_t;

ollamac_ndjson_parser_t *ollamac_ndjson_create(void);
void ollamac_ndjson_destroy(ollamac_ndjson_parser_t *parser);
void ollamac_ndjson_reset(ollamac_ndjson_parser_t *parser);

int ollamac_ndjson_feed(
    ollamac_ndjson_parser_t *parser,
    const char *bytes,
    size_t len,
    ollamac_ndjson_callback_t callback,
    void *user_data
);

int ollamac_ndjson_finish(
    ollamac_ndjson_parser_t *parser,
    ollamac_ndjson_callback_t callback,
    void *user_data
);

/* --- Incremental Markdown + Thinking Lexer --- */

typedef enum {
    OLLAMAC_MD_PARAGRAPH = 1,
    OLLAMAC_MD_HEADING = 2,
    OLLAMAC_MD_CODE_BLOCK = 3,
    OLLAMAC_MD_BLOCKQUOTE = 4,
    OLLAMAC_MD_BULLET_LIST = 5,
    OLLAMAC_MD_ORDERED_LIST = 6,
    OLLAMAC_MD_HORIZONTAL_RULE = 7,
    OLLAMAC_MD_THINKING = 8,
    OLLAMAC_MD_MATH_BLOCK = 9
} ollamac_md_block_kind_t;

typedef struct {
    uint64_t id;
    uint32_t version;
    ollamac_md_block_kind_t kind;
    int heading_level;
    int is_closed;
    const char *language;
    const char *text;
    size_t text_len;
} ollamac_md_block_t;

typedef struct ollamac_md_lexer ollamac_md_lexer_t;

ollamac_md_lexer_t *ollamac_md_create(void);
void ollamac_md_destroy(ollamac_md_lexer_t *lexer);
void ollamac_md_reset(ollamac_md_lexer_t *lexer);

void ollamac_md_append(ollamac_md_lexer_t *lexer, const char *bytes, size_t len);
void ollamac_md_append_thinking(ollamac_md_lexer_t *lexer, const char *bytes, size_t len);
void ollamac_md_finish(ollamac_md_lexer_t *lexer);

size_t ollamac_md_block_count(const ollamac_md_lexer_t *lexer);

/// Populates `out_block` with views into the lexer's internal block storage.
/// Pointers remain valid until the next mutating call on `lexer`.
/// Returns 0 on success, -1 if `index` is out of bounds.
int ollamac_md_get_block(const ollamac_md_lexer_t *lexer, size_t index, ollamac_md_block_t *out_block);

#ifdef __cplusplus
}
#endif

#endif /* CORE_STREAM_H */
