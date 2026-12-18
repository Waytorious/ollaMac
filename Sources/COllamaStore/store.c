#include "COllamaStore.h"

#include <ctype.h>
#include <pthread.h>
#include <sqlite3.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

struct ollamac_store {
    pthread_mutex_t mu;
    sqlite3 *db;
};

const char *ollamac_store_sqlite_version(void) {
    return sqlite3_libversion();
}

static void write_err(char *err_buf, size_t err_size, const char *msg) {
    if (err_buf && err_size > 0) {
        snprintf(err_buf, err_size, "%s", msg ? msg : "unknown sqlite error");
    }
}

static char *dup_cstr_or_empty(const char *s) {
    return strdup(s ? s : "");
}

static char *dup_col_text(sqlite3_stmt *stmt, int col) {
    const unsigned char *txt = sqlite3_column_text(stmt, col);
    return dup_cstr_or_empty((const char *)txt);
}

static const char *nonnull_str(const char *s) {
    return s ? s : "";
}

static int exec_sql(sqlite3 *db, const char *sql, char *err_buf, size_t err_size) {
    char *sql_err = NULL;
    int rc = sqlite3_exec(db, sql, NULL, NULL, &sql_err);
    if (rc != SQLITE_OK) {
        write_err(err_buf, err_size, sql_err ? sql_err : sqlite3_errmsg(db));
        sqlite3_free(sql_err);
        return -1;
    }
    return 0;
}

static int begin_tx(sqlite3 *db) {
    return exec_sql(db, "BEGIN IMMEDIATE TRANSACTION;", NULL, 0);
}

static int commit_tx(sqlite3 *db) {
    return exec_sql(db, "COMMIT;", NULL, 0);
}

static void rollback_tx(sqlite3 *db) {
    exec_sql(db, "ROLLBACK;", NULL, 0);
}

static const char *skip_leading_think_tag(const char *src) {
    if (!src) return "";
    const char *p = src;
    while (*p == ' ' || *p == '\t' || *p == '\n' || *p == '\r') p++;
    if (strncmp(p, "<think>", 7) == 0) {
        const char *close = strstr(p + 7, "</think>");
        if (close) {
            close += 8;
            while (*close == ' ' || *close == '\t' || *close == '\n' || *close == '\r') close++;
            if (*close != '\0') {
                return close;
            }
        }
    }
    return src;
}

/// Normalizes multiline content/thinking into a compact single-line preview capped at 220 bytes
/// (skipping leading <think> blocks and trimming safely on UTF-8 codepoint boundaries).
static void make_preview(const char *content, const char *thinking, char *out_buf, size_t out_size) {
    if (!out_buf || out_size == 0) {
        return;
    }
    const char *src = (content && content[0] != '\0')
        ? skip_leading_think_tag(content)
        : nonnull_str(thinking);
    size_t max_chars = out_size - 1;
    if (max_chars > 220) {
        max_chars = 220;
    }

    size_t i = 0;
    size_t j = 0;
    int last_was_space = 1;
    while (src[i] != '\0' && j < max_chars) {
        unsigned char c = (unsigned char)src[i];
        if (c == '\n' || c == '\r' || c == '\t' || c == ' ') {
            if (!last_was_space) {
                out_buf[j++] = ' ';
                last_was_space = 1;
            }
            i++;
        } else {
            out_buf[j++] = (char)c;
            last_was_space = 0;
            i++;
        }
    }
    while (j > 0 && out_buf[j - 1] == ' ') {
        j--;
    }
    /* Back up if we split a multi-byte UTF-8 sequence. */
    while (j > 0 && (((unsigned char)out_buf[j - 1] & 0xC0) == 0x80)) {
        j--;
    }
    if (j > 0) {
        unsigned char lead = (unsigned char)out_buf[j - 1];
        size_t expected = 1;
        if ((lead & 0xE0) == 0xC0) expected = 2;
        else if ((lead & 0xF0) == 0xE0) expected = 3;
        else if ((lead & 0xF8) == 0xF0) expected = 4;
        if (expected > 1) {
            j--;
        }
    }
    out_buf[j] = '\0';
}

static int ensure_table_column(
    sqlite3 *db,
    const char *table_name,
    const char *col_name,
    const char *col_def,
    char *err_buf,
    size_t err_size
) {
    char pragma_sql[128];
    snprintf(pragma_sql, sizeof(pragma_sql), "PRAGMA table_info(%s);", table_name);
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(db, pragma_sql, -1, &stmt, NULL) != SQLITE_OK) {
        write_err(err_buf, err_size, sqlite3_errmsg(db));
        return -1;
    }
    int found = 0;
    while (sqlite3_step(stmt) == SQLITE_ROW) {
        const unsigned char *name = sqlite3_column_text(stmt, 1);
        if (name && strcmp((const char *)name, col_name) == 0) {
            found = 1;
            break;
        }
    }
    sqlite3_finalize(stmt);
    if (found) {
        return 0;
    }
    char sql[256];
    snprintf(sql, sizeof(sql), "ALTER TABLE %s ADD COLUMN %s %s;", table_name, col_name, col_def);
    return exec_sql(db, sql, err_buf, err_size);
}

static int init_schema(sqlite3 *db, char *err_buf, size_t err_size) {
    if (exec_sql(db, "PRAGMA foreign_keys = ON;", err_buf, err_size) != 0) return -1;
    if (exec_sql(db, "PRAGMA busy_timeout = 5000;", err_buf, err_size) != 0) return -1;
    if (exec_sql(db, "PRAGMA journal_mode = WAL;", err_buf, err_size) != 0) return -1;
    if (exec_sql(db, "PRAGMA synchronous = NORMAL;", err_buf, err_size) != 0) return -1;

    static const char *kSchemaSQL =
        "CREATE TABLE IF NOT EXISTS conversations ("
        "    id TEXT PRIMARY KEY,"
        "    title TEXT NOT NULL,"
        "    model_name TEXT NOT NULL,"
        "    pinned INTEGER NOT NULL DEFAULT 0,"
        "    created_at INTEGER NOT NULL,"
        "    updated_at INTEGER NOT NULL,"
        "    last_preview TEXT NOT NULL DEFAULT ''"
        ");"
        "CREATE TABLE IF NOT EXISTS messages ("
        "    id TEXT PRIMARY KEY,"
        "    conversation_id TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,"
        "    role TEXT NOT NULL,"
        "    content TEXT NOT NULL DEFAULT '',"
        "    thinking TEXT NOT NULL DEFAULT '',"
        "    model_name TEXT NOT NULL DEFAULT '',"
        "    reply_to_message_id TEXT NOT NULL DEFAULT '',"
        "    reply_quote TEXT NOT NULL DEFAULT '',"
        "    created_at INTEGER NOT NULL,"
        "    sequence INTEGER NOT NULL"
        ");"
        "CREATE INDEX IF NOT EXISTS idx_messages_conv_seq ON messages(conversation_id, sequence, created_at);"
        "CREATE TABLE IF NOT EXISTS attachments ("
        "    id TEXT PRIMARY KEY,"
        "    message_id TEXT NOT NULL REFERENCES messages(id) ON DELETE CASCADE,"
        "    kind TEXT NOT NULL,"
        "    filename TEXT NOT NULL,"
        "    mime_type TEXT NOT NULL,"
        "    storage_path TEXT NOT NULL,"
        "    extracted_text TEXT NOT NULL DEFAULT '',"
        "    byte_size INTEGER NOT NULL DEFAULT 0,"
        "    width INTEGER NOT NULL DEFAULT 0,"
        "    height INTEGER NOT NULL DEFAULT 0,"
        "    duration_ms INTEGER NOT NULL DEFAULT 0"
        ");"
        "CREATE INDEX IF NOT EXISTS idx_attachments_msg ON attachments(message_id);"
        "CREATE TABLE IF NOT EXISTS model_capabilities ("
        "    model_name TEXT PRIMARY KEY,"
        "    digest TEXT NOT NULL,"
        "    supports_vision INTEGER NOT NULL DEFAULT 0,"
        "    supports_thinking INTEGER NOT NULL DEFAULT 0,"
        "    supports_tools INTEGER NOT NULL DEFAULT 0,"
        "    is_embedding_only INTEGER NOT NULL DEFAULT 0,"
        "    context_length INTEGER NOT NULL DEFAULT 0,"
        "    parameter_size TEXT NOT NULL DEFAULT '',"
        "    quantization TEXT NOT NULL DEFAULT '',"
        "    updated_at INTEGER NOT NULL"
        ");"
        "CREATE TABLE IF NOT EXISTS file_checkpoints ("
        "    id TEXT PRIMARY KEY,"
        "    conversation_id TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,"
        "    message_id TEXT NOT NULL,"
        "    rel_path TEXT NOT NULL,"
        "    existed INTEGER NOT NULL DEFAULT 0,"
        "    backup_path TEXT NOT NULL DEFAULT '',"
        "    original_size INTEGER NOT NULL DEFAULT 0,"
        "    created_at INTEGER NOT NULL"
        ");"
        "CREATE INDEX IF NOT EXISTS idx_checkpoints_conv_msg ON file_checkpoints(conversation_id, message_id, created_at);"
        "CREATE VIRTUAL TABLE IF NOT EXISTS messages_fts USING fts5("
        "    message_id UNINDEXED,"
        "    conversation_id UNINDEXED,"
        "    content,"
        "    tokenize='unicode61'"
        ");";

    if (exec_sql(db, kSchemaSQL, err_buf, err_size) != 0) return -1;
    if (ensure_table_column(db, "conversations", "mode", "TEXT NOT NULL DEFAULT 'chat'", err_buf, err_size) != 0) return -1;
    if (ensure_table_column(db, "conversations", "workspace_path", "TEXT NOT NULL DEFAULT ''", err_buf, err_size) != 0) return -1;
    if (ensure_table_column(db, "conversations", "approval_mode", "TEXT NOT NULL DEFAULT 'safe'", err_buf, err_size) != 0) return -1;
    if (ensure_table_column(db, "messages", "reply_to_message_id", "TEXT NOT NULL DEFAULT ''", err_buf, err_size) != 0) return -1;
    if (ensure_table_column(db, "messages", "reply_quote", "TEXT NOT NULL DEFAULT ''", err_buf, err_size) != 0) return -1;
    if (ensure_table_column(db, "messages", "web_sources_json", "TEXT NOT NULL DEFAULT ''", err_buf, err_size) != 0) return -1;
    if (ensure_table_column(db, "messages", "tool_calls_json", "TEXT NOT NULL DEFAULT ''", err_buf, err_size) != 0) return -1;
    if (ensure_table_column(db, "messages", "tool_name", "TEXT NOT NULL DEFAULT ''", err_buf, err_size) != 0) return -1;
    if (ensure_table_column(db, "messages", "tool_events_json", "TEXT NOT NULL DEFAULT ''", err_buf, err_size) != 0) return -1;
    return exec_sql(db, "PRAGMA user_version = 4;", err_buf, err_size);
}

