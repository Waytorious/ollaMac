#ifndef COLLAMA_STORE_H
#define COLLAMA_STORE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Returns the linked SQLite library version string.
const char *ollamac_store_sqlite_version(void);

typedef struct ollamac_store ollamac_store_t;

typedef struct {
    char *id;
    char *title;
    char *model_name;
    char *last_preview;
    char *mode;
    char *workspace_path;
    char *approval_mode;
    int pinned;
    int64_t created_at;
    int64_t updated_at;
} ollamac_conversation_t;

typedef struct {
    char *id;
    char *conversation_id;
    char *role;
    char *content;
    char *thinking;
    char *model_name;
    char *reply_to_message_id;
    char *reply_quote;
    char *web_sources_json;
    char *tool_calls_json;
    char *tool_name;
    char *tool_events_json;
    int64_t created_at;
    int64_t sequence;
} ollamac_message_t;

typedef struct {
    char *id;
    char *conversation_id;
    char *message_id;
    char *rel_path;
    char *backup_path;
    int existed;
    int64_t original_size;
    int64_t created_at;
} ollamac_file_checkpoint_t;

typedef struct {
    char *id;
    char *message_id;
    char *kind;
    char *filename;
    char *mime_type;
    char *storage_path;
    char *extracted_text;
    int64_t byte_size;
    int64_t duration_ms;
    int width;
    int height;
} ollamac_attachment_t;

typedef struct {
    char *conversation_id;
    char *message_id;
    char *conversation_title;
    char *snippet;
    int64_t updated_at;
} ollamac_search_hit_t;

typedef struct {
    char *model_name;
    char *digest;
    char *parameter_size;
    char *quantization;
    int supports_vision;
    int supports_thinking;
    int supports_tools;
    int is_embedding_only;
    int64_t context_length;
    int64_t updated_at;
} ollamac_model_cap_t;

/// Opens or initializes the SQLite database at `db_path` (supports ":memory:").
/// Returns NULL on error and populates `err_buf` if provided.
ollamac_store_t *ollamac_store_open(const char *db_path, char *err_buf, size_t err_size);

/// Closes and frees the store handle.
void ollamac_store_close(ollamac_store_t *store);

/* --- Conversations --- */

int ollamac_store_upsert_conversation(ollamac_store_t *store, const ollamac_conversation_t *conv);

/// Updates selective fields on an existing conversation.
/// Pass NULL for any string field to leave unchanged, and -1 for `pinned_or_neg1` to leave unchanged.
int ollamac_store_update_conversation(
    ollamac_store_t *store,
    const char *id,
    const char *title_or_null,
    const char *model_or_null,
    int pinned_or_neg1,
    const char *preview_or_null,
    int64_t updated_at
);

/// Updates selective workspace fields on an existing conversation.
/// Pass NULL for any string field to leave unchanged.
int ollamac_store_update_conversation_workspace(
    ollamac_store_t *store,
    const char *id,
    const char *mode_or_null,
    const char *workspace_path_or_null,
    const char *approval_mode_or_null,
    int64_t updated_at
);

int ollamac_store_delete_conversation(ollamac_store_t *store, const char *id);

int ollamac_store_list_conversations(
    ollamac_store_t *store,
    ollamac_conversation_t **out_items,
    size_t *out_count
);

void ollamac_store_free_conversations(ollamac_conversation_t *items, size_t count);

/* --- Messages --- */

int ollamac_store_insert_message(ollamac_store_t *store, const ollamac_message_t *msg);

int ollamac_store_update_message_content(
    ollamac_store_t *store,
    const char *id,
    const char *content,
    const char *thinking,
    int64_t updated_at
);

int ollamac_store_update_message_web_sources(
    ollamac_store_t *store,
    const char *id,
    const char *web_sources_json
);

int ollamac_store_update_message_tool_state(
    ollamac_store_t *store,
    const char *id,
    const char *tool_calls_json_or_null,
    const char *tool_name_or_null,
    const char *tool_events_json_or_null
);

int ollamac_store_delete_message(ollamac_store_t *store, const char *id);

int ollamac_store_list_messages(
    ollamac_store_t *store,
    const char *conversation_id,
    ollamac_message_t **out_items,
    size_t *out_count
);

void ollamac_store_free_messages(ollamac_message_t *items, size_t count);

/* --- Attachments --- */

int ollamac_store_insert_attachment(ollamac_store_t *store, const ollamac_attachment_t *att);

int ollamac_store_list_attachments_for_conversation(
    ollamac_store_t *store,
    const char *conversation_id,
    ollamac_attachment_t **out_items,
    size_t *out_count
);

void ollamac_store_free_attachments(ollamac_attachment_t *items, size_t count);

/* --- Search --- */

int ollamac_store_search(
    ollamac_store_t *store,
    const char *query,
    int limit,
    ollamac_search_hit_t **out_hits,
    size_t *out_count
);

void ollamac_store_free_search_hits(ollamac_search_hit_t *hits, size_t count);

/* --- File Checkpoints --- */

int ollamac_store_insert_checkpoint(ollamac_store_t *store, const ollamac_file_checkpoint_t *cp);

int ollamac_store_list_checkpoints_for_conversation(
    ollamac_store_t *store,
    const char *conversation_id,
    ollamac_file_checkpoint_t **out_items,
    size_t *out_count
);

int ollamac_store_list_checkpoints_for_message(
    ollamac_store_t *store,
    const char *conversation_id,
    const char *message_id,
    ollamac_file_checkpoint_t **out_items,
    size_t *out_count
);

int ollamac_store_delete_checkpoint(ollamac_store_t *store, const char *id);

void ollamac_store_free_checkpoints(ollamac_file_checkpoint_t *items, size_t count);

/* --- Model Capabilities Cache --- */

int ollamac_store_upsert_model_cap(ollamac_store_t *store, const ollamac_model_cap_t *cap);

/// Returns 0 if found (populating `out_cap`), 1 if not found, or -1 on error.
int ollamac_store_get_model_cap(
    ollamac_store_t *store,
    const char *model_name,
    ollamac_model_cap_t *out_cap
);

int ollamac_store_delete_model_cap(ollamac_store_t *store, const char *model_name);

void ollamac_store_free_model_cap(ollamac_model_cap_t *cap);

#ifdef __cplusplus
}
#endif

#endif /* COLLAMA_STORE_H */
