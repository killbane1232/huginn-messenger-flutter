#include <stdint.h>
#include <stdlib.h>

#if _WIN32
#define FFI_PLUGIN_EXPORT __declspec(dllexport)
#else
#define FFI_PLUGIN_EXPORT
#endif

// Messenger lifecycle
FFI_PLUGIN_EXPORT long messenger_create(const char* username, const char* muninn_addr, const char* db_path, const char* chunk_ttl);
FFI_PLUGIN_EXPORT void messenger_destroy(long handle);
FFI_PLUGIN_EXPORT long messenger_is_peer_online(long handle, const char* peer_id);

// Getters (return JSON strings, must be freed with messenger_free_string)
FFI_PLUGIN_EXPORT char* messenger_get_me(long handle);
FFI_PLUGIN_EXPORT char* messenger_get_peers(long handle);
FFI_PLUGIN_EXPORT char* messenger_get_hidden_chats(long handle);
FFI_PLUGIN_EXPORT char* messenger_search_peers(long handle, const char* query);
FFI_PLUGIN_EXPORT char* messenger_get_messages(long handle, const char* peer_id);
FFI_PLUGIN_EXPORT char* messenger_get_config(long handle);
FFI_PLUGIN_EXPORT char* messenger_get_downloads_dir(long handle);
FFI_PLUGIN_EXPORT char* messenger_get_file_path(long handle, const char* file_id);
FFI_PLUGIN_EXPORT char* messenger_get_file_downloads(long handle);

FFI_PLUGIN_EXPORT char* messenger_edit_message(long handle, const char* request);
FFI_PLUGIN_EXPORT char* messenger_send_message_json(long handle, const char* request);
FFI_PLUGIN_EXPORT char* messenger_send_callback(long handle, const char* message_id, int row, int column);

// Actions (return JSON: {"status":"ok"} or {"error":"..."})
FFI_PLUGIN_EXPORT char* messenger_delete_chat(long handle, const char* chat_id);
FFI_PLUGIN_EXPORT char* messenger_send_message(long handle, const char* to, const char* text, int ttl);
FFI_PLUGIN_EXPORT char* messenger_send_file(long handle, const char* to, const char* text, const char* file_path, int ttl);
FFI_PLUGIN_EXPORT char* messenger_retry_message(long handle, const char* msg_id);
FFI_PLUGIN_EXPORT char* messenger_delete_failed_message(long handle, const char* msg_id);
FFI_PLUGIN_EXPORT char* messenger_save_config(long handle, const char* json_config);
FFI_PLUGIN_EXPORT char* messenger_cancel_file_download(long handle, const char* file_id);

// Events: the callback is a thread-safe wake hint (Dart NativeCallable.listener).
// Unregister with NULL before freeing the callback. Drain events without waiting.
FFI_PLUGIN_EXPORT void messenger_set_event_callback(long handle, void* callback);
FFI_PLUGIN_EXPORT void messenger_wake_connections(long handle);
FFI_PLUGIN_EXPORT char* messenger_get_event(long handle, int timeout_ms);
FFI_PLUGIN_EXPORT char* messenger_pending_notifications(long handle);
FFI_PLUGIN_EXPORT char* messenger_ack_notification(long handle, const char* msg_id);

// Memory management
FFI_PLUGIN_EXPORT void messenger_free_string(char* s);

FFI_PLUGIN_EXPORT char* messenger_get_personal_file_storage(long handle);
FFI_PLUGIN_EXPORT char* messenger_clear_personal_file_chunks(long handle, const char* selection_json);
FFI_PLUGIN_EXPORT char* messenger_delete_personal_downloads(long handle, const char* selection_json);

FFI_PLUGIN_EXPORT char* messenger_send_callback_json(long handle, const char* request);

FFI_PLUGIN_EXPORT char* messenger_set_peer_name(long handle, const char* peer_key, const char* name);