ollamac_store_t *ollamac_store_open(const char *db_path, char *err_buf, size_t err_size) {
    if (!db_path || db_path[0] == '\0') {
        write_err(err_buf, err_size, "database path is empty");
        return NULL;
    }

    sqlite3 *db = NULL;
    int flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX;
    if (sqlite3_open_v2(db_path, &db, flags, NULL) != SQLITE_OK) {
        write_err(err_buf, err_size, db ? sqlite3_errmsg(db) : "failed to open sqlite3 database");
        if (db) {
            sqlite3_close(db);
        }
        return NULL;
    }

    if (init_schema(db, err_buf, err_size) != 0) {
        sqlite3_close(db);
        return NULL;
    }

    ollamac_store_t *store = (ollamac_store_t *)calloc(1, sizeof(ollamac_store_t));
    if (!store) {
        sqlite3_close(db);
        write_err(err_buf, err_size, "out of memory");
        return NULL;
    }

    pthread_mutex_init(&store->mu, NULL);
    store->db = db;
    return store;
}

void ollamac_store_close(ollamac_store_t *store) {
    if (!store) {
        return;
    }
    pthread_mutex_lock(&store->mu);
    if (store->db) {
        sqlite3_close(store->db);
        store->db = NULL;
    }
    pthread_mutex_unlock(&store->mu);
    pthread_mutex_destroy(&store->mu);
    free(store);
}

/* --- Conversations --- */

int ollamac_store_upsert_conversation(ollamac_store_t *store, const ollamac_conversation_t *conv) {
    if (!store || !conv || !conv->id || conv->id[0] == '\0') {
        return -1;
    }

    static const char *sql =
        "INSERT INTO conversations (id, title, model_name, pinned, created_at, updated_at, last_preview, mode, workspace_path, approval_mode) "
        "VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10) "
        "ON CONFLICT(id) DO UPDATE SET "
        "    title = excluded.title,"
        "    model_name = excluded.model_name,"
        "    pinned = excluded.pinned,"
        "    updated_at = excluded.updated_at,"
        "    last_preview = excluded.last_preview,"
        "    mode = excluded.mode,"
        "    workspace_path = excluded.workspace_path,"
        "    approval_mode = excluded.approval_mode;";

    pthread_mutex_lock(&store->mu);
    sqlite3_stmt *stmt = NULL;
    int rc = sqlite3_prepare_v2(store->db, sql, -1, &stmt, NULL);
    if (rc != SQLITE_OK) {
        pthread_mutex_unlock(&store->mu);
        return -1;
    }

    const char *mode = (conv->mode && conv->mode[0] != '\0') ? conv->mode : "chat";
    const char *approval = (conv->approval_mode && conv->approval_mode[0] != '\0') ? conv->approval_mode : "safe";

    sqlite3_bind_text(stmt, 1, conv->id, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 2, nonnull_str(conv->title), -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 3, nonnull_str(conv->model_name), -1, SQLITE_TRANSIENT);
    sqlite3_bind_int(stmt, 4, conv->pinned ? 1 : 0);
    sqlite3_bind_int64(stmt, 5, conv->created_at);
    sqlite3_bind_int64(stmt, 6, conv->updated_at);
    sqlite3_bind_text(stmt, 7, nonnull_str(conv->last_preview), -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 8, mode, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 9, nonnull_str(conv->workspace_path), -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 10, approval, -1, SQLITE_TRANSIENT);

    rc = sqlite3_step(stmt);
    sqlite3_finalize(stmt);
    pthread_mutex_unlock(&store->mu);
    return rc == SQLITE_DONE ? 0 : -1;
}

int ollamac_store_update_conversation(
    ollamac_store_t *store,
    const char *id,
    const char *title_or_null,
    const char *model_or_null,
    int pinned_or_neg1,
    const char *preview_or_null,
    int64_t updated_at
) {
    if (!store || !id || id[0] == '\0') {
        return -1;
    }

    static const char *sql =
        "UPDATE conversations SET "
        "    title = COALESCE(?2, title),"
        "    model_name = COALESCE(?3, model_name),"
        "    pinned = CASE WHEN ?4 >= 0 THEN ?4 ELSE pinned END,"
        "    last_preview = COALESCE(?5, last_preview),"
        "    updated_at = CASE WHEN ?6 > 0 THEN ?6 ELSE updated_at END "
        "WHERE id = ?1;";

    pthread_mutex_lock(&store->mu);
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(store->db, sql, -1, &stmt, NULL) != SQLITE_OK) {
        pthread_mutex_unlock(&store->mu);
        return -1;
    }

    sqlite3_bind_text(stmt, 1, id, -1, SQLITE_TRANSIENT);
    if (title_or_null) {
        sqlite3_bind_text(stmt, 2, title_or_null, -1, SQLITE_TRANSIENT);
    } else {
        sqlite3_bind_null(stmt, 2);
    }
    if (model_or_null) {
        sqlite3_bind_text(stmt, 3, model_or_null, -1, SQLITE_TRANSIENT);
    } else {
        sqlite3_bind_null(stmt, 3);
    }
    sqlite3_bind_int(stmt, 4, pinned_or_neg1 >= 0 ? (pinned_or_neg1 ? 1 : 0) : -1);
    if (preview_or_null) {
        sqlite3_bind_text(stmt, 5, preview_or_null, -1, SQLITE_TRANSIENT);
    } else {
        sqlite3_bind_null(stmt, 5);
    }
    sqlite3_bind_int64(stmt, 6, updated_at);

    int rc = sqlite3_step(stmt);
    sqlite3_finalize(stmt);
    pthread_mutex_unlock(&store->mu);
    return rc == SQLITE_DONE ? 0 : -1;
}

int ollamac_store_update_conversation_workspace(
    ollamac_store_t *store,
    const char *id,
    const char *mode_or_null,
    const char *workspace_path_or_null,
    const char *approval_mode_or_null,
    int64_t updated_at
) {
    if (!store || !id || id[0] == '\0') {
        return -1;
    }

    static const char *sql =
        "UPDATE conversations SET "
        "    mode = COALESCE(?2, mode),"
        "    workspace_path = COALESCE(?3, workspace_path),"
        "    approval_mode = COALESCE(?4, approval_mode),"
        "    updated_at = CASE WHEN ?5 > 0 THEN ?5 ELSE updated_at END "
        "WHERE id = ?1;";

    pthread_mutex_lock(&store->mu);
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(store->db, sql, -1, &stmt, NULL) != SQLITE_OK) {
        pthread_mutex_unlock(&store->mu);
        return -1;
    }
    sqlite3_bind_text(stmt, 1, id, -1, SQLITE_TRANSIENT);
    if (mode_or_null) {
        sqlite3_bind_text(stmt, 2, mode_or_null, -1, SQLITE_TRANSIENT);
    } else {
        sqlite3_bind_null(stmt, 2);
    }
    if (workspace_path_or_null) {
        sqlite3_bind_text(stmt, 3, workspace_path_or_null, -1, SQLITE_TRANSIENT);
    } else {
        sqlite3_bind_null(stmt, 3);
    }
    if (approval_mode_or_null) {
        sqlite3_bind_text(stmt, 4, approval_mode_or_null, -1, SQLITE_TRANSIENT);
    } else {
        sqlite3_bind_null(stmt, 4);
    }
    sqlite3_bind_int64(stmt, 5, updated_at);

    int rc = sqlite3_step(stmt);
    sqlite3_finalize(stmt);
    pthread_mutex_unlock(&store->mu);
    return rc == SQLITE_DONE ? 0 : -1;
}

int ollamac_store_delete_conversation(ollamac_store_t *store, const char *id) {
    if (!store || !id || id[0] == '\0') {
        return -1;
    }

    pthread_mutex_lock(&store->mu);
    if (begin_tx(store->db) != 0) {
        pthread_mutex_unlock(&store->mu);
        return -1;
    }

    sqlite3_stmt *stmt_fts = NULL;
    if (sqlite3_prepare_v2(store->db, "DELETE FROM messages_fts WHERE conversation_id = ?1;", -1, &stmt_fts, NULL) != SQLITE_OK) {
        rollback_tx(store->db);
        pthread_mutex_unlock(&store->mu);
        return -1;
    }
    sqlite3_bind_text(stmt_fts, 1, id, -1, SQLITE_TRANSIENT);
    int rc = sqlite3_step(stmt_fts);
    sqlite3_finalize(stmt_fts);
    if (rc != SQLITE_DONE) {
        rollback_tx(store->db);
        pthread_mutex_unlock(&store->mu);
        return -1;
    }

    sqlite3_stmt *stmt_conv = NULL;
    if (sqlite3_prepare_v2(store->db, "DELETE FROM conversations WHERE id = ?1;", -1, &stmt_conv, NULL) != SQLITE_OK) {
        rollback_tx(store->db);
        pthread_mutex_unlock(&store->mu);
        return -1;
    }
    sqlite3_bind_text(stmt_conv, 1, id, -1, SQLITE_TRANSIENT);
    rc = sqlite3_step(stmt_conv);
    sqlite3_finalize(stmt_conv);
    if (rc != SQLITE_DONE) {
        rollback_tx(store->db);
        pthread_mutex_unlock(&store->mu);
        return -1;
    }

    int commit_rc = commit_tx(store->db);
    pthread_mutex_unlock(&store->mu);
    return commit_rc;
}

int ollamac_store_list_conversations(
    ollamac_store_t *store,
    ollamac_conversation_t **out_items,
    size_t *out_count
) {
    if (!store || !out_items || !out_count) {
        return -1;
    }
    *out_items = NULL;
    *out_count = 0;

    static const char *sql =
        "SELECT id, title, model_name, pinned, created_at, updated_at, last_preview, mode, workspace_path, approval_mode "
        "FROM conversations "
        "ORDER BY pinned DESC, updated_at DESC, created_at DESC;";

    pthread_mutex_lock(&store->mu);
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(store->db, sql, -1, &stmt, NULL) != SQLITE_OK) {
        pthread_mutex_unlock(&store->mu);
        return -1;
    }

    size_t cap = 0;
    size_t count = 0;
    ollamac_conversation_t *items = NULL;
    int rc;

    while ((rc = sqlite3_step(stmt)) == SQLITE_ROW) {
        if (count == cap) {
            size_t new_cap = cap ? cap * 2 : 16;
            ollamac_conversation_t *grown = (ollamac_conversation_t *)realloc(items, new_cap * sizeof(*items));
            if (!grown) {
                sqlite3_finalize(stmt);
                pthread_mutex_unlock(&store->mu);
                ollamac_store_free_conversations(items, count);
                return -1;
            }
            items = grown;
            cap = new_cap;
        }
        ollamac_conversation_t *c = &items[count++];
        c->id = dup_col_text(stmt, 0);
        c->title = dup_col_text(stmt, 1);
        c->model_name = dup_col_text(stmt, 2);
        c->pinned = sqlite3_column_int(stmt, 3) != 0 ? 1 : 0;
        c->created_at = sqlite3_column_int64(stmt, 4);
        c->updated_at = sqlite3_column_int64(stmt, 5);
        c->last_preview = dup_col_text(stmt, 6);
        c->mode = dup_col_text(stmt, 7);
        c->workspace_path = dup_col_text(stmt, 8);
        c->approval_mode = dup_col_text(stmt, 9);
    }

    sqlite3_finalize(stmt);
    pthread_mutex_unlock(&store->mu);

    if (rc != SQLITE_DONE) {
        ollamac_store_free_conversations(items, count);
        return -1;
    }

    *out_items = items;
    *out_count = count;
    return 0;
}

void ollamac_store_free_conversations(ollamac_conversation_t *items, size_t count) {
    if (!items) {
        return;
    }
    for (size_t i = 0; i < count; i++) {
        free(items[i].id);
        free(items[i].title);
        free(items[i].model_name);
        free(items[i].last_preview);
        free(items[i].mode);
        free(items[i].workspace_path);
        free(items[i].approval_mode);
    }
    free(items);
}

/* --- Messages --- */

static int sync_fts_for_message_locked(sqlite3 *db, const char *message_id, const char *conversation_id, const char *content) {
    sqlite3_stmt *del = NULL;
    if (sqlite3_prepare_v2(db, "DELETE FROM messages_fts WHERE message_id = ?1;", -1, &del, NULL) != SQLITE_OK) {
        return -1;
    }
    sqlite3_bind_text(del, 1, message_id, -1, SQLITE_TRANSIENT);
    int rc = sqlite3_step(del);
    sqlite3_finalize(del);
    if (rc != SQLITE_DONE) {
        return -1;
    }

    if (content && content[0] != '\0') {
        sqlite3_stmt *ins = NULL;
        if (sqlite3_prepare_v2(
                db,
                "INSERT INTO messages_fts (message_id, conversation_id, content) VALUES (?1, ?2, ?3);",
                -1,
                &ins,
                NULL
            ) != SQLITE_OK) {
            return -1;
        }
        sqlite3_bind_text(ins, 1, message_id, -1, SQLITE_TRANSIENT);
        sqlite3_bind_text(ins, 2, conversation_id, -1, SQLITE_TRANSIENT);
        sqlite3_bind_text(ins, 3, content, -1, SQLITE_TRANSIENT);
        rc = sqlite3_step(ins);
        sqlite3_finalize(ins);
        if (rc != SQLITE_DONE) {
            return -1;
        }
    }
    return 0;
}

int ollamac_store_insert_message(ollamac_store_t *store, const ollamac_message_t *msg) {
    if (!store || !msg || !msg->id || !msg->conversation_id) {
        return -1;
    }

    pthread_mutex_lock(&store->mu);
    if (begin_tx(store->db) != 0) {
        pthread_mutex_unlock(&store->mu);
        return -1;
    }

    static const char *ins_sql =
        "INSERT INTO messages (id, conversation_id, role, content, thinking, model_name, reply_to_message_id, reply_quote, web_sources_json, tool_calls_json, tool_name, tool_events_json, created_at, sequence) "
        "VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14);";

    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(store->db, ins_sql, -1, &stmt, NULL) != SQLITE_OK) {
        rollback_tx(store->db);
        pthread_mutex_unlock(&store->mu);
        return -1;
    }

    sqlite3_bind_text(stmt, 1, msg->id, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 2, msg->conversation_id, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 3, nonnull_str(msg->role), -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 4, nonnull_str(msg->content), -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 5, nonnull_str(msg->thinking), -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 6, nonnull_str(msg->model_name), -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 7, nonnull_str(msg->reply_to_message_id), -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 8, nonnull_str(msg->reply_quote), -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 9, nonnull_str(msg->web_sources_json), -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 10, nonnull_str(msg->tool_calls_json), -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 11, nonnull_str(msg->tool_name), -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 12, nonnull_str(msg->tool_events_json), -1, SQLITE_TRANSIENT);
    sqlite3_bind_int64(stmt, 13, msg->created_at);
    sqlite3_bind_int64(stmt, 14, msg->sequence);

    int rc = sqlite3_step(stmt);
    sqlite3_finalize(stmt);
    if (rc != SQLITE_DONE) {
        rollback_tx(store->db);
        pthread_mutex_unlock(&store->mu);
        return -1;
    }

    if (sync_fts_for_message_locked(store->db, msg->id, msg->conversation_id, msg->content) != 0) {
        rollback_tx(store->db);
        pthread_mutex_unlock(&store->mu);
        return -1;
    }

    char preview[256];
    make_preview(msg->content, msg->thinking, preview, sizeof(preview));

    static const char *upd_conv_sql =
        "UPDATE conversations SET "
        "    updated_at = MAX(updated_at, ?2),"
        "    last_preview = CASE WHEN ?3 != '' THEN ?3 ELSE last_preview END "
        "WHERE id = ?1;";

    sqlite3_stmt *upd = NULL;
    if (sqlite3_prepare_v2(store->db, upd_conv_sql, -1, &upd, NULL) != SQLITE_OK) {
        rollback_tx(store->db);
        pthread_mutex_unlock(&store->mu);
        return -1;
    }
    sqlite3_bind_text(upd, 1, msg->conversation_id, -1, SQLITE_TRANSIENT);
    sqlite3_bind_int64(upd, 2, msg->created_at);
    sqlite3_bind_text(upd, 3, preview, -1, SQLITE_TRANSIENT);
    rc = sqlite3_step(upd);
    sqlite3_finalize(upd);
    if (rc != SQLITE_DONE) {
        rollback_tx(store->db);
        pthread_mutex_unlock(&store->mu);
        return -1;
    }

    int commit_rc = commit_tx(store->db);
    pthread_mutex_unlock(&store->mu);
    return commit_rc;
}

int ollamac_store_update_message_content(
    ollamac_store_t *store,
    const char *id,
    const char *content,
    const char *thinking,
    int64_t updated_at
) {
    if (!store || !id || id[0] == '\0') {
        return -1;
    }

    pthread_mutex_lock(&store->mu);
    if (begin_tx(store->db) != 0) {
        pthread_mutex_unlock(&store->mu);
        return -1;
    }

    /* Fetch conversation_id & sequence to sync FTS and check if this is the latest message. */
    sqlite3_stmt *sel = NULL;
    if (sqlite3_prepare_v2(store->db, "SELECT conversation_id, sequence FROM messages WHERE id = ?1;", -1, &sel, NULL) != SQLITE_OK) {
        rollback_tx(store->db);
        pthread_mutex_unlock(&store->mu);
        return -1;
    }
    sqlite3_bind_text(sel, 1, id, -1, SQLITE_TRANSIENT);
    int step_rc = sqlite3_step(sel);
    if (step_rc != SQLITE_ROW) {
        sqlite3_finalize(sel);
        rollback_tx(store->db);
        pthread_mutex_unlock(&store->mu);
        return -1;
    }
    char *conv_id = dup_col_text(sel, 0);
    int64_t seq = sqlite3_column_int64(sel, 1);
    sqlite3_finalize(sel);

    sqlite3_stmt *upd = NULL;
    if (sqlite3_prepare_v2(
            store->db,
            "UPDATE messages SET content = ?2, thinking = ?3 WHERE id = ?1;",
            -1,
            &upd,
            NULL
        ) != SQLITE_OK) {
        free(conv_id);
        rollback_tx(store->db);
        pthread_mutex_unlock(&store->mu);
        return -1;
    }
    sqlite3_bind_text(upd, 1, id, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(upd, 2, nonnull_str(content), -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(upd, 3, nonnull_str(thinking), -1, SQLITE_TRANSIENT);
    int rc = sqlite3_step(upd);
    sqlite3_finalize(upd);
    if (rc != SQLITE_DONE) {
        free(conv_id);
        rollback_tx(store->db);
        pthread_mutex_unlock(&store->mu);
        return -1;
    }

    if (sync_fts_for_message_locked(store->db, id, conv_id, content) != 0) {
        free(conv_id);
        rollback_tx(store->db);
        pthread_mutex_unlock(&store->mu);
        return -1;
    }

    /* Update parent conversation's preview if no message has a higher sequence in this conversation. */
    sqlite3_stmt *max_stmt = NULL;
    int is_latest = 1;
    if (sqlite3_prepare_v2(
            store->db,
            "SELECT COALESCE(MAX(sequence), 0) FROM messages WHERE conversation_id = ?1;",
            -1,
            &max_stmt,
            NULL
        ) == SQLITE_OK) {
        sqlite3_bind_text(max_stmt, 1, conv_id, -1, SQLITE_TRANSIENT);
        if (sqlite3_step(max_stmt) == SQLITE_ROW) {
            is_latest = (seq >= sqlite3_column_int64(max_stmt, 0)) ? 1 : 0;
        }
        sqlite3_finalize(max_stmt);
    }

    if (is_latest) {
        char preview[256];
        make_preview(content, thinking, preview, sizeof(preview));
        sqlite3_stmt *conv_upd = NULL;
        if (sqlite3_prepare_v2(
                store->db,
                "UPDATE conversations SET "
                "    updated_at = MAX(updated_at, ?2),"
                "    last_preview = CASE WHEN ?3 != '' THEN ?3 ELSE last_preview END "
                "WHERE id = ?1;",
                -1,
                &conv_upd,
                NULL
            ) == SQLITE_OK) {
            sqlite3_bind_text(conv_upd, 1, conv_id, -1, SQLITE_TRANSIENT);
            sqlite3_bind_int64(conv_upd, 2, updated_at);
            sqlite3_bind_text(conv_upd, 3, preview, -1, SQLITE_TRANSIENT);
            sqlite3_step(conv_upd);
            sqlite3_finalize(conv_upd);
        }
    }

    free(conv_id);
    int commit_rc = commit_tx(store->db);
    pthread_mutex_unlock(&store->mu);
    return commit_rc;
}

int ollamac_store_update_message_web_sources(
    ollamac_store_t *store,
    const char *id,
    const char *web_sources_json
) {
    if (!store || !id || id[0] == '\0') {
        return -1;
    }
    pthread_mutex_lock(&store->mu);
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(
            store->db,
            "UPDATE messages SET web_sources_json = ?2 WHERE id = ?1;",
            -1,
            &stmt,
            NULL
        ) != SQLITE_OK) {
        pthread_mutex_unlock(&store->mu);
        return -1;
    }
    sqlite3_bind_text(stmt, 1, id, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 2, nonnull_str(web_sources_json), -1, SQLITE_TRANSIENT);
    int rc = sqlite3_step(stmt);
    sqlite3_finalize(stmt);
    pthread_mutex_unlock(&store->mu);
    return rc == SQLITE_DONE ? 0 : -1;
}

int ollamac_store_update_message_tool_state(
    ollamac_store_t *store,
    const char *id,
    const char *tool_calls_json_or_null,
    const char *tool_name_or_null,
    const char *tool_events_json_or_null
) {
    if (!store || !id || id[0] == '\0') {
        return -1;
    }
    static const char *sql =
        "UPDATE messages SET "
        "    tool_calls_json = COALESCE(?2, tool_calls_json),"
        "    tool_name = COALESCE(?3, tool_name),"
        "    tool_events_json = COALESCE(?4, tool_events_json) "
        "WHERE id = ?1;";

    pthread_mutex_lock(&store->mu);
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(store->db, sql, -1, &stmt, NULL) != SQLITE_OK) {
        pthread_mutex_unlock(&store->mu);
        return -1;
    }
    sqlite3_bind_text(stmt, 1, id, -1, SQLITE_TRANSIENT);
    if (tool_calls_json_or_null) {
        sqlite3_bind_text(stmt, 2, tool_calls_json_or_null, -1, SQLITE_TRANSIENT);
    } else {
        sqlite3_bind_null(stmt, 2);
    }
    if (tool_name_or_null) {
        sqlite3_bind_text(stmt, 3, tool_name_or_null, -1, SQLITE_TRANSIENT);
    } else {
        sqlite3_bind_null(stmt, 3);
    }
    if (tool_events_json_or_null) {
        sqlite3_bind_text(stmt, 4, tool_events_json_or_null, -1, SQLITE_TRANSIENT);
    } else {
        sqlite3_bind_null(stmt, 4);
    }
    int rc = sqlite3_step(stmt);
    sqlite3_finalize(stmt);
    pthread_mutex_unlock(&store->mu);
    return rc == SQLITE_DONE ? 0 : -1;
}

int ollamac_store_delete_message(ollamac_store_t *store, const char *id) {
    if (!store || !id || id[0] == '\0') {
        return -1;
    }

    pthread_mutex_lock(&store->mu);
    if (begin_tx(store->db) != 0) {
        pthread_mutex_unlock(&store->mu);
        return -1;
    }

    sqlite3_stmt *del_fts = NULL;
    if (sqlite3_prepare_v2(store->db, "DELETE FROM messages_fts WHERE message_id = ?1;", -1, &del_fts, NULL) != SQLITE_OK) {
        rollback_tx(store->db);
        pthread_mutex_unlock(&store->mu);
        return -1;
    }
    sqlite3_bind_text(del_fts, 1, id, -1, SQLITE_TRANSIENT);
    int rc = sqlite3_step(del_fts);
    sqlite3_finalize(del_fts);
    if (rc != SQLITE_DONE) {
        rollback_tx(store->db);
        pthread_mutex_unlock(&store->mu);
        return -1;
    }

    sqlite3_stmt *del_msg = NULL;
    if (sqlite3_prepare_v2(store->db, "DELETE FROM messages WHERE id = ?1;", -1, &del_msg, NULL) != SQLITE_OK) {
        rollback_tx(store->db);
        pthread_mutex_unlock(&store->mu);
        return -1;
    }
    sqlite3_bind_text(del_msg, 1, id, -1, SQLITE_TRANSIENT);
    rc = sqlite3_step(del_msg);
    sqlite3_finalize(del_msg);
    if (rc != SQLITE_DONE) {
        rollback_tx(store->db);
        pthread_mutex_unlock(&store->mu);
        return -1;
    }

    int commit_rc = commit_tx(store->db);
    pthread_mutex_unlock(&store->mu);
    return commit_rc;
}

int ollamac_store_list_messages(
    ollamac_store_t *store,
    const char *conversation_id,
    ollamac_message_t **out_items,
    size_t *out_count
) {
    if (!store || !conversation_id || !out_items || !out_count) {
        return -1;
    }
    *out_items = NULL;
    *out_count = 0;

    static const char *sql =
        "SELECT id, conversation_id, role, content, thinking, model_name, reply_to_message_id, reply_quote, web_sources_json, tool_calls_json, tool_name, tool_events_json, created_at, sequence "
        "FROM messages "
        "WHERE conversation_id = ?1 "
        "ORDER BY sequence ASC, created_at ASC;";

    pthread_mutex_lock(&store->mu);
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(store->db, sql, -1, &stmt, NULL) != SQLITE_OK) {
        pthread_mutex_unlock(&store->mu);
        return -1;
    }
    sqlite3_bind_text(stmt, 1, conversation_id, -1, SQLITE_TRANSIENT);

    size_t cap = 0;
    size_t count = 0;
    ollamac_message_t *items = NULL;
    int rc;

    while ((rc = sqlite3_step(stmt)) == SQLITE_ROW) {
        if (count == cap) {
            size_t new_cap = cap ? cap * 2 : 32;
            ollamac_message_t *grown = (ollamac_message_t *)realloc(items, new_cap * sizeof(*items));
            if (!grown) {
                sqlite3_finalize(stmt);
                pthread_mutex_unlock(&store->mu);
                ollamac_store_free_messages(items, count);
                return -1;
            }
            items = grown;
            cap = new_cap;
        }
        ollamac_message_t *m = &items[count++];
        m->id = dup_col_text(stmt, 0);
        m->conversation_id = dup_col_text(stmt, 1);
        m->role = dup_col_text(stmt, 2);
        m->content = dup_col_text(stmt, 3);
        m->thinking = dup_col_text(stmt, 4);
        m->model_name = dup_col_text(stmt, 5);
        m->reply_to_message_id = dup_col_text(stmt, 6);
        m->reply_quote = dup_col_text(stmt, 7);
        m->web_sources_json = dup_col_text(stmt, 8);
        m->tool_calls_json = dup_col_text(stmt, 9);
        m->tool_name = dup_col_text(stmt, 10);
        m->tool_events_json = dup_col_text(stmt, 11);
        m->created_at = sqlite3_column_int64(stmt, 12);
        m->sequence = sqlite3_column_int64(stmt, 13);
    }

    sqlite3_finalize(stmt);
    pthread_mutex_unlock(&store->mu);

    if (rc != SQLITE_DONE) {
        ollamac_store_free_messages(items, count);
        return -1;
    }

    *out_items = items;
    *out_count = count;
    return 0;
}

void ollamac_store_free_messages(ollamac_message_t *items, size_t count) {
    if (!items) {
        return;
    }
    for (size_t i = 0; i < count; i++) {
        free(items[i].id);
        free(items[i].conversation_id);
        free(items[i].role);
        free(items[i].content);
        free(items[i].thinking);
        free(items[i].model_name);
        free(items[i].reply_to_message_id);
        free(items[i].reply_quote);
        free(items[i].web_sources_json);
        free(items[i].tool_calls_json);
        free(items[i].tool_name);
        free(items[i].tool_events_json);
    }
    free(items);
}

/* --- File Checkpoints --- */

static int list_checkpoints_impl(
    ollamac_store_t *store,
    const char *conversation_id,
    const char *message_id_or_null,
    ollamac_file_checkpoint_t **out_items,
    size_t *out_count
) {
    if (!store || !conversation_id || !out_items || !out_count) {
        return -1;
    }
    *out_items = NULL;
    *out_count = 0;

    const char *sql = message_id_or_null
        ? "SELECT id, conversation_id, message_id, rel_path, backup_path, existed, original_size, created_at "
          "FROM file_checkpoints WHERE conversation_id = ?1 AND message_id = ?2 ORDER BY created_at DESC, rowid DESC;"
        : "SELECT id, conversation_id, message_id, rel_path, backup_path, existed, original_size, created_at "
          "FROM file_checkpoints WHERE conversation_id = ?1 ORDER BY created_at DESC, rowid DESC;";

    pthread_mutex_lock(&store->mu);
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(store->db, sql, -1, &stmt, NULL) != SQLITE_OK) {
        pthread_mutex_unlock(&store->mu);
        return -1;
    }
    sqlite3_bind_text(stmt, 1, conversation_id, -1, SQLITE_TRANSIENT);
    if (message_id_or_null) {
        sqlite3_bind_text(stmt, 2, message_id_or_null, -1, SQLITE_TRANSIENT);
    }

    size_t cap = 0;
    size_t count = 0;
    ollamac_file_checkpoint_t *items = NULL;
    int rc;

    while ((rc = sqlite3_step(stmt)) == SQLITE_ROW) {
        if (count == cap) {
            size_t new_cap = cap ? cap * 2 : 16;
            ollamac_file_checkpoint_t *grown = (ollamac_file_checkpoint_t *)realloc(items, new_cap * sizeof(*items));
            if (!grown) {
                sqlite3_finalize(stmt);
                pthread_mutex_unlock(&store->mu);
                ollamac_store_free_checkpoints(items, count);
                return -1;
            }
            items = grown;
            cap = new_cap;
        }
        ollamac_file_checkpoint_t *cp = &items[count++];
        cp->id = dup_col_text(stmt, 0);
        cp->conversation_id = dup_col_text(stmt, 1);
        cp->message_id = dup_col_text(stmt, 2);
        cp->rel_path = dup_col_text(stmt, 3);
        cp->backup_path = dup_col_text(stmt, 4);
        cp->existed = sqlite3_column_int(stmt, 5) != 0 ? 1 : 0;
        cp->original_size = sqlite3_column_int64(stmt, 6);
        cp->created_at = sqlite3_column_int64(stmt, 7);
    }

    sqlite3_finalize(stmt);
    pthread_mutex_unlock(&store->mu);

    if (rc != SQLITE_DONE) {
        ollamac_store_free_checkpoints(items, count);
        return -1;
    }
    *out_items = items;
    *out_count = count;
    return 0;
}

int ollamac_store_insert_checkpoint(ollamac_store_t *store, const ollamac_file_checkpoint_t *cp) {
    if (!store || !cp || !cp->id || cp->id[0] == '\0' || !cp->conversation_id || !cp->message_id) {
        return -1;
    }
    static const char *sql =
        "INSERT INTO file_checkpoints (id, conversation_id, message_id, rel_path, backup_path, existed, original_size, created_at) "
        "VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8);";

    pthread_mutex_lock(&store->mu);
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(store->db, sql, -1, &stmt, NULL) != SQLITE_OK) {
        pthread_mutex_unlock(&store->mu);
        return -1;
    }
    sqlite3_bind_text(stmt, 1, cp->id, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 2, cp->conversation_id, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 3, cp->message_id, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 4, nonnull_str(cp->rel_path), -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 5, nonnull_str(cp->backup_path), -1, SQLITE_TRANSIENT);
    sqlite3_bind_int(stmt, 6, cp->existed ? 1 : 0);
    sqlite3_bind_int64(stmt, 7, cp->original_size);
    sqlite3_bind_int64(stmt, 8, cp->created_at);

    int rc = sqlite3_step(stmt);
    sqlite3_finalize(stmt);
    pthread_mutex_unlock(&store->mu);
    return rc == SQLITE_DONE ? 0 : -1;
}

int ollamac_store_list_checkpoints_for_conversation(
    ollamac_store_t *store,
    const char *conversation_id,
    ollamac_file_checkpoint_t **out_items,
    size_t *out_count
) {
    return list_checkpoints_impl(store, conversation_id, NULL, out_items, out_count);
}

int ollamac_store_list_checkpoints_for_message(
    ollamac_store_t *store,
    const char *conversation_id,
    const char *message_id,
    ollamac_file_checkpoint_t **out_items,
    size_t *out_count
) {
    if (!message_id || message_id[0] == '\0') {
        return -1;
    }
    return list_checkpoints_impl(store, conversation_id, message_id, out_items, out_count);
}

int ollamac_store_delete_checkpoint(ollamac_store_t *store, const char *id) {
    if (!store || !id || id[0] == '\0') {
        return -1;
    }
    pthread_mutex_lock(&store->mu);
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(store->db, "DELETE FROM file_checkpoints WHERE id = ?1;", -1, &stmt, NULL) != SQLITE_OK) {
        pthread_mutex_unlock(&store->mu);
        return -1;
    }
    sqlite3_bind_text(stmt, 1, id, -1, SQLITE_TRANSIENT);
    int rc = sqlite3_step(stmt);
    sqlite3_finalize(stmt);
    pthread_mutex_unlock(&store->mu);
    return rc == SQLITE_DONE ? 0 : -1;
}

void ollamac_store_free_checkpoints(ollamac_file_checkpoint_t *items, size_t count) {
    if (!items) {
        return;
    }
    for (size_t i = 0; i < count; i++) {
        free(items[i].id);
        free(items[i].conversation_id);
        free(items[i].message_id);
        free(items[i].rel_path);
        free(items[i].backup_path);
    }
    free(items);
}

/* --- Attachments --- */

int ollamac_store_insert_attachment(ollamac_store_t *store, const ollamac_attachment_t *att) {
    if (!store || !att || !att->id || !att->message_id) {
        return -1;
    }

    static const char *sql =
        "INSERT INTO attachments (id, message_id, kind, filename, mime_type, storage_path, extracted_text, byte_size, width, height, duration_ms) "
        "VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11);";

    pthread_mutex_lock(&store->mu);
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(store->db, sql, -1, &stmt, NULL) != SQLITE_OK) {
        pthread_mutex_unlock(&store->mu);
        return -1;
    }

    sqlite3_bind_text(stmt, 1, att->id, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 2, att->message_id, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 3, nonnull_str(att->kind), -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 4, nonnull_str(att->filename), -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 5, nonnull_str(att->mime_type), -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 6, nonnull_str(att->storage_path), -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 7, nonnull_str(att->extracted_text), -1, SQLITE_TRANSIENT);
    sqlite3_bind_int64(stmt, 8, att->byte_size);
    sqlite3_bind_int(stmt, 9, att->width);
    sqlite3_bind_int(stmt, 10, att->height);
    sqlite3_bind_int64(stmt, 11, att->duration_ms);

    int rc = sqlite3_step(stmt);
    sqlite3_finalize(stmt);
    pthread_mutex_unlock(&store->mu);
    return rc == SQLITE_DONE ? 0 : -1;
}

int ollamac_store_list_attachments_for_conversation(
    ollamac_store_t *store,
    const char *conversation_id,
    ollamac_attachment_t **out_items,
    size_t *out_count
) {
    if (!store || !conversation_id || !out_items || !out_count) {
        return -1;
    }
    *out_items = NULL;
    *out_count = 0;

    static const char *sql =
        "SELECT a.id, a.message_id, a.kind, a.filename, a.mime_type, a.storage_path, "
        "       a.extracted_text, a.byte_size, a.width, a.height, a.duration_ms "
        "FROM attachments a "
        "INNER JOIN messages m ON a.message_id = m.id "
        "WHERE m.conversation_id = ?1 "
        "ORDER BY m.sequence ASC, a.rowid ASC;";

    pthread_mutex_lock(&store->mu);
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(store->db, sql, -1, &stmt, NULL) != SQLITE_OK) {
        pthread_mutex_unlock(&store->mu);
        return -1;
    }
    sqlite3_bind_text(stmt, 1, conversation_id, -1, SQLITE_TRANSIENT);

    size_t cap = 0;
    size_t count = 0;
    ollamac_attachment_t *items = NULL;
    int rc;

    while ((rc = sqlite3_step(stmt)) == SQLITE_ROW) {
        if (count == cap) {
            size_t new_cap = cap ? cap * 2 : 16;
            ollamac_attachment_t *grown = (ollamac_attachment_t *)realloc(items, new_cap * sizeof(*items));
            if (!grown) {
                sqlite3_finalize(stmt);
                pthread_mutex_unlock(&store->mu);
                ollamac_store_free_attachments(items, count);
                return -1;
            }
            items = grown;
            cap = new_cap;
        }
        ollamac_attachment_t *a = &items[count++];
        a->id = dup_col_text(stmt, 0);
        a->message_id = dup_col_text(stmt, 1);
        a->kind = dup_col_text(stmt, 2);
        a->filename = dup_col_text(stmt, 3);
        a->mime_type = dup_col_text(stmt, 4);
        a->storage_path = dup_col_text(stmt, 5);
        a->extracted_text = dup_col_text(stmt, 6);
        a->byte_size = sqlite3_column_int64(stmt, 7);
        a->width = sqlite3_column_int(stmt, 8);
        a->height = sqlite3_column_int(stmt, 9);
        a->duration_ms = sqlite3_column_int64(stmt, 10);
    }

    sqlite3_finalize(stmt);
    pthread_mutex_unlock(&store->mu);

    if (rc != SQLITE_DONE) {
        ollamac_store_free_attachments(items, count);
        return -1;
    }

    *out_items = items;
    *out_count = count;
    return 0;
}

void ollamac_store_free_attachments(ollamac_attachment_t *items, size_t count) {
    if (!items) {
        return;
    }
    for (size_t i = 0; i < count; i++) {
        free(items[i].id);
        free(items[i].message_id);
        free(items[i].kind);
        free(items[i].filename);
        free(items[i].mime_type);
        free(items[i].storage_path);
        free(items[i].extracted_text);
    }
    free(items);
}

/* --- Search --- */

/// Builds a safe FTS5 MATCH string from arbitrary user input by quoting each whitespace-delimited
/// token as `"<token>"*` (escaping embedded `"` as `""`). Returns NULL if no searchable token exists.
static char *build_safe_fts5_query(const char *raw_query) {
    if (!raw_query) {
        return NULL;
    }
    size_t raw_len = strlen(raw_query);
    if (raw_len == 0) {
        return NULL;
    }

    /* Worst case every char is `"` (2x) plus `"*" ` overhead per token. */
    size_t cap = raw_len * 4 + 16;
    char *out = (char *)malloc(cap);
    if (!out) {
        return NULL;
    }

    size_t pos = 0;
    size_t i = 0;
    int token_count = 0;

    while (i < raw_len) {
        while (i < raw_len && isspace((unsigned char)raw_query[i])) {
            i++;
        }
        if (i >= raw_len) {
            break;
        }
        size_t tok_start = i;
        while (i < raw_len && !isspace((unsigned char)raw_query[i])) {
            i++;
        }
        size_t tok_end = i;

        /* Skip tokens that have no alphanumeric characters when searching FTS5 unicode61,
           or keep quoted if they do — unicode61 strips punctuation, so a pure-punctuation
           token like "+++" would produce an empty phrase ""* which FTS5 rejects. */
        int has_word_char = 0;
        for (size_t k = tok_start; k < tok_end; k++) {
            unsigned char ch = (unsigned char)raw_query[k];
            if (isalnum(ch) || ch >= 0x80) {
                has_word_char = 1;
                break;
            }
        }
        if (!has_word_char) {
            continue;
        }

        if (token_count > 0) {
            out[pos++] = ' ';
        }
        out[pos++] = '"';
        for (size_t k = tok_start; k < tok_end; k++) {
            char ch = raw_query[k];
            if (ch == '"') {
                out[pos++] = '"';
                out[pos++] = '"';
            } else {
                out[pos++] = ch;
            }
        }
        out[pos++] = '"';
        out[pos++] = '*';
        token_count++;
    }

    if (token_count == 0) {
        free(out);
        return NULL;
    }
    out[pos] = '\0';
    return out;
}

static int hits_contains_conversation(const ollamac_search_hit_t *hits, size_t count, const char *conv_id) {
    for (size_t i = 0; i < count; i++) {
        if (hits[i].conversation_id && strcmp(hits[i].conversation_id, conv_id) == 0) {
            return 1;
        }
    }
    return 0;
}

static int append_hit(
    ollamac_search_hit_t **hits,
    size_t *count,
    size_t *cap,
    char *conv_id,
    char *msg_id,
    char *title,
    char *snippet,
    int64_t updated_at
) {
    if (*count == *cap) {
        size_t new_cap = *cap ? (*cap * 2) : 16;
        ollamac_search_hit_t *grown = (ollamac_search_hit_t *)realloc(*hits, new_cap * sizeof(**hits));
        if (!grown) {
            free(conv_id);
            free(msg_id);
            free(title);
            free(snippet);
            return -1;
        }
        *hits = grown;
        *cap = new_cap;
    }
    ollamac_search_hit_t *h = &(*hits)[(*count)++];
    h->conversation_id = conv_id;
    h->message_id = msg_id;
    h->conversation_title = title;
    h->snippet = snippet;
    h->updated_at = updated_at;
    return 0;
}

int ollamac_store_search(
    ollamac_store_t *store,
    const char *query,
    int limit,
    ollamac_search_hit_t **out_hits,
    size_t *out_count
) {
    if (!store || !out_hits || !out_count) {
        return -1;
    }
    *out_hits = NULL;
    *out_count = 0;

    if (!query || query[0] == '\0') {
        return 0;
    }
    if (limit <= 0) {
        limit = 50;
    }

    char *fts_query = build_safe_fts5_query(query);

    ollamac_search_hit_t *hits = NULL;
    size_t count = 0;
    size_t cap = 0;

    pthread_mutex_lock(&store->mu);

    /* 1. FTS5 search across message bodies (if query has word tokens). */
    if (fts_query) {
        static const char *fts_sql =
            "SELECT f.conversation_id, f.message_id, c.title, "
            "       snippet(messages_fts, 2, '[', ']', '...', 18), c.updated_at "
            "FROM messages_fts f "
            "INNER JOIN conversations c ON c.id = f.conversation_id "
            "WHERE messages_fts MATCH ?1 "
            "ORDER BY bm25(messages_fts), c.updated_at DESC "
            "LIMIT ?2;";

        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(store->db, fts_sql, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_text(stmt, 1, fts_query, -1, SQLITE_TRANSIENT);
            sqlite3_bind_int(stmt, 2, limit * 3);

            while (sqlite3_step(stmt) == SQLITE_ROW && count < (size_t)limit) {
                char *conv_id = dup_col_text(stmt, 0);
                if (hits_contains_conversation(hits, count, conv_id)) {
                    free(conv_id);
                    continue;
                }
                if (append_hit(
                        &hits,
                        &count,
                        &cap,
                        conv_id,
                        dup_col_text(stmt, 1),
                        dup_col_text(stmt, 2),
                        dup_col_text(stmt, 3),
                        sqlite3_column_int64(stmt, 4)
                    ) != 0) {
                    sqlite3_finalize(stmt);
                    free(fts_query);
                    pthread_mutex_unlock(&store->mu);
                    ollamac_store_free_search_hits(hits, count);
                    return -1;
                }
            }
            sqlite3_finalize(stmt);
        }
        free(fts_query);
    }

    /* 2. Conversation title + raw substring fallback (also catches symbols like "C++"!). */
    if (count < (size_t)limit) {
        static const char *title_sql =
            "SELECT id, title, last_preview, updated_at "
            "FROM conversations "
            "WHERE title LIKE '%' || ?1 || '%' COLLATE NOCASE "
            "ORDER BY pinned DESC, updated_at DESC "
            "LIMIT ?2;";

        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(store->db, title_sql, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_text(stmt, 1, query, -1, SQLITE_TRANSIENT);
            sqlite3_bind_int(stmt, 2, limit);

            while (sqlite3_step(stmt) == SQLITE_ROW && count < (size_t)limit) {
                char *conv_id = dup_col_text(stmt, 0);
                if (hits_contains_conversation(hits, count, conv_id)) {
                    free(conv_id);
                    continue;
                }
                if (append_hit(
                        &hits,
                        &count,
                        &cap,
                        conv_id,
                        dup_cstr_or_empty(""),
                        dup_col_text(stmt, 1),
                        dup_col_text(stmt, 2),
                        sqlite3_column_int64(stmt, 3)
                    ) != 0) {
                    sqlite3_finalize(stmt);
                    pthread_mutex_unlock(&store->mu);
                    ollamac_store_free_search_hits(hits, count);
                    return -1;
                }
            }
            sqlite3_finalize(stmt);
        }
    }

    /* 3. Raw LIKE fallback on message content when query had special punctuation (e.g. "C++"). */
    if (count < (size_t)limit) {
        static const char *like_sql =
            "SELECT m.conversation_id, m.id, c.title, m.content, c.updated_at "
            "FROM messages m "
            "INNER JOIN conversations c ON c.id = m.conversation_id "
            "WHERE m.content LIKE '%' || ?1 || '%' COLLATE NOCASE "
            "ORDER BY c.updated_at DESC, m.sequence DESC "
            "LIMIT ?2;";

        sqlite3_stmt *stmt = NULL;
        if (sqlite3_prepare_v2(store->db, like_sql, -1, &stmt, NULL) == SQLITE_OK) {
            sqlite3_bind_text(stmt, 1, query, -1, SQLITE_TRANSIENT);
            sqlite3_bind_int(stmt, 2, limit * 2);

            while (sqlite3_step(stmt) == SQLITE_ROW && count < (size_t)limit) {
                char *conv_id = dup_col_text(stmt, 0);
                if (hits_contains_conversation(hits, count, conv_id)) {
                    free(conv_id);
                    continue;
                }
                const char *full_content = (const char *)sqlite3_column_text(stmt, 3);
                char preview[256];
                make_preview(full_content, NULL, preview, sizeof(preview));
                if (append_hit(
                        &hits,
                        &count,
                        &cap,
                        conv_id,
                        dup_col_text(stmt, 1),
                        dup_col_text(stmt, 2),
                        dup_cstr_or_empty(preview),
                        sqlite3_column_int64(stmt, 4)
                    ) != 0) {
                    sqlite3_finalize(stmt);
                    pthread_mutex_unlock(&store->mu);
                    ollamac_store_free_search_hits(hits, count);
                    return -1;
                }
            }
            sqlite3_finalize(stmt);
        }
    }

    pthread_mutex_unlock(&store->mu);
    *out_hits = hits;
    *out_count = count;
    return 0;
}

void ollamac_store_free_search_hits(ollamac_search_hit_t *hits, size_t count) {
    if (!hits) {
        return;
    }
    for (size_t i = 0; i < count; i++) {
        free(hits[i].conversation_id);
        free(hits[i].message_id);
        free(hits[i].conversation_title);
        free(hits[i].snippet);
    }
    free(hits);
}

/* --- Model Capabilities Cache --- */

int ollamac_store_upsert_model_cap(ollamac_store_t *store, const ollamac_model_cap_t *cap) {
    if (!store || !cap || !cap->model_name || cap->model_name[0] == '\0') {
        return -1;
    }

    static const char *sql =
        "INSERT INTO model_capabilities "
        "    (model_name, digest, supports_vision, supports_thinking, supports_tools, is_embedding_only, context_length, parameter_size, quantization, updated_at) "
        "VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10) "
        "ON CONFLICT(model_name) DO UPDATE SET "
        "    digest = excluded.digest,"
        "    supports_vision = excluded.supports_vision,"
        "    supports_thinking = excluded.supports_thinking,"
        "    supports_tools = excluded.supports_tools,"
        "    is_embedding_only = excluded.is_embedding_only,"
        "    context_length = excluded.context_length,"
        "    parameter_size = excluded.parameter_size,"
        "    quantization = excluded.quantization,"
        "    updated_at = excluded.updated_at;";

    pthread_mutex_lock(&store->mu);
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(store->db, sql, -1, &stmt, NULL) != SQLITE_OK) {
        pthread_mutex_unlock(&store->mu);
        return -1;
    }

    sqlite3_bind_text(stmt, 1, cap->model_name, -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 2, nonnull_str(cap->digest), -1, SQLITE_TRANSIENT);
    sqlite3_bind_int(stmt, 3, cap->supports_vision ? 1 : 0);
    sqlite3_bind_int(stmt, 4, cap->supports_thinking ? 1 : 0);
    sqlite3_bind_int(stmt, 5, cap->supports_tools ? 1 : 0);
    sqlite3_bind_int(stmt, 6, cap->is_embedding_only ? 1 : 0);
    sqlite3_bind_int64(stmt, 7, cap->context_length);
    sqlite3_bind_text(stmt, 8, nonnull_str(cap->parameter_size), -1, SQLITE_TRANSIENT);
    sqlite3_bind_text(stmt, 9, nonnull_str(cap->quantization), -1, SQLITE_TRANSIENT);
    sqlite3_bind_int64(stmt, 10, cap->updated_at);

    int rc = sqlite3_step(stmt);
    sqlite3_finalize(stmt);
    pthread_mutex_unlock(&store->mu);
    return rc == SQLITE_DONE ? 0 : -1;
}

int ollamac_store_get_model_cap(
    ollamac_store_t *store,
    const char *model_name,
    ollamac_model_cap_t *out_cap
) {
    if (!store || !model_name || !out_cap) {
        return -1;
    }
    memset(out_cap, 0, sizeof(*out_cap));

    static const char *sql =
        "SELECT model_name, digest, supports_vision, supports_thinking, supports_tools, "
        "       is_embedding_only, context_length, parameter_size, quantization, updated_at "
        "FROM model_capabilities WHERE model_name = ?1;";

    pthread_mutex_lock(&store->mu);
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(store->db, sql, -1, &stmt, NULL) != SQLITE_OK) {
        pthread_mutex_unlock(&store->mu);
        return -1;
    }
    sqlite3_bind_text(stmt, 1, model_name, -1, SQLITE_TRANSIENT);

    int rc = sqlite3_step(stmt);
    if (rc == SQLITE_ROW) {
        out_cap->model_name = dup_col_text(stmt, 0);
        out_cap->digest = dup_col_text(stmt, 1);
        out_cap->supports_vision = sqlite3_column_int(stmt, 2) != 0 ? 1 : 0;
        out_cap->supports_thinking = sqlite3_column_int(stmt, 3) != 0 ? 1 : 0;
        out_cap->supports_tools = sqlite3_column_int(stmt, 4) != 0 ? 1 : 0;
        out_cap->is_embedding_only = sqlite3_column_int(stmt, 5) != 0 ? 1 : 0;
        out_cap->context_length = sqlite3_column_int64(stmt, 6);
        out_cap->parameter_size = dup_col_text(stmt, 7);
        out_cap->quantization = dup_col_text(stmt, 8);
        out_cap->updated_at = sqlite3_column_int64(stmt, 9);
        sqlite3_finalize(stmt);
        pthread_mutex_unlock(&store->mu);
        return 0;
    }

    sqlite3_finalize(stmt);
    pthread_mutex_unlock(&store->mu);
    return rc == SQLITE_DONE ? 1 : -1;
}

int ollamac_store_delete_model_cap(ollamac_store_t *store, const char *model_name) {
    if (!store || !model_name) {
        return -1;
    }

    pthread_mutex_lock(&store->mu);
    sqlite3_stmt *stmt = NULL;
    if (sqlite3_prepare_v2(store->db, "DELETE FROM model_capabilities WHERE model_name = ?1;", -1, &stmt, NULL) != SQLITE_OK) {
        pthread_mutex_unlock(&store->mu);
        return -1;
    }
    sqlite3_bind_text(stmt, 1, model_name, -1, SQLITE_TRANSIENT);
    int rc = sqlite3_step(stmt);
    sqlite3_finalize(stmt);
    pthread_mutex_unlock(&store->mu);
    return rc == SQLITE_DONE ? 0 : -1;
}

void ollamac_store_free_model_cap(ollamac_model_cap_t *cap) {
    if (!cap) {
        return;
    }
    free(cap->model_name);
    free(cap->digest);
    free(cap->parameter_size);
    free(cap->quantization);
    memset(cap, 0, sizeof(*cap));
}
