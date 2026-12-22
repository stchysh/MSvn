#include "../MSvn/SVNCheckout.h"
#include <TargetConditionals.h>

#if TARGET_OS_OSX
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <errno.h>
#include <fcntl.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#if __has_include(<subversion-1/svn_client.h>) && __has_include(<apr.h>)
#include <CoreFoundation/CoreFoundation.h>
#include <apr_strings.h>
#include <dlfcn.h>
#include <limits.h>
#include <pthread.h>
#include <subversion-1/svn_auth.h>
#include <subversion-1/svn_client.h>
#include <subversion-1/svn_cmdline.h>
#include <subversion-1/svn_dirent_uri.h>
#include <subversion-1/svn_diff.h>
#include <subversion-1/svn_error.h>
#include <subversion-1/svn_io.h>
#include <subversion-1/svn_path.h>
#include <subversion-1/svn_pools.h>
#include <subversion-1/svn_props.h>
#include <subversion-1/svn_time.h>
#include <subversion-1/svn_version.h>

static pthread_once_t initializeOnce = PTHREAD_ONCE_INIT;
static bool initialized;
static const char *loadError = "This build is missing its Subversion libraries. Rebuild MSvn with Homebrew Subversion installed.";
#else
static const char *loadError = "Install Homebrew Subversion (brew install subversion), then rebuild MSvn.";
#endif

#if __has_include(<subversion-1/svn_client.h>) && __has_include(<apr.h>)
#if SVN_VER_MINOR >= 15
#define SVN_CHECKOUT_FUNCTION(X) X(svn_client_checkout4)
#else
#define SVN_CHECKOUT_FUNCTION(X) X(svn_client_checkout3)
#endif

#define SVN_FUNCTIONS(X) \
    X(svn_cmdline_init) \
    X(svn_pool_create_ex) \
    X(apr_pool_destroy) \
    X(apr_pool_clear) \
    X(apr_palloc) \
    X(apr_pstrdup) \
    X(apr_pstrndup) \
    X(apr_hash_make) \
    X(apr_hash_set) \
    X(apr_hash_get) \
    X(apr_hash_first) \
    X(apr_hash_next) \
    X(apr_hash_this) \
    X(apr_array_make) \
    X(apr_array_push) \
    X(svn_config_create2) \
    X(svn_config_get_config) \
    X(svn_config_set) \
    X(svn_client_create_context2) \
    X(svn_auth_open) \
    X(svn_auth_set_parameter) \
    X(svn_auth_get_simple_prompt_provider) \
    X(svn_auth_get_username_provider) \
    X(svn_client_get_wc_root) \
    X(svn_client_get_repos_root) \
    X(svn_client_url_from_path2) \
    X(svn_client_update4) \
    X(svn_client_export5) \
    X(svn_client_commit6) \
    X(svn_client_status6) \
    X(svn_client_revert4) \
    X(svn_client_cleanup2) \
    X(svn_client_vacuum) \
    X(svn_client_switch3) \
    X(svn_client_copy7) \
    X(svn_client_merge_peg5) \
    X(svn_client_lock) \
    X(svn_client_unlock) \
    X(svn_client_add_to_changelist) \
    X(svn_client_remove_from_changelists) \
    X(svn_client_patch) \
    X(svn_client_add5) \
    X(svn_client_delete4) \
    X(svn_client_proplist4) \
    X(svn_client_propget5) \
    X(svn_client_propset_local) \
    X(svn_prop_name_is_valid) \
    X(svn_wc_read_kind2) \
    X(svn_wc_revision_status2) \
    X(svn_wc_get_default_ignores) \
    X(svn_wc_match_ignore_list) \
    X(svn_cstring_split_append) \
    X(svn_string_ncreate) \
    X(svn_io_check_special_path) \
    X(svn_io_get_dirents3) \
    X(svn_client_diff7) \
    X(svn_client_cat3) \
    X(svn_client_log5) \
    X(svn_client_blame6) \
    X(svn_client_info4) \
    X(svn_client_list4) \
    X(svn_time_from_cstring) \
    X(svn_client_conflict_get) \
    X(svn_client_conflict_get_conflicted) \
    X(svn_client_conflict_text_get_contents) \
    X(svn_client_conflict_text_resolve_by_id) \
    X(svn_client_conflict_text_get_mime_type) \
    X(svn_client_conflict_text_get_resolution_options) \
    X(svn_client_conflict_text_resolve) \
    X(svn_client_conflict_prop_get_reject_abspath) \
    X(svn_client_conflict_prop_get_propvals) \
    X(svn_client_conflict_prop_get_resolution_options) \
    X(svn_client_conflict_prop_resolve) \
    X(svn_client_conflict_tree_get_description) \
    X(svn_client_conflict_tree_get_details) \
    X(svn_client_conflict_tree_get_resolution_options) \
    X(svn_client_conflict_tree_get_victim_node_kind) \
    X(svn_client_conflict_tree_resolve) \
    X(svn_client_conflict_get_operation) \
    X(svn_client_conflict_get_incoming_change) \
    X(svn_client_conflict_get_local_change) \
    X(svn_client_conflict_get_repos_info) \
    X(svn_client_conflict_get_incoming_old_repos_location) \
    X(svn_client_conflict_get_incoming_new_repos_location) \
    X(svn_client_conflict_option_get_id) \
    X(svn_client_conflict_option_set_merged_propval) \
    X(svn_mime_type_is_binary) \
    X(svn_path_url_add_component2) \
    X(svn_diff_file_options_create) \
    X(svn_diff_mem_string_diff) \
    X(svn_diff_output2) \
    X(svn_stream_create) \
    X(svn_stream_set_write) \
    X(svn_stream_empty) \
    X(svn_stream_open_writable) \
    X(svn_stream_close) \
    X(svn_dirent_canonicalize) \
    X(svn_dirent_is_ancestor) \
    X(svn_dirent_skip_ancestor) \
    X(svn_dirent_dirname) \
    X(svn_dirent_join) \
    X(svn_uri_canonicalize_safe) \
    SVN_CHECKOUT_FUNCTION(X) \
    X(svn_error_create) \
    X(svn_error_find_cause) \
    X(svn_error_purge_tracing) \
    X(svn_error_clear) \
    X(svn_err_best_message)

#define DECLARE_FUNCTION(name) static __typeof__(&name) library_##name;
SVN_FUNCTIONS(DECLARE_FUNCTION)
#undef DECLARE_FUNCTION

static svn_error_t *createContext(svn_client_ctx_t **context, apr_pool_t *pool) {
    svn_config_t *servers = NULL;
    svn_error_t *error = library_svn_config_create2(&servers, FALSE, FALSE, pool);

    if (!error) {
        library_svn_config_set(servers, SVN_CONFIG_SECTION_GLOBAL,
                               SVN_CONFIG_OPTION_SSL_AUTHORITY_FILES, "/etc/ssl/cert.pem");
        apr_hash_t *config = library_apr_hash_make(pool);
        library_apr_hash_set(config, SVN_CONFIG_CATEGORY_SERVERS, APR_HASH_KEY_STRING, servers);
        error = library_svn_client_create_context2(context, config, pool);
    }
    return error;
}

static svn_error_t *createAdditionContext(svn_client_ctx_t **context, apr_pool_t *pool) {
    svn_error_t *error = createContext(context, pool);
    if (error) return error;
    apr_hash_t *settings = NULL;
    error = library_svn_config_get_config(&settings, NULL, pool);
    if (error && (APR_STATUS_IS_EACCES(error->apr_err) || error->apr_err == EPERM)) {
        // The sandbox may deny access to the user's Subversion configuration.
        library_svn_error_clear(error);
        return NULL;
    }
    if (!error) {
        svn_config_t *config = library_apr_hash_get(settings, SVN_CONFIG_CATEGORY_CONFIG, APR_HASH_KEY_STRING);
        library_apr_hash_set((*context)->config, SVN_CONFIG_CATEGORY_CONFIG, APR_HASH_KEY_STRING, config);
    }
    return error;
}

static svn_error_t *provideCredentials(svn_auth_cred_simple_t **credential, void *baton,
                                       const char *realm, const char *suggestedUsername,
                                       svn_boolean_t maySave, apr_pool_t *pool) {
    *credential = NULL;
    MSvnAuthentication *authentication = baton;
    char *username = NULL;
    char *password = NULL;
    int response = authentication->provide
        ? authentication->provide(authentication->baton, realm, &username, &password) : 0;
    if (response > 0 && username && password) {
        *credential = library_apr_palloc(pool, sizeof(**credential));
        (*credential)->username = library_apr_pstrdup(pool, username);
        (*credential)->password = library_apr_pstrdup(pool, password);
        (*credential)->may_save = FALSE;
    }
    free(username);
    if (password) {
        size_t length = strlen(password);
        memset_s(password, length, 0, length);
    }
    free(password);
    return response < 0
        ? library_svn_error_create(SVN_ERR_CANCELLED, NULL, "SVN sign-in cancelled.") : NULL;
}

static void configureAuthentication(svn_client_ctx_t *context, MSvnAuthentication *authentication,
                                    apr_pool_t *pool) {
    apr_array_header_t *providers = library_apr_array_make(pool, 2, sizeof(svn_auth_provider_object_t *));
    svn_auth_provider_object_t **provider = library_apr_array_push(providers);
    library_svn_auth_get_simple_prompt_provider(provider, provideCredentials, authentication, -1, pool);
    provider = library_apr_array_push(providers);
    library_svn_auth_get_username_provider(provider, pool);
    library_svn_auth_open(&context->auth_baton, providers, pool);
    library_svn_auth_set_parameter(context->auth_baton, SVN_AUTH_PARAM_NO_AUTH_CACHE, "");
}

static void reportError(svn_error_t *error, char *message, size_t messageSize) {
    char buffer[512];
    const svn_error_t *chain = library_svn_error_purge_tracing(error);
    size_t used = 0;
    for (const svn_error_t *cause = chain; cause && used < messageSize; cause = cause->child) {
        const char *detail = library_svn_err_best_message(cause, buffer, sizeof(buffer));
        size_t remaining = messageSize - used;
        // Standalone messages also serve as localization keys in the app.
        int length = chain->child
            ? snprintf(message + used, remaining, "%sE%06d: %s", cause == chain ? "" : "\n", (int)cause->apr_err, detail)
            : snprintf(message, remaining, "%s", detail);
        if (length < 0 || (size_t)length >= remaining) break;
        used += (size_t)length;
    }
    library_svn_error_clear(error);
}

static MSvnFailureKind workingFailure(svn_error_t *error) {
    if (!error) return MSvnFailureNone;
    if (library_svn_error_find_cause(error, SVN_ERR_SQLITE_BUSY)) return MSvnFailureDatabaseBusy;
    if (library_svn_error_find_cause(error, SVN_ERR_WC_LOCKED) ||
        library_svn_error_find_cause(error, SVN_ERR_WC_CLEANUP_REQUIRED)) return MSvnFailureWorkingCopyLocked;
    if (library_svn_error_find_cause(error, SVN_ERR_WC_NOT_UP_TO_DATE) ||
        library_svn_error_find_cause(error, SVN_ERR_FS_OUT_OF_DATE) ||
        library_svn_error_find_cause(error, SVN_ERR_FS_TXN_OUT_OF_DATE) ||
        library_svn_error_find_cause(error, SVN_ERR_RA_OUT_OF_DATE)) return MSvnFailureOutOfDate;
    return MSvnFailureOther;
}

static MSvnOperationResult checkout(const char *source, const char *destination, MSvnAuthentication authentication,
                                    char *message, size_t messageSize) {
    apr_pool_t *pool = library_svn_pool_create_ex(NULL, NULL);
    svn_client_ctx_t *context = NULL;
    svn_revnum_t revision = SVN_INVALID_REVNUM;
    svn_error_t *error = createContext(&context, pool);
    const char *target = library_svn_dirent_canonicalize(destination, pool);

    if (!error) {
        const char *root = NULL;
        error = library_svn_client_get_wc_root(&root, target, context, pool, pool);
        if (!error) {
            snprintf(message, messageSize, "The destination is already inside an SVN working copy.");
            goto finish;
        }
        if (library_svn_error_find_cause(error, SVN_ERR_WC_NOT_WORKING_COPY)) {
            library_svn_error_clear(error);
            error = NULL;
        }
    }

    const char *url = NULL;
    if (!error) {
        error = library_svn_uri_canonicalize_safe(&url, NULL, source, pool, pool);
    }
    if (!error) {
        configureAuthentication(context, &authentication, pool);
    }
    if (!error) {
        const svn_opt_revision_t head = {.kind = svn_opt_revision_head};
#if SVN_VER_MINOR >= 15
        error = library_svn_client_checkout4(&revision, url, target, &head, &head,
                                             svn_depth_infinity, TRUE, FALSE, NULL,
                                             svn_tristate_unknown, context, pool);
#else
        error = library_svn_client_checkout3(&revision, url, target, &head, &head,
                                             svn_depth_infinity, TRUE, FALSE, context, pool);
#endif
    }
    if (error) {
        reportError(error, message, messageSize);
        revision = SVN_INVALID_REVNUM;
    }

finish:
    library_apr_pool_destroy(pool);
    return (MSvnOperationResult){revision >= 0 ? MSvnOperationSucceeded : MSvnOperationFailed, revision, MSvnFailureNone};
}

static svn_error_t *checkVersioned(const char *target, svn_client_ctx_t *context, apr_pool_t *pool) {
    const char *url = NULL;
    svn_error_t *error = library_svn_client_url_from_path2(&url, target, context, pool, pool);
    if (!error && !url) {
        error = library_svn_error_create(SVN_ERR_WC_PATH_NOT_FOUND, NULL, "The selected folder is not versioned.");
    }
    return error;
}

struct OperationEvents {
    void (*notify)(void *, const char *, MSvnPathState);
    void *baton;
    bool conflicts;
};

static void reportOperationEvent(void *baton, const svn_wc_notify_t *notification, apr_pool_t *pool) {
    struct OperationEvents *events = baton;
    MSvnPathState state;
    if (notification->content_state == svn_wc_notify_state_conflicted ||
        notification->prop_state == svn_wc_notify_state_conflicted ||
        notification->action == svn_wc_notify_tree_conflict) {
        events->conflicts = true;
        state = MSvnPathConflicted;
    } else {
        switch (notification->action) {
            case svn_wc_notify_update_add:
            case svn_wc_notify_commit_added:
            case svn_wc_notify_commit_copied: state = MSvnPathAdded; break;
            case svn_wc_notify_update_delete:
            case svn_wc_notify_commit_deleted: state = MSvnPathDeleted; break;
            case svn_wc_notify_update_replace:
            case svn_wc_notify_commit_replaced:
            case svn_wc_notify_commit_copied_replaced: state = MSvnPathReplaced; break;
            case svn_wc_notify_skip_conflicted:
                events->conflicts = true;
                state = MSvnPathSkipped;
                break;
            case svn_wc_notify_skip:
            case svn_wc_notify_patch_rejected_hunk:
            case svn_wc_notify_update_skip_access_denied:
            case svn_wc_notify_update_skip_obstruction:
            case svn_wc_notify_update_skip_working_only: state = MSvnPathSkipped; break;
            case svn_wc_notify_commit_modified: state = MSvnPathModified; break;
            case svn_wc_notify_patch:
            case svn_wc_notify_patch_applied_hunk: state = MSvnPathModified; break;
            case svn_wc_notify_update_update:
                if (notification->content_state == svn_wc_notify_state_merged ||
                    notification->prop_state == svn_wc_notify_state_merged) {
                    state = MSvnPathMerged;
                } else if (notification->content_state == svn_wc_notify_state_changed ||
                           notification->prop_state == svn_wc_notify_state_changed) {
                    state = MSvnPathModified;
                } else {
                    return;
                }
                break;
            default: return;
        }
    }
    if (events->notify && notification->path) {
        events->notify(events->baton, notification->path, state);
    }
}

static MSvnPathState pathState(const svn_client_status_t *status) {
    if (status->file_external) return MSvnPathClean;
    if (status->conflicted) return MSvnPathConflicted;
    switch (status->node_status) {
        case svn_wc_status_modified: return MSvnPathModified;
        case svn_wc_status_added: return MSvnPathAdded;
        case svn_wc_status_deleted: return MSvnPathDeleted;
        case svn_wc_status_replaced: return MSvnPathReplaced;
        case svn_wc_status_unversioned: return MSvnPathUnversioned;
        case svn_wc_status_missing: return MSvnPathMissing;
        case svn_wc_status_conflicted: return MSvnPathConflicted;
        case svn_wc_status_obstructed:
        case svn_wc_status_incomplete: return MSvnPathBlocked;
        default: return status->prop_status == svn_wc_status_modified ? MSvnPathModified : MSvnPathClean;
    }
}

static bool revertible(MSvnPathState state) {
    return state == MSvnPathModified || state == MSvnPathAdded || state == MSvnPathDeleted
        || state == MSvnPathMissing || state == MSvnPathReplaced || state == MSvnPathConflicted;
}

static MSvnPathState remoteState(const svn_client_status_t *status) {
    switch (status->repos_node_status) {
        case svn_wc_status_added: return MSvnPathAdded;
        case svn_wc_status_deleted: return MSvnPathDeleted;
        case svn_wc_status_replaced: return MSvnPathReplaced;
        case svn_wc_status_modified: return MSvnPathModified;
        default:
            return status->repos_prop_status == svn_wc_status_modified
                || status->repos_text_status == svn_wc_status_modified ? MSvnPathModified : MSvnPathClean;
    }
}

struct WorkingStatusReceiver {
    int (*receive)(void *, const MSvnWorkingStatus *);
    void *baton;
    bool stopped;
};

static svn_error_t *sendWorkingStatus(struct WorkingStatusReceiver *receiver, const MSvnWorkingStatus *row) {
    if (receiver->receive(receiver->baton, row)) {
        receiver->stopped = true;
        return library_svn_error_create(SVN_ERR_CANCELLED, NULL, "Status scan finished.");
    }
    return NULL;
}

static svn_error_t *receiveWorkingStatus(void *baton, const char *path,
                                        const svn_client_status_t *status, apr_pool_t *pool) {
    struct WorkingStatusReceiver *receiver = baton;
    bool external = status->file_external || status->node_status == svn_wc_status_external;
    MSvnPathState local = status->node_status == svn_wc_status_ignored ? MSvnPathIgnored : pathState(status);
    const MSvnWorkingStatus row = {path, local, remoteState(status), status->kind == svn_node_dir,
        status->versioned, status->prop_status == svn_wc_status_modified,
        status->text_status == svn_wc_status_modified, external, status->changelist};
    return sendWorkingStatus(receiver, &row);
}

static svn_error_t *checkStatusBudget(void *baton) {
    const uint64_t *deadline = baton;
    if (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) < *deadline) return NULL;
    return library_svn_error_create(SVN_ERR_CANCELLED, NULL, "Status scan timed out.");
}

static int hasRevertibleStatus(void *baton, const MSvnWorkingStatus *row) {
    return !row->external && revertible(row->local);
}

static svn_error_t *workingStatus(const char *path, bool recursive, bool remote, struct WorkingStatusReceiver *receiver,
                                  svn_client_ctx_t *context, apr_pool_t *pool) {
    const svn_opt_revision_t revision = {.kind = remote ? svn_opt_revision_head : svn_opt_revision_working};
    return library_svn_client_status6(NULL, context, path, &revision,
                                      recursive ? svn_depth_infinity : svn_depth_empty,
                                      !recursive, remote, TRUE, TRUE, TRUE, FALSE,
                                      NULL, receiveWorkingStatus, receiver, pool);
}

// svn status stops at unversioned directories. Only inherited ignores and the
// client's defaults apply below them, since they cannot have their own svn:ignore.
static svn_error_t *readInheritedIgnores(apr_array_header_t **patterns, const char *parent,
                                         svn_client_ctx_t *context, apr_pool_t *pool) {
    svn_error_t *error = library_svn_wc_get_default_ignores(patterns, context->config, pool);
    if (error) return error;
    const svn_opt_revision_t working = {.kind = svn_opt_revision_working};
    apr_hash_t *properties = NULL;
    apr_array_header_t *inherited = NULL;
    error = library_svn_client_propget5(&properties, &inherited, SVN_PROP_INHERITABLE_IGNORES, parent,
                                       &working, &working, NULL, svn_depth_empty, NULL, context, pool, pool);
    if (error) return error;
    const svn_string_t *value = library_apr_hash_get(properties, parent, APR_HASH_KEY_STRING);
    if (value) library_svn_cstring_split_append(*patterns, value->data, "\n\r", FALSE, pool);
    for (int index = 0; inherited && index < inherited->nelts; index++) {
        svn_prop_inherited_item_t *item = APR_ARRAY_IDX(inherited, index, svn_prop_inherited_item_t *);
        value = library_apr_hash_get(item->prop_hash, SVN_PROP_INHERITABLE_IGNORES, APR_HASH_KEY_STRING);
        if (value) library_svn_cstring_split_append(*patterns, value->data, "\n\r", FALSE, pool);
    }
    return NULL;
}

static bool skipAdditionName(const char *name, const apr_array_header_t *patterns, apr_pool_t *pool) {
    return strcasecmp(name, ".svn") == 0 || strcasecmp(name, "_svn") == 0
        || (patterns && library_svn_wc_match_ignore_list(name, patterns, pool));
}

struct ExpandedStatusReceiver {
    struct WorkingStatusReceiver *rows;
    svn_client_ctx_t *context;
    const char *relativeTarget;
    bool recursive;
};

static svn_error_t *visitUnversionedPath(const char *path, const char *relativeTarget,
                                        apr_array_header_t *patterns, struct ExpandedStatusReceiver *scan,
                                        apr_pool_t *pool) {
    svn_node_kind_t kind;
    svn_boolean_t special;
    svn_error_t *error = library_svn_io_check_special_path(path, &kind, &special, pool);
    if (error) return error;
    const bool directory = kind == svn_node_dir && !special;
    if (!directory && kind != svn_node_file && !special) return NULL;
    if (directory) {
        svn_node_kind_t metadataKind;
        error = library_svn_io_check_special_path(library_svn_dirent_join(path, ".svn", pool),
                                                  &metadataKind, &special, pool);
        if (error || metadataKind != svn_node_none) return error;
        if (!patterns && (scan->recursive || *relativeTarget)) {
            error = readInheritedIgnores(&patterns, library_svn_dirent_dirname(path, pool), scan->context, pool);
            if (error) return error;
        }
    }

    if (*relativeTarget) {
        if (!directory) return NULL;
        const char *slash = strchr(relativeTarget, '/');
        const char *name = slash ? library_apr_pstrndup(pool, relativeTarget, slash - relativeTarget) : relativeTarget;
        if (skipAdditionName(name, patterns, pool)) return NULL;
        return visitUnversionedPath(library_svn_dirent_join(path, name, pool),
                                    slash ? slash + 1 : "", patterns, scan, pool);
    }

    const MSvnWorkingStatus row = {.path = path, .local = MSvnPathUnversioned, .remote = MSvnPathClean,
                                  .directory = directory};
    error = sendWorkingStatus(scan->rows, &row);
    if (error || !directory || !scan->recursive) return error;

    apr_hash_t *entries;
    error = library_svn_io_get_dirents3(&entries, path, TRUE, pool, pool);
    if (error) return error;
    apr_pool_t *entryPool = library_svn_pool_create_ex(pool, NULL);
    for (apr_hash_index_t *entry = library_apr_hash_first(pool, entries); entry && !error;
         entry = library_apr_hash_next(entry)) {
        const void *key;
        library_apr_hash_this(entry, &key, NULL, NULL);
        library_apr_pool_clear(entryPool);
        const char *name = key;
        if (!skipAdditionName(name, patterns, entryPool)) {
            error = visitUnversionedPath(library_svn_dirent_join(path, name, entryPool), "", patterns, scan, entryPool);
        }
    }
    library_apr_pool_destroy(entryPool);
    return error;
}

static svn_error_t *receiveExpandedStatus(void *baton, const char *path,
                                         const svn_client_status_t *status, apr_pool_t *pool) {
    struct ExpandedStatusReceiver *scan = baton;
    if (status->node_status != svn_wc_status_unversioned || status->conflicted || status->file_external) {
        if (!*scan->relativeTarget) return receiveWorkingStatus(scan->rows, path, status, pool);
        return NULL;
    }

    // A keep-local deletion can report unversioned children under deleted directories.
    const char *parent = library_svn_dirent_dirname(path, pool);
    svn_node_kind_t parentKind;
    svn_error_t *error = library_svn_wc_read_kind2(&parentKind, scan->context->wc_ctx, parent, FALSE, FALSE, pool);
    if (error || parentKind != svn_node_dir) return error;
    return visitUnversionedPath(path, scan->relativeTarget, NULL, scan, pool);
}

static svn_error_t *expandedWorkingStatus(const char *target, const char *root, bool recursive,
                                          struct WorkingStatusReceiver *receiver, svn_client_ctx_t *context,
                                          apr_pool_t *pool) {
    const char *anchor = target;
    while (strcmp(anchor, root) != 0) {
        const char *parent = library_svn_dirent_dirname(anchor, pool);
        svn_node_kind_t kind;
        svn_error_t *error = library_svn_wc_read_kind2(&kind, context->wc_ctx, parent, TRUE, TRUE, pool);
        if (error) return error;
        if (kind != svn_node_none) break;
        anchor = parent;
    }
    const char *relativeTarget = library_svn_dirent_skip_ancestor(anchor, target);
    const bool scanVersionedTree = recursive && !*relativeTarget;
    struct ExpandedStatusReceiver scan = {receiver, context, relativeTarget, recursive};
    const svn_opt_revision_t revision = {.kind = svn_opt_revision_working};
    return library_svn_client_status6(NULL, context, anchor, &revision,
        scanVersionedTree ? svn_depth_infinity : svn_depth_empty,
        !scanVersionedTree, FALSE, TRUE, TRUE, TRUE, FALSE, NULL, receiveExpandedStatus, &scan, pool);
}

struct StatusReceiver {
    void (*receive)(void *, const char *, MSvnPathState, int);
    void *baton;
};

static svn_error_t *receiveStatus(void *baton, const char *path,
                                  const svn_client_status_t *status, apr_pool_t *pool) {
    struct StatusReceiver *receiver = baton;
    MSvnPathState state = pathState(status);
    if (state != MSvnPathClean) {
        receiver->receive(receiver->baton, path, state, status->kind == svn_node_dir);
    }
    return NULL;
}

static void readCurrentState(void *baton, const char *path, MSvnPathState state, int directory) {
    *(MSvnPathState *)baton = state;
}

static svn_error_t *readStatus(const char *path, svn_depth_t depth, struct StatusReceiver *receiver,
                                svn_client_ctx_t *context, apr_pool_t *pool) {
    const svn_opt_revision_t revision = {.kind = svn_opt_revision_working};
    return library_svn_client_status6(NULL, context, path, &revision, depth,
                                       FALSE, FALSE, TRUE, FALSE, TRUE, FALSE,
                                       NULL, receiveStatus, receiver, pool);
}

struct ItemStatus {
    MSvnItemState state;
    bool switched;
};

static svn_error_t *receiveItemStatus(void *baton, const char *path,
                                     const svn_client_status_t *status, apr_pool_t *pool) {
    struct ItemStatus *item = baton;
    item->switched = status->switched;
    if (status->conflicted || status->file_external) {
        item->state = MSvnItemBlocked;
        return NULL;
    }
    switch (status->node_status) {
        case svn_wc_status_unversioned: item->state = MSvnItemUnversioned; break;
        case svn_wc_status_ignored: item->state = MSvnItemIgnored; break;
        case svn_wc_status_added: item->state = MSvnItemAdded; break;
        case svn_wc_status_deleted: item->state = MSvnItemScheduledDeletion; break;
        case svn_wc_status_normal:
        case svn_wc_status_modified:
        case svn_wc_status_replaced: item->state = MSvnItemVersioned; break;
        default: item->state = MSvnItemBlocked; break;
    }
    return NULL;
}

static svn_error_t *readItemStatus(const char *target, struct ItemStatus *status,
                                  svn_client_ctx_t *context, apr_pool_t *pool) {
    const svn_opt_revision_t working = {.kind = svn_opt_revision_working};
    return library_svn_client_status6(NULL, context, target, &working, svn_depth_empty,
                                      TRUE, FALSE, TRUE, TRUE, TRUE, FALSE,
                                      NULL, receiveItemStatus, status, pool);
}

struct PropertyReceiver {
    void (*receive)(void *, const char *, const char *, MSvnPropertyValue);
    void *baton;
};

static void sendProperties(struct PropertyReceiver *receiver, const char *source, apr_hash_t *properties,
                           apr_pool_t *pool) {
    if (!properties) return;
    for (apr_hash_index_t *item = library_apr_hash_first(pool, properties); item; item = library_apr_hash_next(item)) {
        const void *name;
        void *value;
        library_apr_hash_this(item, &name, NULL, &value);
        const svn_string_t *property = value;
        receiver->receive(receiver->baton, source, name, (MSvnPropertyValue){property->data, property->len, 1});
    }
}

static svn_error_t *receiveProperties(void *baton, const char *path, apr_hash_t *properties,
                                       apr_array_header_t *inherited, apr_pool_t *pool) {
    struct PropertyReceiver *receiver = baton;
    sendProperties(receiver, NULL, properties, pool);
    if (inherited) {
        for (int index = 0; index < inherited->nelts; index++) {
            const svn_prop_inherited_item_t *item = APR_ARRAY_IDX(inherited, index, svn_prop_inherited_item_t *);
            sendProperties(receiver, item->path_or_url, item->prop_hash, pool);
        }
    }
    return NULL;
}

static svn_error_t *setWorkingProperty(const char *path, const char *name, const svn_string_t *value,
                                        svn_client_ctx_t *context, apr_pool_t *pool) {
    apr_array_header_t *targets = library_apr_array_make(pool, 1, sizeof(const char *));
    *(const char **)library_apr_array_push(targets) = path;
    return library_svn_client_propset_local(name, value, targets, svn_depth_empty, FALSE, NULL, context, pool);
}

struct DiffPreview {
    char *text;
    size_t size;
    size_t limit;
    int truncated;
};

static svn_error_t *writeDiffPreview(void *baton, const char *data, apr_size_t *length) {
    struct DiffPreview *preview = baton;
    size_t remaining = preview->limit - preview->size;
    size_t copied = *length <= remaining ? *length : remaining;
    memcpy(preview->text + preview->size, data, copied);
    preview->size += copied;
    if (copied < *length) preview->truncated = 1;
    return NULL;
}

static svn_error_t *writeRepositoryPreview(void *baton, const char *data, apr_size_t *length) {
    struct DiffPreview *preview = baton;
    writeDiffPreview(baton, data, length);
    return preview->truncated
        ? library_svn_error_create(SVN_ERR_STREAM_UNEXPECTED_EOF, NULL, "The file exceeds the preview size limit.")
        : NULL;
}

static svn_error_t *cancelRepositoryRead(void *baton) {
    const MSvnReadCancellation *cancellation = baton;
    return cancellation->isCancelled && cancellation->isCancelled(cancellation->baton)
        ? library_svn_error_create(SVN_ERR_CANCELLED, NULL, "SVN repository read cancelled.") : NULL;
}

static svn_error_t *createReadContext(svn_client_ctx_t **context, const char **url, const char *address,
                                     MSvnAuthentication *authentication, MSvnReadCancellation *cancellation,
                                     apr_pool_t *pool) {
    svn_error_t *error = cancelRepositoryRead(cancellation);
    if (!error) error = library_svn_uri_canonicalize_safe(url, NULL, address, pool, pool);
    if (!error) error = createContext(context, pool);
    if (!error) {
        configureAuthentication(*context, authentication, pool);
        (*context)->cancel_func = cancelRepositoryRead;
        (*context)->cancel_baton = cancellation;
    }
    return error;
}

static svn_opt_revision_t readRevision(long revision) {
    if (revision < 0) return (svn_opt_revision_t){.kind = svn_opt_revision_head};
    return (svn_opt_revision_t){.kind = svn_opt_revision_number, .value.number = revision};
}

struct LogReceiver {
    void (*entry)(void *, const MSvnLogEntry *);
    void (*change)(void *, const MSvnLogChange *);
    void *baton;
};

static const char *readRevprop(apr_hash_t *properties, const char *key) {
    const svn_string_t *property = properties ? library_apr_hash_get(properties, key, APR_HASH_KEY_STRING) : NULL;
    return property ? property->data : NULL;
}

static svn_error_t *receiveLogEntry(void *baton, svn_log_entry_t *entry, apr_pool_t *pool) {
    if (!SVN_IS_VALID_REVNUM(entry->revision)) return NULL;
    struct LogReceiver *receiver = baton;
    const char *date = readRevprop(entry->revprops, SVN_PROP_REVISION_DATE);
    apr_time_t time = INT64_MIN;
    if (date) {
        svn_error_t *error = library_svn_time_from_cstring(&time, date, pool);
        if (error) {
            library_svn_error_clear(error);
            time = INT64_MIN;
        }
    }
    const MSvnLogEntry row = {entry->revision, readRevprop(entry->revprops, SVN_PROP_REVISION_AUTHOR),
                             time, readRevprop(entry->revprops, SVN_PROP_REVISION_LOG)};
    receiver->entry(receiver->baton, &row);
    if (entry->changed_paths2) {
        for (apr_hash_index_t *item = library_apr_hash_first(pool, entry->changed_paths2);
             item; item = library_apr_hash_next(item)) {
            const void *path;
            void *value;
            library_apr_hash_this(item, &path, NULL, &value);
            const svn_log_changed_path2_t *change = value;
            const MSvnLogChange detail = {path, change->action, change->copyfrom_path, change->copyfrom_rev,
                                          change->node_kind == svn_node_dir};
            receiver->change(receiver->baton, &detail);
        }
    }
    return NULL;
}

struct RepositoryReceiver {
    void (*receive)(void *, const MSvnRepositoryEntry *);
    void *baton;
    bool isDirectory;
};

static svn_error_t *receiveRepositoryEntry(void *baton, const char *path, const svn_dirent_t *entry,
                                           const svn_lock_t *lock, const char *base,
                                           const char *externalParent, const char *externalTarget,
                                           apr_pool_t *pool) {
    struct RepositoryReceiver *receiver = baton;
    if (!*path) {
        receiver->isDirectory = entry->kind == svn_node_dir;
        return NULL;
    }
    const MSvnRepositoryEntry row = {path, entry->kind == svn_node_dir, entry->created_rev,
                                     entry->last_author, entry->time ? entry->time : INT64_MIN, entry->size};
    receiver->receive(receiver->baton, &row);
    return NULL;
}

struct DiffBlock {
    MSvnDiffBlockReceiver receive;
    void *baton;
};

static svn_error_t *receiveDiffBlock(void *baton, apr_off_t left, apr_off_t leftCount,
                                     apr_off_t right, apr_off_t rightCount,
                                     apr_off_t latest, apr_off_t latestCount) {
    struct DiffBlock *block = baton;
    block->receive(block->baton, left, leftCount, right, rightCount);
    return NULL;
}

static svn_error_t *getTextConflict(svn_client_conflict_t **conflict, const char *path,
                                    svn_client_ctx_t *context, apr_pool_t *pool) {
    svn_boolean_t text = FALSE;
    svn_error_t *error = library_svn_client_conflict_get(conflict, path, context, pool, pool);
    if (!error) {
        error = library_svn_client_conflict_get_conflicted(&text, NULL, NULL, *conflict, pool, pool);
    }
    if (!error && !text) {
        error = library_svn_error_create(SVN_ERR_CLIENT_CONFLICT_OPTION_NOT_APPLICABLE, NULL,
                                         "The selected item has no text conflict to resolve.");
    }
    return error;
}

static svn_error_t *provideLogMessage(const char **logMessage, const char **temporaryFile,
                                     const apr_array_header_t *items, void *baton, apr_pool_t *pool) {
    *logMessage = baton;
    *temporaryFile = NULL;
    return NULL;
}

struct CommitReceipt {
    svn_revnum_t revision;
    char *message;
    size_t messageSize;
};

static svn_error_t *recordCommit(const svn_commit_info_t *info, void *baton, apr_pool_t *pool) {
    struct CommitReceipt *receipt = baton;
    receipt->revision = info->revision;
    if (info->post_commit_err) {
        snprintf(receipt->message, receipt->messageSize, "%s", info->post_commit_err);
    }
    return NULL;
}

// A depth-empty commit must include any scheduled additions between a selected
// path and its already versioned parent.
static svn_error_t *includeAddedParents(apr_array_header_t *targets, const MSvnPathState *states, int count,
                                        svn_client_ctx_t *context, apr_pool_t *pool) {
    apr_hash_t *visited = library_apr_hash_make(pool);
    for (int index = 0; index < count; index++) {
        const char *path = APR_ARRAY_IDX(targets, index, const char *);
        library_apr_hash_set(visited, path, APR_HASH_KEY_STRING, path);
    }
    apr_pool_t *scratch = library_svn_pool_create_ex(pool, NULL);
    svn_error_t *error = NULL;
    for (int index = 0; index < count && !error; index++) {
        if (states[index] != MSvnPathAdded) continue;
        const char *path = APR_ARRAY_IDX(targets, index, const char *);
        for (const char *parent = library_svn_dirent_dirname(path, pool);
             !library_apr_hash_get(visited, parent, APR_HASH_KEY_STRING);
             parent = library_svn_dirent_dirname(parent, pool)) {
            library_apr_hash_set(visited, parent, APR_HASH_KEY_STRING, parent);
            library_apr_pool_clear(scratch);
            MSvnPathState current = MSvnPathClean;
            struct StatusReceiver receiver = {readCurrentState, &current};
            error = readStatus(parent, svn_depth_empty, &receiver, context, scratch);
            if (error || current != MSvnPathAdded) break;
            *(const char **)library_apr_array_push(targets) = parent;
        }
    }
    library_apr_pool_destroy(scratch);
    return error;
}

static void findConflictedChild(void *baton, const char *path, MSvnPathState state, int directory) {
    if (state == MSvnPathConflicted) *(bool *)baton = true;
}

static svn_error_t *checkCommitConflictScope(const char *target, MSvnPathState state, apr_hash_t *checked,
                                             svn_client_ctx_t *context, apr_pool_t *pool) {
    const char *root = NULL;
    SVN_ERR(library_svn_client_get_wc_root(&root, target, context, pool, pool));
    if (state == MSvnPathDeleted || state == MSvnPathReplaced) {
        bool conflict = false;
        struct StatusReceiver receiver = {findConflictedChild, &conflict};
        SVN_ERR(readStatus(target, svn_depth_infinity, &receiver, context, pool));
        if (conflict) return library_svn_error_create(SVN_ERR_WC_FOUND_CONFLICT, NULL,
            "A conflict remains inside the selected directory. Resolve it before committing the directory.");
    }
    for (const char *child = target; strcmp(child, root) != 0;) {
        const char *parent = library_svn_dirent_dirname(child, pool);
        if (library_apr_hash_get(checked, parent, APR_HASH_KEY_STRING)) break;
        svn_client_conflict_t *conflict = NULL;
        svn_boolean_t tree = FALSE;
        SVN_ERR(library_svn_client_conflict_get(&conflict, parent, context, pool, pool));
        SVN_ERR(library_svn_client_conflict_get_conflicted(NULL, NULL, &tree, conflict, pool, pool));
        if (tree) return library_svn_error_create(SVN_ERR_WC_FOUND_CONFLICT, NULL,
            "An enclosing directory has a tree conflict. Resolve it before committing items inside it.");
        library_apr_hash_set(checked, parent, APR_HASH_KEY_STRING, parent);
        child = parent;
    }
    return NULL;
}

static MSvnOperationResult runWorkingCopyOperation(const char *const *paths, const MSvnPathState *states,
                                                  int count, const char *logMessage,
                                                  MSvnAuthentication authentication,
                                                  struct OperationEvents *events,
                                                  char *message, size_t messageSize) {
    apr_pool_t *pool = library_svn_pool_create_ex(NULL, NULL);
    svn_client_ctx_t *context = NULL;
    MSvnOperationResult result = {MSvnOperationSucceeded, SVN_INVALID_REVNUM, MSvnFailureNone};
    svn_error_t *error = createContext(&context, pool);
    if (!error) configureAuthentication(context, &authentication, pool);
    apr_array_header_t *targets = library_apr_array_make(pool, count, sizeof(const char *));
    apr_hash_t *checkedParents = library_apr_hash_make(pool);
    for (int index = 0; !error && index < count; index++) {
        const char *target = library_svn_dirent_canonicalize(paths[index], pool);
        if (logMessage) {
            MSvnPathState current = MSvnPathClean;
            struct StatusReceiver receiver = {readCurrentState, &current};
            error = readStatus(target, svn_depth_empty, &receiver, context, pool);
            if (!error && (current != states[index] || current < MSvnPathModified || current > MSvnPathReplaced)) {
                error = library_svn_error_create(SVN_ERR_WC_PATH_UNEXPECTED_STATUS, NULL,
                    "A selected item changed status. Reopen Commit and review the working copy.");
            }
            if (!error) error = checkCommitConflictScope(target, current, checkedParents, context, pool);
        } else {
            error = checkVersioned(target, context, pool);
        }
        *(const char **)library_apr_array_push(targets) = target;
    }

    if (!error && logMessage) error = includeAddedParents(targets, states, count, context, pool);
    if (!error) {
        context->notify_func2 = reportOperationEvent;
        context->notify_baton2 = events;
        if (logMessage) {
            context->log_msg_func3 = provideLogMessage;
            context->log_msg_baton3 = (void *)logMessage;
            struct CommitReceipt receipt = {SVN_INVALID_REVNUM, message, messageSize};
            error = library_svn_client_commit6(targets, svn_depth_empty,
                                               FALSE, TRUE, TRUE, FALSE, FALSE, NULL, NULL,
                                               recordCommit, &receipt, context, pool);
            result.revision = receipt.revision;
        } else {
            apr_array_header_t *revisions = NULL;
            const svn_opt_revision_t head = {.kind = svn_opt_revision_head};
            error = library_svn_client_update4(&revisions, targets, &head, svn_depth_unknown,
                                               FALSE, TRUE, FALSE, TRUE, FALSE, context, pool);
            if (!error && revisions && revisions->nelts == 1) {
                result.revision = APR_ARRAY_IDX(revisions, 0, svn_revnum_t);
            }
            if (events->conflicts) result.status = MSvnOperationConflicts;
        }
    }

    if (error) {
        result.status = MSvnOperationFailed;
        result.failure = workingFailure(error);
        reportError(error, message, messageSize);
    }
    library_apr_pool_destroy(pool);
    return result;
}

static void initializeLibrary(void) {
    CFURLRef frameworks = CFBundleCopyPrivateFrameworksURL(CFBundleGetMainBundle());
    if (!frameworks) return;
    CFURLRef libraryURL = CFURLCreateCopyAppendingPathComponent(
        NULL, frameworks, CFSTR("Subversion/libsvn_client-1.0.dylib"), false);
    CFRelease(frameworks);
    if (!libraryURL) return;

    char path[PATH_MAX];
    bool hasPath = CFURLGetFileSystemRepresentation(libraryURL, true, (UInt8 *)path, sizeof(path));
    CFRelease(libraryURL);
    if (!hasPath) return;

    void *library = dlopen(path, RTLD_NOW | RTLD_LOCAL);
    if (!library) return;

    loadError = "The bundled Subversion library could not be initialized. Rebuild MSvn with a current Subversion release.";
#define LOAD_FUNCTION(name) \
    library_##name = (__typeof__(&name))dlsym(library, #name); \
    if (!library_##name) { dlclose(library); return; }
    SVN_FUNCTIONS(LOAD_FUNCTION)
#undef LOAD_FUNCTION

    initialized = library_svn_cmdline_init("MSvn", stderr) == 0;
}
#endif

static bool loadLibrary(char *message, size_t messageSize) {
#if __has_include(<subversion-1/svn_client.h>) && __has_include(<apr.h>)
    pthread_once(&initializeOnce, initializeLibrary);
    if (initialized) return true;
#endif
    snprintf(message, messageSize, "%s", loadError);
    return false;
}

MSvnOperationResult MSvnCheckout(const char *source, const char *destination, MSvnAuthentication authentication,
                                 char *message, size_t messageSize) {
#if __has_include(<subversion-1/svn_client.h>) && __has_include(<apr.h>)
    if (loadLibrary(message, messageSize)) {
        return checkout(source, destination, authentication, message, messageSize);
    }
#else
    loadLibrary(message, messageSize);
#endif
    return (MSvnOperationResult){MSvnOperationFailed, -1, MSvnFailureOther};
}

int MSvnWorkingCopyLocation(const char *path, char **address, char **repositoryRoot, char *message, size_t messageSize) {
    if (address) *address = NULL;
    *repositoryRoot = NULL;
    if (!loadLibrary(message, messageSize)) return -1;
#if __has_include(<subversion-1/svn_client.h>) && __has_include(<apr.h>)
    apr_pool_t *pool = library_svn_pool_create_ex(NULL, NULL);
    svn_client_ctx_t *context = NULL;
    const char *target = library_svn_dirent_canonicalize(path, pool);
    const char *url = NULL, *root = NULL;
    svn_error_t *error = createContext(&context, pool);
    if (!error) error = library_svn_client_url_from_path2(&url, target, context, pool, pool);
    if (!error && !url) {
        error = library_svn_error_create(SVN_ERR_WC_PATH_NOT_FOUND, NULL, "The selected folder is not versioned.");
    }
    if (!error) error = library_svn_client_get_repos_root(&root, NULL, target, context, pool, pool);
    if (!error && root) {
        *repositoryRoot = strdup(root);
        if (address) *address = strdup(url);
    }
    int result = *repositoryRoot && (!address || *address) ? 0 : -1;
    if (error) {
        reportError(error, message, messageSize);
    } else if (result != 0) {
        snprintf(message, messageSize, "Could not read the working copy’s repository URL.");
        free(*repositoryRoot);
        *repositoryRoot = NULL;
        if (address) {
            free(*address);
            *address = NULL;
        }
    }
    library_apr_pool_destroy(pool);
    return result;
#else
    return -1;
#endif
}

int MSvnReadLog(const char *address, long pegRevision, long start, int limit, int stopAtCopy, MSvnAuthentication authentication,
                MSvnReadCancellation cancellation,
                void (*receiveEntry)(void *, const MSvnLogEntry *),
                void (*receiveChange)(void *, const MSvnLogChange *), void *baton,
                char *message, size_t messageSize) {
    if (!loadLibrary(message, messageSize)) return -1;
#if __has_include(<subversion-1/svn_client.h>) && __has_include(<apr.h>)
    apr_pool_t *pool = library_svn_pool_create_ex(NULL, NULL);
    svn_client_ctx_t *context = NULL;
    const char *url = NULL;
    svn_error_t *error = createReadContext(&context, &url, address, &authentication, &cancellation, pool);
    if (!error) {
        apr_array_header_t *targets = library_apr_array_make(pool, 1, sizeof(const char *));
        *(const char **)library_apr_array_push(targets) = url;
        apr_array_header_t *ranges = library_apr_array_make(pool, 1, sizeof(svn_opt_revision_range_t *));
        svn_opt_revision_range_t range = {.start = readRevision(start), .end = readRevision(0)};
        *(svn_opt_revision_range_t **)library_apr_array_push(ranges) = &range;
        apr_array_header_t *properties = library_apr_array_make(pool, 3, sizeof(const char *));
        *(const char **)library_apr_array_push(properties) = SVN_PROP_REVISION_AUTHOR;
        *(const char **)library_apr_array_push(properties) = SVN_PROP_REVISION_DATE;
        *(const char **)library_apr_array_push(properties) = SVN_PROP_REVISION_LOG;
        const svn_opt_revision_t peg = readRevision(pegRevision);
        struct LogReceiver receiver = {receiveEntry, receiveChange, baton};
        error = library_svn_client_log5(targets, &peg, ranges, limit, TRUE, stopAtCopy, FALSE, properties,
                                        receiveLogEntry, &receiver, context, pool);
    }
    int result = error ? -1 : 0;
    if (error) reportError(error, message, messageSize);
    library_apr_pool_destroy(pool);
    return result;
#else
    return -1;
#endif
}

int MSvnListRepository(const char *address, long revision, MSvnAuthentication authentication,
                       MSvnReadCancellation cancellation, void (*receive)(void *, const MSvnRepositoryEntry *),
                       void *baton, char *message, size_t messageSize) {
    if (!loadLibrary(message, messageSize)) return -1;
#if __has_include(<subversion-1/svn_client.h>) && __has_include(<apr.h>)
    apr_pool_t *pool = library_svn_pool_create_ex(NULL, NULL);
    svn_client_ctx_t *context = NULL;
    const char *url = NULL;
    svn_error_t *error = createReadContext(&context, &url, address, &authentication, &cancellation, pool);
    struct RepositoryReceiver receiver = {receive, baton, false};
    if (!error) {
        const svn_opt_revision_t target = readRevision(revision);
        error = library_svn_client_list4(url, &target, &target, NULL, svn_depth_immediates, SVN_DIRENT_ALL,
                                         FALSE, FALSE, receiveRepositoryEntry, &receiver, context, pool);
        if (!error && !receiver.isDirectory) {
            error = library_svn_error_create(SVN_ERR_NODE_UNEXPECTED_KIND, NULL, "The repository path is not a folder.");
        }
    }
    int result = error ? -1 : 0;
    if (error) reportError(error, message, messageSize);
    library_apr_pool_destroy(pool);
    return result;
#else
    return -1;
#endif
}

char *MSvnReadRepositoryFile(const char *address, long pegRevision, long revision, size_t limit, size_t *size,
                             MSvnAuthentication authentication, MSvnReadCancellation cancellation,
                             char *message, size_t messageSize) {
    if (!loadLibrary(message, messageSize)) return NULL;
#if __has_include(<subversion-1/svn_client.h>) && __has_include(<apr.h>)
    struct DiffPreview preview = {.limit = limit, .text = malloc(limit)};
    if (!preview.text) {
        snprintf(message, messageSize, "Could not allocate the file preview.");
        return NULL;
    }
    apr_pool_t *pool = library_svn_pool_create_ex(NULL, NULL);
    svn_client_ctx_t *context = NULL;
    const char *url = NULL;
    svn_error_t *error = createReadContext(&context, &url, address, &authentication, &cancellation, pool);
    if (!error) {
        const svn_opt_revision_t target = readRevision(revision);
        const svn_opt_revision_t peg = readRevision(pegRevision);
        svn_stream_t *stream = library_svn_stream_create(&preview, pool);
        library_svn_stream_set_write(stream, writeRepositoryPreview);
        error = library_svn_client_cat3(NULL, stream, url, &peg, &target, FALSE, context, pool, pool);
    }
    if (error) {
        reportError(error, message, messageSize);
        free(preview.text);
        preview.text = NULL;
    }
    *size = preview.size;
    library_apr_pool_destroy(pool);
    return preview.text;
#else
    return NULL;
#endif
}

#if __has_include(<subversion-1/svn_client.h>) && __has_include(<apr.h>)
static svn_error_t *receiveBaseRevision(void *baton, const char *path, const svn_client_info2_t *info,
                                       apr_pool_t *pool) {
    *(svn_revnum_t *)baton = info->rev;
    return NULL;
}

struct BlameReceiver {
    int (*receive)(void *, int64_t, long, const char *, const char *, size_t);
    void *baton;
};

static svn_error_t *receiveBlame(void *baton, apr_int64_t row, svn_revnum_t revision,
                                apr_hash_t *properties, svn_revnum_t mergedRevision, apr_hash_t *mergedProperties,
                                const char *mergedPath, const svn_string_t *line, svn_boolean_t local,
                                apr_pool_t *pool) {
    struct BlameReceiver *receiver = baton;
    if (receiver->receive(receiver->baton, row, revision,
                          readRevprop(properties, SVN_PROP_REVISION_AUTHOR), line->data, line->len)) {
        return library_svn_error_create(SVN_ERR_CANCELLED, NULL, "The file exceeds the annotation preview limit.");
    }
    return NULL;
}
#endif

long MSvnWorkingBaseRevision(const char *path) {
#if __has_include(<subversion-1/svn_client.h>) && __has_include(<apr.h>)
    char message[128];
    if (!loadLibrary(message, sizeof(message))) return -1;
    apr_pool_t *pool = library_svn_pool_create_ex(NULL, NULL);
    svn_client_ctx_t *context = NULL;
    svn_revnum_t rev = SVN_INVALID_REVNUM;
    const svn_opt_revision_t local = {.kind = svn_opt_revision_unspecified};
    svn_error_t *error = createContext(&context, pool);
    if (!error) {
        error = library_svn_client_info4(library_svn_dirent_canonicalize(path, pool), &local, &local,
                                         svn_depth_empty, FALSE, FALSE, FALSE, NULL,
                                         receiveBaseRevision, &rev, context, pool);
    }
    if (error) library_svn_error_clear(error);
    library_apr_pool_destroy(pool);
    return rev;
#else
    return -1;
#endif
}

#if __has_include(<subversion-1/svn_client.h>) && __has_include(<apr.h>)
static svn_error_t *writeFileContents(const char *source, const svn_opt_revision_t *peg,
                                      const svn_opt_revision_t *revision, bool expandKeywords,
                                      const char *destination, svn_client_ctx_t *context, apr_pool_t *pool) {
    svn_stream_t *stream = NULL;
    svn_error_t *error = library_svn_stream_open_writable(&stream, destination, pool, pool);
    if (error) return error;
    error = library_svn_client_cat3(NULL, stream, source, peg, revision, expandKeywords, context, pool, pool);
    svn_error_t *closeError = library_svn_stream_close(stream);
    if (!error) return closeError;
    if (closeError) library_svn_error_clear(closeError);
    return error;
}
#endif

int MSvnDownloadRepositoryFile(const char *address, long pegRevision, long revision, const char *destination,
                               MSvnAuthentication authentication, MSvnReadCancellation cancellation,
                               char *message, size_t messageSize) {
    if (!loadLibrary(message, messageSize)) return -1;
#if __has_include(<subversion-1/svn_client.h>) && __has_include(<apr.h>)
    apr_pool_t *pool = library_svn_pool_create_ex(NULL, NULL);
    svn_client_ctx_t *context = NULL;
    const char *url = NULL;
    svn_error_t *error = createReadContext(&context, &url, address, &authentication, &cancellation, pool);
    if (!error) {
        const svn_opt_revision_t peg = readRevision(pegRevision), target = readRevision(revision);
        error = writeFileContents(url, &peg, &target, false, destination, context, pool);
    }
    int result = error ? -1 : 0;
    if (error) reportError(error, message, messageSize);
    library_apr_pool_destroy(pool);
    return result;
#else
    return -1;
#endif
}

int MSvnDownloadBaseFile(const char *path, const char *destination, char *message, size_t messageSize) {
    if (!loadLibrary(message, messageSize)) return -1;
#if __has_include(<subversion-1/svn_client.h>) && __has_include(<apr.h>)
    apr_pool_t *pool = library_svn_pool_create_ex(NULL, NULL);
    svn_client_ctx_t *context = NULL;
    svn_error_t *error = createContext(&context, pool);
    if (!error) {
        const svn_opt_revision_t base = {.kind = svn_opt_revision_base};
        const char *target = library_svn_dirent_canonicalize(path, pool);
        error = writeFileContents(target, &base, &base, true, destination, context, pool);
    }
    int result = error ? -1 : 0;
    if (error) reportError(error, message, messageSize);
    library_apr_pool_destroy(pool);
    return result;
#else
    return -1;
#endif
}

int MSvnReadBlame(const char *address, long pegRevision, long revision, MSvnAuthentication authentication,
                  MSvnReadCancellation cancellation,
                  int (*receive)(void *, int64_t, long, const char *, const char *, size_t), void *baton,
                  char *message, size_t messageSize) {
    if (!loadLibrary(message, messageSize)) return -1;
#if __has_include(<subversion-1/svn_client.h>) && __has_include(<apr.h>)
    apr_pool_t *pool = library_svn_pool_create_ex(NULL, NULL);
    svn_client_ctx_t *context = NULL;
    const char *url = NULL;
    svn_error_t *error = createReadContext(&context, &url, address, &authentication, &cancellation, pool);
    if (!error) {
        const svn_opt_revision_t peg = readRevision(pegRevision), start = readRevision(1), end = readRevision(revision);
        struct BlameReceiver receiver = {receive, baton};
        error = library_svn_client_blame6(NULL, NULL, url, &peg, &start, &end,
            library_svn_diff_file_options_create(pool), FALSE, FALSE, receiveBlame, &receiver, context, pool);
    }
    int result = error ? -1 : 0;
    if (error) reportError(error, message, messageSize);
    library_apr_pool_destroy(pool);
    return result;
#else
    return -1;
#endif
}

#if __has_include(<subversion-1/svn_client.h>) && __has_include(<apr.h>)
struct ToolInfo {
    apr_pool_t *pool;
    const char *owner;
    const char *token;
    const char *uuid;
    svn_node_kind_t kind;
    svn_revnum_t lastChanged;
};

static svn_error_t *receiveToolInfo(void *baton, const char *path, const svn_client_info2_t *info, apr_pool_t *pool) {
    struct ToolInfo *result = baton;
    result->kind = info->kind;
    result->lastChanged = info->last_changed_rev;
    result->uuid = info->repos_UUID ? library_apr_pstrdup(result->pool, info->repos_UUID) : NULL;
    if (info->lock) {
        result->owner = info->lock->owner ? library_apr_pstrdup(result->pool, info->lock->owner) : NULL;
        result->token = info->lock->token ? library_apr_pstrdup(result->pool, info->lock->token) : NULL;
    }
    return NULL;
}

static svn_error_t *toolInfo(struct ToolInfo *info, const char *path, const svn_opt_revision_t *revision,
                             svn_client_ctx_t *context, apr_pool_t *pool) {
    info->pool = pool;
    return library_svn_client_info4(path, revision, revision, svn_depth_empty, FALSE, FALSE, FALSE, NULL,
                                    receiveToolInfo, info, context, pool);
}

struct CommitDirectory {
    const char *path;
    svn_revnum_t base;
};

struct CommitCheck {
    apr_pool_t *pool;
    apr_array_header_t *directories;
    const char *stale;
};

static svn_error_t *checkCommitCandidate(void *baton, const char *path, const svn_client_status_t *status,
                                         apr_pool_t *scratch) {
    struct CommitCheck *check = baton;
    MSvnPathState state = pathState(status);
    if (!status->versioned || status->file_external ||
        !((state >= MSvnPathModified && state <= MSvnPathReplaced) || state == MSvnPathMissing)) return NULL;
    if (remoteState(status) != MSvnPathClean) {
        check->stale = library_apr_pstrdup(check->pool, path);
        return library_svn_error_create(SVN_ERR_CEASE_INVOCATION, NULL, NULL);
    }
    if (status->kind == svn_node_dir && state != MSvnPathAdded && SVN_IS_VALID_REVNUM(status->revision)) {
        struct CommitDirectory *dir = library_apr_array_push(check->directories);
        *dir = (struct CommitDirectory){library_apr_pstrdup(check->pool, path), status->revision};
    }
    return NULL;
}

static svn_error_t *scanCommitCandidates(const char *target, bool remote, struct CommitCheck *check,
                                          svn_client_ctx_t *context, apr_pool_t *pool) {
    const svn_opt_revision_t revision = {.kind = remote ? svn_opt_revision_head : svn_opt_revision_working};
    return library_svn_client_status6(NULL, context, target, &revision, svn_depth_infinity, FALSE, remote,
                                      TRUE, FALSE, TRUE, FALSE, NULL, checkCommitCandidate, check, pool);
}

// A directory may be stale even when status -u sees no incoming file or property changes:
// committing a child advances the repository directory without updating its local base.
static svn_error_t *directoryCommitIsStale(bool *stale, struct CommitDirectory dir, bool remote,
                                            svn_client_ctx_t *context, apr_pool_t *pool) {
    if (remote) {
        const char *url = NULL;
        struct ToolInfo info = {0};
        const svn_opt_revision_t head = {.kind = svn_opt_revision_head};
        svn_error_t *error = library_svn_client_url_from_path2(&url, dir.path, context, pool, pool);
        if (!error && url) error = toolInfo(&info, url, &head, context, pool);
        *stale = !error && url && info.lastChanged > dir.base;
        return error;
    }
    svn_wc_revision_status_t *summary = NULL;
    svn_error_t *error = library_svn_wc_revision_status2(&summary, context->wc_ctx, dir.path, NULL, TRUE,
                                                         context->cancel_func, context->cancel_baton, pool, pool);
    *stale = !error && !summary->switched && summary->max_rev > dir.base;
    return error;
}

struct LockNotification {
    bool failed;
    char *message;
    size_t size;
};

static void reportLockError(void *baton, const svn_wc_notify_t *event, apr_pool_t *pool) {
    struct LockNotification *result = baton;
    if (event->action == svn_wc_notify_failed_lock || event->action == svn_wc_notify_failed_unlock) {
        char buffer[512];
        result->failed = true;
        snprintf(result->message, result->size, "%s", event->err
                 ? library_svn_err_best_message(event->err, buffer, sizeof(buffer)) : "The repository rejected the lock operation.");
    }
}

struct PatchTargets {
    const MSvnToolCommand *command;
    struct OperationEvents *events;
    const char *folder;
};

static bool patchPathIsSafe(const char *path) {
    if (!path || !*path || *path == '/') return false;
    for (const char *component = path; component;) {
        const char *separator = strchr(component, '/');
        size_t length = separator ? (size_t)(separator - component) : strlen(component);
        if ((length == 2 && strncmp(component, "..", length) == 0)
            || (length == 4 && strncasecmp(component, ".svn", length) == 0)) return false;
        component = separator ? separator + 1 : NULL;
    }
    return true;
}

static svn_error_t *filterPatchTarget(void *baton, svn_boolean_t *filtered, const char *path,
                                      const char *patched, const char *rejected, apr_pool_t *pool) {
    struct PatchTargets *targets = baton;
    if (!patchPathIsSafe(path)) {
        *filtered = TRUE;
        if (path && targets->events->notify) {
            targets->events->notify(targets->events->baton, path, MSvnPathSkipped);
        }
        return NULL;
    }
    if (targets->command->preview) {
        *filtered = FALSE;
        return NULL;
    }
    const char *absolute = library_svn_dirent_join(targets->folder, path, pool);
    *filtered = TRUE;
    for (int index = 0; index < targets->command->selectedCount; index++) {
        const char *selected = targets->command->selected[index];
        if (strcmp(absolute, selected) == 0 || strcmp(path, selected) == 0) {
            *filtered = FALSE;
            break;
        }
    }
    return NULL;
}

static svn_error_t *runAdvancedTool(MSvnToolCommand command, const char *target, svn_client_ctx_t *context,
                                    struct OperationEvents *events, struct CommitReceipt *receipt,
                                    struct LockNotification *lockResult, apr_pool_t *pool) {
    const svn_opt_revision_t head = readRevision(-1);
    const svn_opt_revision_t first = readRevision(command.firstRevision);
    const svn_opt_revision_t last = readRevision(command.lastRevision);
    const svn_opt_revision_t local = {.kind = svn_opt_revision_unspecified};
    apr_array_header_t *paths = library_apr_array_make(pool, 1, sizeof(const char *));
    *(const char **)library_apr_array_push(paths) = target;

    switch (command.kind) {
        case MSvnToolUpdateRevision: {
            svn_error_t *error = NULL;
            if (last.kind == svn_opt_revision_number) {
                const char *url = NULL;
                svn_node_kind_t kind;
                struct ToolInfo info = {0};
                error = library_svn_client_url_from_path2(&url, target, context, pool, pool);
                if (error) return error;
                if (!url) return library_svn_error_create(SVN_ERR_WC_PATH_NOT_FOUND, NULL, "This item is no longer versioned.");
                error = library_svn_wc_read_kind2(&kind, context->wc_ctx, target, TRUE, FALSE, pool);
                if (!error) error = toolInfo(&info, url, &last, context, pool);
                if (error) return error;
                if (kind != info.kind || info.kind == svn_node_none)
                    return library_svn_error_create(SVN_ERR_NODE_UNEXPECTED_KIND, NULL, "The requested revision does not contain this item with the same node kind.");
            }
            apr_array_header_t *revisions = NULL;
            error = library_svn_client_update4(&revisions, paths, &last, svn_depth_unknown,
                                                 FALSE, TRUE, FALSE, TRUE, FALSE, context, pool);
            if (!error && revisions && revisions->nelts == 1) receipt->revision = APR_ARRAY_IDX(revisions, 0, svn_revnum_t);
            return error;
        }
        case MSvnToolCopy: {
            const char *source = NULL, *destination = NULL;
            svn_error_t *error = library_svn_uri_canonicalize_safe(&source, NULL, command.source, pool, pool);
            if (!error) error = library_svn_uri_canonicalize_safe(&destination, NULL, command.destination, pool, pool);
            if (error) return error;
            apr_array_header_t *sources = library_apr_array_make(pool, 1, sizeof(svn_client_copy_source_t *));
            svn_client_copy_source_t copy = {.path = source, .revision = &last, .peg_revision = &last};
            *(svn_client_copy_source_t **)library_apr_array_push(sources) = &copy;
            context->log_msg_func3 = provideLogMessage;
            context->log_msg_baton3 = (void *)command.comment;
            return library_svn_client_copy7(sources, destination, FALSE, FALSE, TRUE, FALSE,
                FALSE, NULL, NULL, recordCommit, receipt, context, pool);
        }
        case MSvnToolSwitch: {
            const char *url = NULL;
            svn_error_t *error = library_svn_uri_canonicalize_safe(&url, NULL, command.source, pool, pool);
            struct ToolInfo source = {0}, destination = {0};
            if (!error) error = toolInfo(&source, target, &local, context, pool);
            if (!error) error = toolInfo(&destination, url, &last, context, pool);
            if (error) return error;
            if (!source.uuid || !destination.uuid || strcmp(source.uuid, destination.uuid) || destination.kind != svn_node_dir) {
                return library_svn_error_create(SVN_ERR_ILLEGAL_TARGET, NULL, "Choose a directory in the same repository.");
            }
            return library_svn_client_switch3(&receipt->revision, target, url, &last, &last,
                svn_depth_unknown, FALSE, TRUE, FALSE, FALSE, context, pool);
        }
        case MSvnToolMerge: {
            const char *url = NULL;
            svn_error_t *error = library_svn_uri_canonicalize_safe(&url, NULL, command.source, pool, pool);
            if (error) return error;
            apr_array_header_t *ranges = library_apr_array_make(pool, 1, sizeof(svn_opt_revision_range_t *));
            svn_opt_revision_range_t range = {first, last};
            *(svn_opt_revision_range_t **)library_apr_array_push(ranges) = &range;
            return library_svn_client_merge_peg5(url, ranges, &head, target, svn_depth_infinity,
                FALSE, FALSE, FALSE, FALSE, command.preview, FALSE, NULL, context, pool);
        }
        case MSvnToolLock:
        case MSvnToolUnlock:
            context->notify_func2 = reportLockError;
            context->notify_baton2 = lockResult;
            return command.kind == MSvnToolLock
                ? library_svn_client_lock(paths, command.comment, FALSE, context, pool)
                : library_svn_client_unlock(paths, FALSE, context, pool);
        case MSvnToolChangelist: {
            if (command.selectedCount) {
                for (int index = 0; index < command.selectedCount; index++) {
                    const char *selected = library_svn_dirent_canonicalize(command.selected[index], pool);
                    if (!library_svn_dirent_is_ancestor(target, selected)) {
                        return library_svn_error_create(SVN_ERR_ILLEGAL_TARGET, NULL, "Invalid changelist target.");
                    }
                }
                paths = library_apr_array_make(pool, command.selectedCount, sizeof(const char *));
                for (int index = 0; index < command.selectedCount; index++) {
                    *(const char **)library_apr_array_push(paths) = library_svn_dirent_canonicalize(command.selected[index], pool);
                }
            }
            return command.comment && *command.comment
                ? library_svn_client_add_to_changelist(paths, command.comment, svn_depth_empty, NULL, context, pool)
                : library_svn_client_remove_from_changelists(paths, svn_depth_empty, NULL, context, pool);
        }
        case MSvnToolCreatePatch: {
            svn_stream_t *stream = NULL;
            svn_error_t *error = library_svn_stream_open_writable(&stream, command.destination, pool, pool);
            if (error) return error;
            const svn_opt_revision_t base = {.kind = svn_opt_revision_base}, working = {.kind = svn_opt_revision_working};
            struct stat info;
            const char *relative = stat(target, &info) == 0 && S_ISDIR(info.st_mode) ? target : library_svn_dirent_dirname(target, pool);
            error = library_svn_client_diff7(NULL, target, &base, target, &working, relative, svn_depth_infinity,
                TRUE, FALSE, FALSE, FALSE, FALSE, FALSE, FALSE, FALSE, FALSE, "UTF-8",
                stream, library_svn_stream_empty(pool), NULL, context, pool);
            svn_error_t *closeError = library_svn_stream_close(stream);
            if (!error) return closeError;
            if (closeError) library_svn_error_clear(closeError);
            return error;
        }
        case MSvnToolApplyPatch: {
            struct PatchTargets filter = {&command, events, target};
            return library_svn_client_patch(command.source, target, command.preview, 0,
                FALSE, FALSE, TRUE, filterPatchTarget, &filter, context, pool);
        }
    }
    return library_svn_error_create(SVN_ERR_ILLEGAL_TARGET, NULL, "Unsupported SVN operation.");
}
#endif

MSvnOperationResult MSvnExecuteTool(MSvnToolCommand command, MSvnAuthentication authentication,
                                    void (*notify)(void *, const char *, MSvnPathState), void *baton,
                                    char *message, size_t messageSize) {
    MSvnOperationResult result = {MSvnOperationFailed, -1, MSvnFailureOther};
    if (!loadLibrary(message, messageSize)) return result;
#if __has_include(<subversion-1/svn_client.h>) && __has_include(<apr.h>)
    apr_pool_t *pool = library_svn_pool_create_ex(NULL, NULL);
    svn_client_ctx_t *context = NULL;
    struct OperationEvents events = {notify, baton, false};
    struct CommitReceipt receipt = {SVN_INVALID_REVNUM, message, messageSize};
    struct LockNotification lockResult = {false, message, messageSize};
    svn_error_t *error = createContext(&context, pool);
    if (!error) {
        configureAuthentication(context, &authentication, pool);
        context->notify_func2 = reportOperationEvent;
        context->notify_baton2 = &events;
        error = runAdvancedTool(command, library_svn_dirent_canonicalize(command.workingPath, pool),
                                 context, &events, &receipt, &lockResult, pool);
    }
    if (error) {
        result.failure = workingFailure(error);
        reportError(error, message, messageSize);
    }
    if ((!error && !lockResult.failed) || SVN_IS_VALID_REVNUM(receipt.revision)) {
        result.status = events.conflicts ? MSvnOperationConflicts : MSvnOperationSucceeded;
        result.revision = receipt.revision;
    }
    library_apr_pool_destroy(pool);
#endif
    return result;
}

int MSvnExportBaseDirectory(const char *path, const char *destination, char *message, size_t messageSize) {
    if (!loadLibrary(message, messageSize)) return -1;
#if __has_include(<subversion-1/svn_client.h>) && __has_include(<apr.h>)
    apr_pool_t *pool = library_svn_pool_create_ex(NULL, NULL);
    svn_client_ctx_t *context = NULL;
    const svn_opt_revision_t revision = {.kind = svn_opt_revision_base};
    svn_error_t *error = createContext(&context, pool);
    if (!error) error = library_svn_client_export5(NULL, library_svn_dirent_canonicalize(path, pool),
        library_svn_dirent_canonicalize(destination, pool), &revision, &revision, FALSE, TRUE, FALSE,
        svn_depth_infinity, NULL, context, pool);
    int result = error ? -1 : 0;
    if (error) reportError(error, message, messageSize);
    library_apr_pool_destroy(pool);
    return result;
#else
    return -1;
#endif
}

int MSvnReadRepositoryLock(const char *path, const char *address, MSvnAuthentication authentication,
                           char *owner, size_t ownerSize, int *heldLocally, char *message, size_t messageSize) {
    if (!loadLibrary(message, messageSize)) return -1;
#if __has_include(<subversion-1/svn_client.h>) && __has_include(<apr.h>)
    apr_pool_t *pool = library_svn_pool_create_ex(NULL, NULL);
    svn_client_ctx_t *context = NULL;
    const char *url = NULL;
    svn_error_t *error = createReadContext(&context, &url, address, &authentication, &(MSvnReadCancellation){0}, pool);
    const svn_opt_revision_t local = {.kind = svn_opt_revision_unspecified};
    const svn_opt_revision_t head = readRevision(-1);
    struct ToolInfo localInfo = {0}, remoteInfo = {0};
    if (!error) error = toolInfo(&localInfo, library_svn_dirent_canonicalize(path, pool), &local, context, pool);
    if (!error) error = toolInfo(&remoteInfo, url, &head, context, pool);
    if (!error) {
        snprintf(owner, ownerSize, "%s", remoteInfo.owner ? remoteInfo.owner : "");
        *heldLocally = localInfo.token && remoteInfo.token && strcmp(localInfo.token, remoteInfo.token) == 0;
    }
    int result = error ? -1 : 0;
    if (error) reportError(error, message, messageSize);
    library_apr_pool_destroy(pool);
    return result;
#else
    return -1;
#endif
}

MSvnOperationResult MSvnUpdate(const char *target, MSvnAuthentication authentication,
                               void (*notify)(void *, const char *, MSvnPathState), void *baton,
                               char *message, size_t messageSize) {
#if __has_include(<subversion-1/svn_client.h>) && __has_include(<apr.h>)
    if (loadLibrary(message, messageSize)) {
        struct OperationEvents events = {notify, baton, false};
        return runWorkingCopyOperation(&target, NULL, 1, NULL, authentication, &events, message, messageSize);
    }
#else
    loadLibrary(message, messageSize);
#endif
    return (MSvnOperationResult){MSvnOperationFailed, -1, MSvnFailureOther};
}

char *MSvnOutOfDateCommitPath(const char *path, MSvnAuthentication authentication, MSvnReadCancellation cancellation) {
#if __has_include(<subversion-1/svn_client.h>) && __has_include(<apr.h>)
    char message[128];
    if (!loadLibrary(message, sizeof(message))) return NULL;
    apr_pool_t *pool = library_svn_pool_create_ex(NULL, NULL);
    apr_pool_t *scratch = library_svn_pool_create_ex(pool, NULL);
    const char *target = library_svn_dirent_canonicalize(path, pool);
    struct CommitCheck check = {pool, library_apr_array_make(pool, 4, sizeof(struct CommitDirectory)), NULL};
    svn_client_ctx_t *context = NULL;
    svn_error_t *error = createContext(&context, pool);
    if (!error) {
        configureAuthentication(context, &authentication, pool);
        context->cancel_func = cancelRepositoryRead;
        context->cancel_baton = &cancellation;
        error = scanCommitCandidates(target, true, &check, context, scratch);
        bool remote = !error;
        if (error && !check.stale && !(cancellation.isCancelled && cancellation.isCancelled(cancellation.baton))) {
            // The commit form also works offline or before the first sign-in.
            library_svn_error_clear(error);
            check.directories->nelts = 0;
            library_apr_pool_clear(scratch);
            error = scanCommitCandidates(target, false, &check, context, scratch);
        }
        for (int i = 0; !error && !check.stale && i < check.directories->nelts; i++) {
            struct CommitDirectory dir = APR_ARRAY_IDX(check.directories, i, struct CommitDirectory);
            library_apr_pool_clear(scratch);
            bool stale = false;
            error = directoryCommitIsStale(&stale, dir, remote, context, scratch);
            if (stale) check.stale = dir.path;
        }
    }
    if (error) library_svn_error_clear(error);
    char *result = check.stale ? strdup(check.stale) : NULL;
    library_apr_pool_destroy(pool);
    return result;
#else
    return NULL;
#endif
}

MSvnOperationResult MSvnCommit(const char *const *paths, const MSvnPathState *states, int count, const char *logMessage,
                               MSvnAuthentication authentication,
                               void (*notify)(void *, const char *, MSvnPathState), void *baton,
                               char *message, size_t messageSize) {
    if (count <= 0) {
        snprintf(message, messageSize, "Select at least one change to commit.");
        return (MSvnOperationResult){MSvnOperationFailed, -1, MSvnFailureOther};
    }
#if __has_include(<subversion-1/svn_client.h>) && __has_include(<apr.h>)
    if (loadLibrary(message, messageSize)) {
        struct OperationEvents events = {notify, baton, false};
        return runWorkingCopyOperation(paths, states, count, logMessage, authentication, &events, message, messageSize);
    }
#else
    loadLibrary(message, messageSize);
#endif
    return (MSvnOperationResult){MSvnOperationFailed, -1, MSvnFailureOther};
}

int MSvnReadStatus(const char *path, void (*receive)(void *, const char *, MSvnPathState, int),
                   void *baton, char *message, size_t messageSize) {
    if (!loadLibrary(message, messageSize)) return -1;
#if __has_include(<subversion-1/svn_client.h>) && __has_include(<apr.h>)
    apr_pool_t *pool = library_svn_pool_create_ex(NULL, NULL);
    svn_client_ctx_t *context = NULL;
    svn_error_t *error = createContext(&context, pool);
    struct StatusReceiver receiver = {receive, baton};
    if (!error) error = readStatus(library_svn_dirent_canonicalize(path, pool), svn_depth_infinity, &receiver, context, pool);
    int result = error ? -1 : 0;
    if (error) reportError(error, message, messageSize);
    library_apr_pool_destroy(pool);
    return result;
#else
    return -1;
#endif
}

MSvnFailureKind MSvnPreparePath(const char *path, MSvnPathState expectedState, char *message, size_t messageSize) {
    if (!loadLibrary(message, messageSize)) return MSvnFailureOther;
#if __has_include(<subversion-1/svn_client.h>) && __has_include(<apr.h>)
    apr_pool_t *pool = library_svn_pool_create_ex(NULL, NULL);
    svn_client_ctx_t *context = NULL;
    const char *target = library_svn_dirent_canonicalize(path, pool);
    svn_error_t *error = createContext(&context, pool);
    MSvnPathState current = MSvnPathClean;
    struct StatusReceiver receiver = {readCurrentState, &current};
    if (!error) error = readStatus(target, svn_depth_empty, &receiver, context, pool);
    if (!error && current == expectedState && current == MSvnPathMissing) {
        apr_array_header_t *targets = library_apr_array_make(pool, 1, sizeof(const char *));
        *(const char **)library_apr_array_push(targets) = target;
        error = library_svn_client_delete4(targets, FALSE, TRUE, NULL, NULL, NULL, context, pool);
    } else if (!error) {
        error = library_svn_error_create(SVN_ERR_WC_PATH_UNEXPECTED_STATUS, NULL,
            "This item's status changed. Refresh the list before preparing it.");
    }
    MSvnFailureKind result = workingFailure(error);
    if (error) reportError(error, message, messageSize);
    library_apr_pool_destroy(pool);
    return result;
#else
    return MSvnFailureOther;
#endif
}

#if __has_include(<subversion-1/svn_client.h>) && __has_include(<apr.h>)
struct AdditionCandidate {
    bool directory;
    bool eligible;
};

static int checkAdditionCandidate(void *baton, const MSvnWorkingStatus *row) {
    struct AdditionCandidate *candidate = baton;
    candidate->eligible = row->local == MSvnPathUnversioned && !row->external
        && row->directory == candidate->directory;
    return 0;
}

static void countAddedPaths(void *baton, const svn_wc_notify_t *notification, apr_pool_t *pool) {
    if (notification->action == svn_wc_notify_add) ++*(int *)baton;
}
#endif

MSvnFailureKind MSvnAddPaths(const char *root, const char *const *paths, const int *directories,
                             int count, int autoProperties, int *added, int *failedIndex,
                             char *message, size_t messageSize) {
    *added = 0;
    *failedIndex = 0;
    if (!loadLibrary(message, messageSize)) return MSvnFailureOther;
#if __has_include(<subversion-1/svn_client.h>) && __has_include(<apr.h>)
    apr_pool_t *pool = library_svn_pool_create_ex(NULL, NULL);
    apr_pool_t *scratch = library_svn_pool_create_ex(pool, NULL);
    svn_client_ctx_t *context = NULL;
    svn_error_t *error = createAdditionContext(&context, pool);
    if (!error) {
        context->notify_func2 = countAddedPaths;
        context->notify_baton2 = added;
    }
    root = library_svn_dirent_canonicalize(root, pool);
    char physicalRoot[PATH_MAX];
    if (!error && !realpath(root, physicalRoot)) {
        error = library_svn_error_create(SVN_ERR_WC_NOT_WORKING_COPY, NULL,
                                         "The working copy is no longer accessible.");
    }
    for (int index = 0; !error && index < count; index++) {
        *failedIndex = index;
        library_apr_pool_clear(scratch);
        const char *target = library_svn_dirent_canonicalize(paths[index], scratch);
        const char *parent = library_svn_dirent_dirname(target, scratch);
        const char *relativeParent = library_svn_dirent_skip_ancestor(root, parent);
        char actualParent[PATH_MAX];
        const char *actualRoot = NULL;
        struct AdditionCandidate candidate = {directories[index] != 0, false};
        // The working-copy root may itself have an alias, such as macOS's /var.
        // Reject symlink traversal inside that root when revalidating the selection.
        if (relativeParent && realpath(parent, actualParent)
            && strcmp(library_svn_dirent_join(physicalRoot, relativeParent, scratch), actualParent) == 0) {
            error = library_svn_client_get_wc_root(&actualRoot, target, context, scratch, scratch);
        }
        if (!error && actualRoot && strcmp(root, actualRoot) == 0) {
            struct WorkingStatusReceiver receiver = {checkAdditionCandidate, &candidate, false};
            error = expandedWorkingStatus(target, root, false, &receiver, context, scratch);
        }
        if (!error && !candidate.eligible) {
            error = library_svn_error_create(SVN_ERR_WC_PATH_UNEXPECTED_STATUS, NULL,
                "This item is no longer an eligible unversioned path. Refresh the list and try again.");
        }
        if (!error) {
            error = library_svn_client_add5(target, svn_depth_empty, FALSE, FALSE, !autoProperties, TRUE,
                                           context, scratch);
        }
    }
    MSvnFailureKind result = workingFailure(error);
    if (error) reportError(error, message, messageSize);
    library_apr_pool_destroy(pool);
    return result;
#else
    return MSvnFailureOther;
#endif
}

int MSvnExpandedWorkingStatusRead(const char *path, int recursive,
                                  int (*receive)(void *, const MSvnWorkingStatus *), void *baton,
                                  char *message, size_t messageSize) {
    if (!loadLibrary(message, messageSize)) return -1;
#if __has_include(<subversion-1/svn_client.h>) && __has_include(<apr.h>)
    apr_pool_t *pool = library_svn_pool_create_ex(NULL, NULL);
    svn_client_ctx_t *context = NULL;
    struct WorkingStatusReceiver receiver = {receive, baton, false};
    const char *target = library_svn_dirent_canonicalize(path, pool);
    const char *root;
    svn_error_t *error = createAdditionContext(&context, pool);
    if (!error) error = library_svn_client_get_wc_root(&root, target, context, pool, pool);
    if (!error) error = expandedWorkingStatus(target, root, recursive, &receiver, context, pool);
    int result = error ? -1 : 0;
    if (error) reportError(error, message, messageSize);
    library_apr_pool_destroy(pool);
    return result;
#else
    return -1;
#endif
}

int MSvnWorkingStatusRead(const char *path, int recursive, int remote, MSvnAuthentication authentication,
                          int (*receive)(void *, const MSvnWorkingStatus *), void *baton,
                          char *message, size_t messageSize) {
    if (!loadLibrary(message, messageSize)) return -1;
#if __has_include(<subversion-1/svn_client.h>) && __has_include(<apr.h>)
    apr_pool_t *pool = library_svn_pool_create_ex(NULL, NULL);
    svn_client_ctx_t *context = NULL;
    struct WorkingStatusReceiver receiver = {receive, baton, false};
    svn_error_t *error = createContext(&context, pool);
    if (!error && remote) configureAuthentication(context, &authentication, pool);
    if (!error) error = workingStatus(library_svn_dirent_canonicalize(path, pool), recursive, remote, &receiver, context, pool);
    if (error && receiver.stopped) {
        library_svn_error_clear(error);
        error = NULL;
    }
    int result = error ? -1 : 0;
    if (error) reportError(error, message, messageSize);
    library_apr_pool_destroy(pool);
    return result;
#else
    return -1;
#endif
}

int MSvnHasRevertibleChanges(const char *path) {
#if __has_include(<subversion-1/svn_client.h>) && __has_include(<apr.h>)
    char message[128];
    if (!loadLibrary(message, sizeof(message))) return -1;
    apr_pool_t *pool = library_svn_pool_create_ex(NULL, NULL);
    svn_client_ctx_t *context = NULL;
    struct WorkingStatusReceiver receiver = {hasRevertibleStatus, NULL, false};
    svn_error_t *error = createContext(&context, pool);
    if (!error) {
        uint64_t deadline = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + 75000000;
        context->cancel_func = checkStatusBudget;
        context->cancel_baton = &deadline;
        error = workingStatus(library_svn_dirent_canonicalize(path, pool), true, false, &receiver, context, pool);
    }
    int result = receiver.stopped ? 1 : error ? -1 : 0;
    if (error) library_svn_error_clear(error);
    library_apr_pool_destroy(pool);
    return result;
#else
    return -1;
#endif
}

static int claimWorkingWrite(const char *lockPath, bool create) {
    int flags = O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK | (create ? O_RDWR | O_CREAT : O_RDONLY);
    int descriptor = open(lockPath, flags, S_IRUSR | S_IWUSR);
    if (descriptor < 0) return -1;
    struct stat info;
    if (fstat(descriptor, &info) != 0 || !S_ISREG(info.st_mode)) {
        close(descriptor);
        return -1;
    }
    if (flock(descriptor, LOCK_EX | LOCK_NB) == 0) return descriptor;
    int failure = errno;
    close(descriptor);
    return failure == EWOULDBLOCK ? -2 : -1;
}

int MSvnClaimWorkingWrite(const char *lockPath) {
    return claimWorkingWrite(lockPath, true);
}

int MSvnWorkingWriteIsActive(const char *lockPath) {
    int descriptor = claimWorkingWrite(lockPath, false);
    if (descriptor >= 0) close(descriptor);
    return descriptor == -2;
}

int MSvnWorkingRevert(const char *path, MSvnPathState expected, int recursive, int metadataOnly,
                      char *message, size_t messageSize) {
    if (!loadLibrary(message, messageSize)) return -1;
#if __has_include(<subversion-1/svn_client.h>) && __has_include(<apr.h>)
    apr_pool_t *pool = library_svn_pool_create_ex(NULL, NULL);
    svn_client_ctx_t *context = NULL;
    const char *target = library_svn_dirent_canonicalize(path, pool);
    svn_error_t *error = createContext(&context, pool);
    MSvnPathState current = MSvnPathClean;
    struct StatusReceiver receiver = {readCurrentState, &current};
    if (!error) error = readStatus(target, svn_depth_empty, &receiver, context, pool);
    if (!error && (!revertible(current) || current != expected)) {
        error = library_svn_error_create(SVN_ERR_WC_PATH_UNEXPECTED_STATUS, NULL,
                                         "The selected item changed status. Refresh and review the working copy.");
    }
    if (!error) {
        apr_array_header_t *paths = library_apr_array_make(pool, 1, sizeof(const char *));
        *(const char **)library_apr_array_push(paths) = target;
        error = library_svn_client_revert4(paths, recursive ? svn_depth_infinity : svn_depth_empty,
                                           NULL, FALSE, metadataOnly != 0, TRUE, context, pool);
    }
    int result = error ? -1 : 0;
    if (error) reportError(error, message, messageSize);
    library_apr_pool_destroy(pool);
    return result;
#else
    return -1;
#endif
}

MSvnFailureKind MSvnWorkingCleanup(const char *path, MSvnCleanupOptions options, char *message, size_t messageSize) {
    if (!loadLibrary(message, messageSize)) return MSvnFailureOther;
#if __has_include(<subversion-1/svn_client.h>) && __has_include(<apr.h>)
    apr_pool_t *pool = library_svn_pool_create_ex(NULL, NULL);
    svn_client_ctx_t *context = NULL;
    const char *target = library_svn_dirent_canonicalize(path, pool);
    const char *root = NULL;
    svn_error_t *error = createContext(&context, pool);
    if (!error) error = library_svn_client_get_wc_root(&root, target, context, pool, pool);
    if (!error && strcmp(root, target) != 0) {
        error = library_svn_error_create(SVN_ERR_ILLEGAL_TARGET, NULL, "Select the working copy root for cleanup.");
    }
    if (!error && options.recoverStatus) {
        error = library_svn_client_cleanup2(target, options.breakLocks, options.fixTimestamps,
                                            FALSE, options.vacuumPristines, FALSE, context, pool);
    } else if (!error && (options.fixTimestamps || options.vacuumPristines)) {
        error = library_svn_client_vacuum(target, FALSE, FALSE, options.fixTimestamps,
                                          options.vacuumPristines, FALSE, context, pool);
    }
    MSvnFailureKind result = workingFailure(error);
    if (error) reportError(error, message, messageSize);
    library_apr_pool_destroy(pool);
    return result;
#else
    return MSvnFailureOther;
#endif
}

#if __has_include(<subversion-1/svn_client.h>) && __has_include(<apr.h>)
struct ExternalRoots {
    const char *root;
    void (*receive)(void *, const char *);
    void *baton;
};

static svn_error_t *receiveExternalRoot(void *baton, const char *path, const svn_client_info2_t *info, apr_pool_t *pool) {
    struct ExternalRoots *roots = baton;
    if (info->kind == svn_node_dir && info->wc_info && info->wc_info->wcroot_abspath &&
        strcmp(info->wc_info->wcroot_abspath, path) == 0 && strcmp(path, roots->root) != 0) {
        roots->receive(roots->baton, path);
    }
    return NULL;
}
#endif

int MSvnListWorkingExternals(const char *path, void (*receive)(void *, const char *), void *baton,
                             char *message, size_t messageSize) {
    if (!loadLibrary(message, messageSize)) return -1;
#if __has_include(<subversion-1/svn_client.h>) && __has_include(<apr.h>)
    apr_pool_t *pool = library_svn_pool_create_ex(NULL, NULL);
    svn_client_ctx_t *context = NULL;
    const char *target = library_svn_dirent_canonicalize(path, pool);
    const svn_opt_revision_t unspecified = {.kind = svn_opt_revision_unspecified};
    struct ExternalRoots roots = {target, receive, baton};
    svn_error_t *error = createContext(&context, pool);
    if (!error) {
        error = library_svn_client_info4(target, &unspecified, &unspecified, svn_depth_infinity,
            FALSE, FALSE, TRUE, NULL, receiveExternalRoot, &roots, context, pool);
    }
    int result = error ? -1 : 0;
    if (error) reportError(error, message, messageSize);
    library_apr_pool_destroy(pool);
    return result;
#else
    return -1;
#endif
}

int MSvnReadItemState(const char *path, MSvnItemState *state, char *message, size_t messageSize) {
    *state = MSvnItemUnavailable;
    if (!loadLibrary(message, messageSize)) return -1;
#if __has_include(<subversion-1/svn_client.h>) && __has_include(<apr.h>)
    apr_pool_t *pool = library_svn_pool_create_ex(NULL, NULL);
    svn_client_ctx_t *context = NULL;
    struct ItemStatus status = {MSvnItemUnavailable, false};
    svn_error_t *error = createContext(&context, pool);
    const char *target = library_svn_dirent_canonicalize(path, pool);
    if (!error) error = readItemStatus(target, &status, context, pool);
    if (error && library_svn_error_find_cause(error, SVN_ERR_WC_PATH_NOT_FOUND)) {
        struct stat info;
        if (lstat(target, &info) == 0) {
            // SVN has no row for a local item below an unversioned directory.
            library_svn_error_clear(error);
            error = NULL;
            status.state = MSvnItemUnversioned;
        }
    }
    int result = error ? -1 : 0;
    if (error) reportError(error, message, messageSize);
    *state = status.state;
    library_apr_pool_destroy(pool);
    return result;
#else
    return -1;
#endif
}

int MSvnReadProperties(const char *path, void (*receive)(void *, const char *, const char *, MSvnPropertyValue),
                       void *baton, char *message, size_t messageSize) {
    if (!loadLibrary(message, messageSize)) return -1;
#if __has_include(<subversion-1/svn_client.h>) && __has_include(<apr.h>)
    apr_pool_t *pool = library_svn_pool_create_ex(NULL, NULL);
    svn_client_ctx_t *context = NULL;
    const char *target = library_svn_dirent_canonicalize(path, pool);
    svn_error_t *error = createContext(&context, pool);
    const svn_opt_revision_t working = {.kind = svn_opt_revision_working};
    struct PropertyReceiver receiver = {receive, baton};
    if (!error) {
        error = library_svn_client_proplist4(target, &working, &working, svn_depth_empty,
                                            NULL, TRUE, receiveProperties, &receiver, context, pool);
    }
    int result = error ? -1 : 0;
    if (error) reportError(error, message, messageSize);
    library_apr_pool_destroy(pool);
    return result;
#else
    return -1;
#endif
}

int MSvnIgnorePatternMatches(const char *pattern, const char *name) {
#if __has_include(<subversion-1/svn_client.h>) && __has_include(<apr.h>)
    char message[128];
    if (!loadLibrary(message, sizeof(message))) return 0;
    apr_pool_t *pool = library_svn_pool_create_ex(NULL, NULL);
    apr_array_header_t *patterns = library_apr_array_make(pool, 1, sizeof(const char *));
    *(const char **)library_apr_array_push(patterns) = pattern;
    int result = library_svn_wc_match_ignore_list(name, patterns, pool);
    library_apr_pool_destroy(pool);
    return result;
#else
    return 0;
#endif
}

#if __has_include(<subversion-1/svn_client.h>) && __has_include(<apr.h>)
static bool propertyEquals(const svn_string_t *left, const svn_string_t *right) {
    if (!left || !right) return left == right;
    return left->len == right->len && (!left->len || memcmp(left->data, right->data, left->len) == 0);
}

static svn_error_t *getWorkingProperty(const svn_string_t **value, const char *folder, const char *name,
                                       svn_client_ctx_t *context, apr_pool_t *pool) {
    apr_hash_t *properties = NULL;
    const svn_opt_revision_t working = {.kind = svn_opt_revision_working};
    svn_error_t *error = library_svn_client_propget5(&properties, NULL, name, folder, &working, &working,
                                                    NULL, svn_depth_empty, NULL, context, pool, pool);
    *value = error ? NULL : library_apr_hash_get(properties, folder, APR_HASH_KEY_STRING);
    return error;
}

static svn_error_t *validateKeepLocalTarget(const char *folder, const char *target, const char *name,
                                          svn_client_ctx_t *context, apr_pool_t *pool) {
    const char *folderRoot = NULL, *targetRoot = NULL;
    bool immediate = strcmp(library_svn_dirent_dirname(target, pool), folder) == 0;
    bool recursive = strcmp(name, SVN_PROP_INHERITABLE_IGNORES) == 0
        && strcmp(target, folder) != 0 && library_svn_dirent_is_ancestor(folder, target);
    if ((!immediate || strcmp(name, SVN_PROP_IGNORE) != 0) && !recursive) {
        return library_svn_error_create(SVN_ERR_ILLEGAL_TARGET, NULL, "The ignore rule does not cover the selected item.");
    }
    svn_error_t *error = library_svn_client_get_wc_root(&folderRoot, folder, context, pool, pool);
    if (!error) error = library_svn_client_get_wc_root(&targetRoot, target, context, pool, pool);
    if (!error && (strcmp(folderRoot, targetRoot) != 0 || strcmp(target, targetRoot) == 0)) {
        return library_svn_error_create(SVN_ERR_ILLEGAL_TARGET, NULL, "A working copy root cannot be removed this way.");
    }
    struct stat info;
    if (!error && lstat(target, &info) != 0) {
        return library_svn_error_create(SVN_ERR_WC_PATH_NOT_FOUND, NULL, "The local item is no longer available.");
    }
    struct ItemStatus status = {MSvnItemUnavailable, false};
    if (!error) error = readItemStatus(target, &status, context, pool);
    if (!error && (status.switched || (status.state != MSvnItemVersioned && status.state != MSvnItemAdded))) {
        return library_svn_error_create(SVN_ERR_WC_PATH_UNEXPECTED_STATUS, NULL,
            "The item cannot be removed from version control in its current state. Refresh and check its SVN status.");
    }
    return error;
}
#endif

int MSvnChangeProperty(const char *path, const char *name, MSvnPropertyValue expected, MSvnPropertyValue value,
                       const char *keepLocalTarget, char *message, size_t messageSize) {
    if (!loadLibrary(message, messageSize)) return -1;
#if __has_include(<subversion-1/svn_client.h>) && __has_include(<apr.h>)
    apr_pool_t *pool = library_svn_pool_create_ex(NULL, NULL);
    svn_client_ctx_t *context = NULL;
    const char *target = library_svn_dirent_canonicalize(path, pool);
    svn_error_t *error = createContext(&context, pool);
    if (!error && !library_svn_prop_name_is_valid(name)) {
        error = library_svn_error_create(SVN_ERR_CLIENT_PROPERTY_NAME, NULL, "Invalid SVN property name.");
    }
    const svn_string_t *current = NULL;
    if (!error) {
        error = getWorkingProperty(&current, target, name, context, pool);
    }
    const svn_string_t oldValue = {expected.bytes ? expected.bytes : "", expected.size};
    const svn_string_t *replacement = value.present
        ? library_svn_string_ncreate(value.bytes ? value.bytes : "", value.size, pool) : NULL;
    if (!error && !propertyEquals(current, expected.present ? &oldValue : NULL)) {
        error = library_svn_error_create(SVN_ERR_WC_PATH_UNEXPECTED_STATUS, NULL,
            "The property has changed. Refresh the working copy properties and try again.");
    }
    const char *local = keepLocalTarget ? library_svn_dirent_canonicalize(keepLocalTarget, pool) : NULL;
    if (!error && local) {
        error = validateKeepLocalTarget(target, local, name, context, pool);
    }
    bool changed = !propertyEquals(current, replacement);
    if (!error && changed) error = setWorkingProperty(target, name, replacement, context, pool);
    if (!error && local) {
        apr_array_header_t *targets = library_apr_array_make(pool, 1, sizeof(const char *));
        *(const char **)library_apr_array_push(targets) = local;
        error = library_svn_client_delete4(targets, FALSE, TRUE, NULL, NULL, NULL, context, pool);
        if (error && changed) {
            const svn_string_t *latest = NULL;
            svn_error_t *rollback = getWorkingProperty(&latest, target, name, context, pool);
            if (!rollback && !propertyEquals(latest, replacement)) {
                rollback = library_svn_error_create(SVN_ERR_WC_PATH_UNEXPECTED_STATUS, NULL,
                                                    "The ignore property was changed by another operation.");
            }
            if (!rollback) rollback = setWorkingProperty(target, name, current, context, pool);
            if (rollback) {
                char reason[512], undoReason[512];
                snprintf(message, messageSize,
                         "Could not remove the item from version control: %s\nThe ignore rule could not be restored: %s",
                         library_svn_err_best_message(error, reason, sizeof(reason)),
                         library_svn_err_best_message(rollback, undoReason, sizeof(undoReason)));
                library_svn_error_clear(error);
                library_svn_error_clear(rollback);
                library_apr_pool_destroy(pool);
                return -1;
            }
        }
    }
    int result = error ? -1 : 0;
    if (error) reportError(error, message, messageSize);
    library_apr_pool_destroy(pool);
    return result;
#else
    return -1;
#endif
}

char *MSvnDiffPath(const char *path, int *truncated, char *message, size_t messageSize) {
    if (!loadLibrary(message, messageSize)) return NULL;
#if __has_include(<subversion-1/svn_client.h>) && __has_include(<apr.h>)
    struct DiffPreview preview = {.limit = 512 * 1024};
    preview.text = malloc(preview.limit + 1);
    if (!preview.text) {
        snprintf(message, messageSize, "Could not allocate the diff preview.");
        return NULL;
    }
    apr_pool_t *pool = library_svn_pool_create_ex(NULL, NULL);
    svn_client_ctx_t *context = NULL;
    svn_error_t *error = createContext(&context, pool);
    if (!error) {
        const svn_opt_revision_t base = {.kind = svn_opt_revision_base};
        const svn_opt_revision_t working = {.kind = svn_opt_revision_working};
        const char *target = library_svn_dirent_canonicalize(path, pool);
        svn_stream_t *stream = library_svn_stream_create(&preview, pool);
        library_svn_stream_set_write(stream, writeDiffPreview);
        error = library_svn_client_diff7(NULL, target, &base, target, &working, NULL, svn_depth_empty,
                                        TRUE, FALSE, FALSE, FALSE, FALSE, FALSE, FALSE, FALSE, TRUE,
                                        "UTF-8", stream, library_svn_stream_empty(pool), NULL, context, pool);
    }
    if (error) {
        reportError(error, message, messageSize);
        free(preview.text);
        preview.text = NULL;
    } else {
        preview.text[preview.size] = '\0';
        *truncated = preview.truncated;
    }
    library_apr_pool_destroy(pool);
    return preview.text;
#else
    return NULL;
#endif
}

char *MSvnReadBase(const char *path, size_t *size, char *message, size_t messageSize) {
    if (!loadLibrary(message, messageSize)) return NULL;
#if __has_include(<subversion-1/svn_client.h>) && __has_include(<apr.h>)
    struct DiffPreview preview = {.limit = 2 * 1024 * 1024};
    preview.text = malloc(preview.limit);
    if (!preview.text) {
        snprintf(message, messageSize, "Could not allocate the comparison buffer.");
        return NULL;
    }
    apr_pool_t *pool = library_svn_pool_create_ex(NULL, NULL);
    svn_client_ctx_t *context = NULL;
    svn_error_t *error = createContext(&context, pool);
    if (!error) {
        const svn_opt_revision_t base = {.kind = svn_opt_revision_base};
        const char *target = library_svn_dirent_canonicalize(path, pool);
        svn_stream_t *stream = library_svn_stream_create(&preview, pool);
        library_svn_stream_set_write(stream, writeDiffPreview);
        error = library_svn_client_cat3(NULL, stream, target, &base, &base, TRUE, context, pool, pool);
    }
    bool failed = error != NULL;
    if (failed) {
        reportError(error, message, messageSize);
    } else if (preview.truncated) {
        snprintf(message, messageSize, "The SVN base file exceeds the 2 MB comparison limit.");
    }
    if (failed || preview.truncated) {
        free(preview.text);
        preview.text = NULL;
    }
    *size = preview.size;
    library_apr_pool_destroy(pool);
    return preview.text;
#else
    return NULL;
#endif
}

int MSvnCompareText(const char *left, size_t leftSize, const char *right, size_t rightSize, int ignoreWhitespace,
                    MSvnDiffBlockReceiver receive, void *baton) {
    char message[1];
    if (!loadLibrary(message, sizeof(message))) return -1;
#if __has_include(<subversion-1/svn_client.h>) && __has_include(<apr.h>)
    apr_pool_t *pool = library_svn_pool_create_ex(NULL, NULL);
    svn_diff_t *diff = NULL;
    const svn_string_t original = {left, leftSize};
    const svn_string_t modified = {right, rightSize};
    svn_diff_file_options_t *options = library_svn_diff_file_options_create(pool);
    if (ignoreWhitespace) {
        options->ignore_space = svn_diff_file_ignore_space_all;
        options->ignore_eol_style = TRUE;
    }
    svn_error_t *error = library_svn_diff_mem_string_diff(&diff, &original, &modified, options, pool);
    if (!error) {
        struct DiffBlock block = {receive, baton};
        const svn_diff_output_fns_t output = {.output_diff_modified = receiveDiffBlock};
        error = library_svn_diff_output2(diff, &block, &output, NULL, NULL);
    }
    int result = error ? -1 : 0;
    if (error) library_svn_error_clear(error);
    library_apr_pool_destroy(pool);
    return result;
#else
    return -1;
#endif
}

int MSvnTextConflictPaths(const char *path, char **mine, char **incoming, char *message, size_t messageSize) {
    if (!loadLibrary(message, messageSize)) return -1;
#if __has_include(<subversion-1/svn_client.h>) && __has_include(<apr.h>)
    apr_pool_t *pool = library_svn_pool_create_ex(NULL, NULL);
    svn_client_ctx_t *context = NULL;
    svn_client_conflict_t *conflict = NULL;
    const char *local = NULL;
    const char *remote = NULL;
    svn_error_t *error = createContext(&context, pool);
    if (!error) error = getTextConflict(&conflict, library_svn_dirent_canonicalize(path, pool), context, pool);
    if (!error) {
        error = library_svn_client_conflict_text_get_contents(NULL, &local, NULL, &remote, conflict, pool, pool);
    }
    int result = error ? -1 : 0;
    if (error) {
        reportError(error, message, messageSize);
    } else {
        *mine = local ? strdup(local) : NULL;
        *incoming = remote ? strdup(remote) : NULL;
    }
    library_apr_pool_destroy(pool);
    return result;
#else
    return -1;
#endif
}

int MSvnResolveTextConflict(const char *path, char *message, size_t messageSize) {
    if (!loadLibrary(message, messageSize)) return -1;
#if __has_include(<subversion-1/svn_client.h>) && __has_include(<apr.h>)
    apr_pool_t *pool = library_svn_pool_create_ex(NULL, NULL);
    svn_client_ctx_t *context = NULL;
    svn_client_conflict_t *conflict = NULL;
    svn_error_t *error = createContext(&context, pool);
    if (!error) error = getTextConflict(&conflict, library_svn_dirent_canonicalize(path, pool), context, pool);
    if (!error) {
        error = library_svn_client_conflict_text_resolve_by_id(conflict, svn_client_conflict_option_merged_text,
                                                               context, pool);
    }
    int result = error ? -1 : 0;
    if (error) reportError(error, message, messageSize);
    library_apr_pool_destroy(pool);
    return result;
#else
    return -1;
#endif
}

#if __has_include(<subversion-1/svn_client.h>) && __has_include(<apr.h>)
struct ConflictStatus {
    const char *target;
    svn_client_status_t item;
    bool unsafe;
    bool scanChildren;
};

static svn_error_t *readConflictStatus(void *baton, const char *path,
                                      const svn_client_status_t *status, apr_pool_t *pool) {
    struct ConflictStatus *scan = baton;
    bool samePath = strcmp(path, scan->target) == 0;
    if (samePath) scan->item = *status;
    if (status->switched || status->file_external || status->node_status == svn_wc_status_external ||
        status->moved_from_abspath || status->moved_to_abspath ||
        (!samePath && scan->scanChildren &&
         (status->conflicted || status->node_status == svn_wc_status_missing ||
          status->node_status == svn_wc_status_obstructed || status->node_status == svn_wc_status_incomplete))) {
        scan->unsafe = true;
    }
    return NULL;
}

static svn_error_t *scanConflictStatus(struct ConflictStatus *scan, svn_client_ctx_t *context, apr_pool_t *pool) {
    const svn_opt_revision_t revision = {.kind = svn_opt_revision_working};
    return library_svn_client_status6(NULL, context, scan->target, &revision,
        scan->scanChildren ? svn_depth_infinity : svn_depth_empty, TRUE, FALSE, TRUE, TRUE, TRUE, FALSE,
        NULL, readConflictStatus, scan, pool);
}

static int conflictDiskKind(const char *path) {
    struct stat item;
    if (lstat(path, &item) != 0) return errno == ENOENT ? svn_node_none : svn_node_unknown;
    if (S_ISDIR(item.st_mode)) return svn_node_dir;
    if (S_ISREG(item.st_mode)) return svn_node_file;
    if (S_ISLNK(item.st_mode)) return svn_node_symlink;
    return svn_node_unknown;
}

static bool conflictPathIsSafe(const char *root, const char *path, apr_pool_t *pool) {
    const char *relative = library_svn_dirent_skip_ancestor(root, path);
    if (!relative) return false;
    for (const char *part = relative; *part;) {
        size_t length = strcspn(part, "/");
        if ((length == 4 && strncasecmp(part, ".svn", length) == 0) ||
            (length == 1 && *part == '.') || (length == 2 && strncmp(part, "..", 2) == 0)) return false;
        part += length + (part[length] == '/');
    }
    const char *parent = strcmp(root, path) == 0 ? root : library_svn_dirent_dirname(path, pool);
    char physical[PATH_MAX], physicalRoot[PATH_MAX];
    if (!realpath(root, physicalRoot)) return false;
    while (!realpath(parent, physical)) {
        if (errno != ENOENT || strcmp(parent, root) == 0) return false;
        parent = library_svn_dirent_dirname(parent, pool);
    }
    const char *relativeParent = library_svn_dirent_skip_ancestor(root, parent);
    return relativeParent && strcmp(library_svn_dirent_join(physicalRoot, relativeParent, pool), physical) == 0;
}

static MSvnPropertyValue conflictPropertyValue(const svn_string_t *value) {
    return value ? (MSvnPropertyValue){value->data, value->len, 1} : (MSvnPropertyValue){0};
}

struct ConflictChoices {
    MSvnConflictInfo info;
    svn_client_conflict_option_t *options[MSvnTakeBaseFile + 1];
    apr_array_header_t *incomingChildren;
};

struct ConflictMetadata {
    MSvnConflictInfo *conflict;
    apr_pool_t *pool;
};

static MSvnConflictVersion recordedConflictVersion(const svn_wc_conflict_version_t *version, apr_pool_t *pool) {
    if (!version) return (MSvnConflictVersion){NULL, SVN_INVALID_REVNUM, svn_node_none};
    return (MSvnConflictVersion){library_apr_pstrdup(pool, version->path_in_repos), version->peg_rev, version->node_kind};
}

static svn_error_t *receiveConflictMetadata(void *baton, const char *path, const svn_client_info2_t *entry, apr_pool_t *pool) {
    struct ConflictMetadata *metadata = baton;
    MSvnConflictInfo *info = metadata->conflict;
    const apr_array_header_t *conflicts = entry->wc_info ? entry->wc_info->conflicts : NULL;
    for (int i = 0; conflicts && i < conflicts->nelts; i++) {
        const svn_wc_conflict_description2_t *item = APR_ARRAY_IDX(conflicts, i, const svn_wc_conflict_description2_t *);
        if (item->kind == svn_wc_conflict_kind_property) {
            const char *reject = item->prop_reject_abspath ? item->prop_reject_abspath : item->their_abspath;
            if (reject) info->rejectFile = library_apr_pstrdup(metadata->pool, reject);
        } else if (item->kind == svn_wc_conflict_kind_tree && info->text) {
            info->nodeKind = item->node_kind;
            info->operation = item->operation;
            info->incomingChange = item->action;
            info->localChange = item->reason;
            info->oldVersion = recordedConflictVersion(item->src_left_version, metadata->pool);
            info->newVersion = recordedConflictVersion(item->src_right_version, metadata->pool);
        }
    }
    return NULL;
}

static void offerConflictChoice(struct ConflictChoices *choices, MSvnConflictAction action,
                                svn_client_conflict_option_id_t id, const apr_array_header_t *options) {
    for (int index = 0; index < options->nelts; index++) {
        svn_client_conflict_option_t *option = APR_ARRAY_IDX(options, index, svn_client_conflict_option_t *);
        if (library_svn_client_conflict_option_get_id(option) == id) {
            choices->options[action] = option;
            choices->info.actions |= UINT32_C(1) << action;
            return;
        }
    }
}

static svn_error_t *describeConflictContent(struct ConflictChoices *choices, svn_client_conflict_t *conflict,
                                             const apr_array_header_t *properties, const char *path,
                                             svn_client_ctx_t *context, apr_pool_t *pool) {
    MSvnConflictInfo *info = &choices->info;
    if (info->text) {
        SVN_ERR(library_svn_client_conflict_text_get_contents(&info->baseFile, &info->mineFile, &info->oldFile,
            &info->incomingFile, conflict, pool, pool));
        info->mime = library_svn_client_conflict_text_get_mime_type(conflict);
        info->binary = info->mime && library_svn_mime_type_is_binary(info->mime);
        if (info->canWrite && info->diskKind == svn_node_file && info->nodeKind == svn_node_file) {
            apr_array_header_t *options = NULL;
            SVN_ERR(library_svn_client_conflict_text_get_resolution_options(&options, conflict, context, pool, pool));
            if (info->binary) {
                // The full local option reinstalls the saved mine artifact if
                // SVN has one. Without an artifact it uses the current file.
                if (!info->mineFile) offerConflictChoice(choices, MSvnKeepFile, svn_client_conflict_option_working_text, options);
                const char *parent = library_svn_dirent_dirname(path, pool);
                if (info->incomingFile && conflictPathIsSafe(parent, info->incomingFile, pool) &&
                    conflictDiskKind(info->incomingFile) == svn_node_file) {
                    offerConflictChoice(choices, MSvnTakeFile, svn_client_conflict_option_incoming_text, options);
                }
                if (info->oldFile && conflictPathIsSafe(parent, info->oldFile, pool) &&
                    conflictDiskKind(info->oldFile) == svn_node_file) {
                    offerConflictChoice(choices, MSvnTakeBaseFile, svn_client_conflict_option_base_text, options);
                }
            } else {
                offerConflictChoice(choices, MSvnFinishText, svn_client_conflict_option_merged_text, options);
            }
        }
    }
    if (properties && properties->nelts) {
        if (!info->text && !info->tree) info->rejectFile = library_svn_client_conflict_prop_get_reject_abspath(conflict);
        bool editable = (info->diskKind == svn_node_dir || info->diskKind == svn_node_file) &&
            info->diskKind == info->nodeKind;
        MSvnConflictedProperty *values = library_apr_palloc(pool, properties->nelts * sizeof(*values));
        for (int index = 0; index < properties->nelts; index++) {
            const char *name = APR_ARRAY_IDX(properties, index, const char *);
            const svn_string_t *base, *working, *previous, *incoming;
            SVN_ERR(library_svn_client_conflict_prop_get_propvals(&base, &working, &previous, &incoming, conflict, name, pool));
            if (editable) SVN_ERR(getWorkingProperty(&working, path, name, context, pool));
            values[index] = (MSvnConflictedProperty){name, conflictPropertyValue(base), conflictPropertyValue(working),
                conflictPropertyValue(previous), conflictPropertyValue(incoming)};
        }
        info->properties = values;
        info->propertyCount = properties->nelts;
        if (info->canWrite && editable) {
            apr_array_header_t *options = NULL;
            SVN_ERR(library_svn_client_conflict_prop_get_resolution_options(&options, conflict, context, pool, pool));
            offerConflictChoice(choices, MSvnKeepProperty, svn_client_conflict_option_merged_text, options);
            offerConflictChoice(choices, MSvnTakeProperty, svn_client_conflict_option_incoming_text, options);
        }
    }
    return NULL;
}

struct IncomingDirectory {
    const char *target;
    apr_array_header_t *paths;
    const char *overlap;
};

static svn_error_t *inspectIncomingChild(void *baton, const char *path, const svn_dirent_t *entry,
    const svn_lock_t *lock, const char *base, const char *externalParent, const char *externalTarget, apr_pool_t *pool) {
    if (!*path) return NULL;
    struct IncomingDirectory *directory = baton;
    const char *child = library_svn_dirent_join(directory->target, path, pool);
    if ((entry->kind != svn_node_file && entry->kind != svn_node_dir) ||
        !conflictPathIsSafe(directory->target, child, pool) || conflictDiskKind(child) != svn_node_none) {
        if (!directory->overlap) directory->overlap = library_apr_pstrdup(directory->paths->pool, path);
    }
    *(const char **)library_apr_array_push(directory->paths) = library_apr_pstrdup(directory->paths->pool, path);
    return NULL;
}

static svn_error_t *describeConflictTree(struct ConflictChoices *choices, svn_client_conflict_t *conflict,
                                        const char *path, bool details, svn_client_ctx_t *context, apr_pool_t *pool) {
    MSvnConflictInfo *info = &choices->info;
    const char *offline = NULL;
    SVN_ERR(library_svn_client_conflict_tree_get_description(&offline, &info->localDescription, conflict, context, pool, pool));
    info->incomingDescription = offline;
    info->operation = library_svn_client_conflict_get_operation(conflict);
    info->incomingChange = library_svn_client_conflict_get_incoming_change(conflict);
    info->localChange = library_svn_client_conflict_get_local_change(conflict);
    info->nodeKind = library_svn_client_conflict_tree_get_victim_node_kind(conflict);
    svn_node_kind_t oldKind, newKind;
    SVN_ERR(library_svn_client_conflict_get_repos_info(&info->repository, NULL, conflict, pool, pool));
    SVN_ERR(library_svn_client_conflict_get_incoming_old_repos_location(&info->oldVersion.path,
        &info->oldVersion.revision, &oldKind, conflict, pool, pool));
    SVN_ERR(library_svn_client_conflict_get_incoming_new_repos_location(&info->newVersion.path,
        &info->newVersion.revision, &newKind, conflict, pool, pool));
    info->oldVersion.kind = oldKind;
    info->newVersion.kind = newKind;
    if (!details) return NULL;
    SVN_ERR(library_svn_client_conflict_tree_get_details(conflict, context, pool));
    SVN_ERR(library_svn_client_conflict_tree_get_description(&info->incomingDescription, &info->localDescription,
        conflict, context, pool, pool));
    if (!info->canWrite || info->operation != svn_wc_operation_update ||
        info->nodeKind != svn_node_dir || info->diskKind != svn_node_dir) return NULL;

    struct ConflictStatus scope = {.target = path, .scanChildren = true};
    SVN_ERR(scanConflictStatus(&scope, context, pool));
    if (scope.unsafe) return NULL;

    apr_array_header_t *options = NULL;
    SVN_ERR(library_svn_client_conflict_tree_get_resolution_options(&options, conflict, context, pool, pool));
    if (info->incomingChange == svn_wc_conflict_action_delete && info->localChange == svn_wc_conflict_reason_edited &&
        info->oldVersion.path && info->newVersion.path && strcmp(info->oldVersion.path, info->newVersion.path) == 0 &&
        oldKind == svn_node_dir && newKind == svn_node_none &&
        SVN_IS_VALID_REVNUM(info->oldVersion.revision) && info->newVersion.revision > info->oldVersion.revision &&
        scope.item.node_status == svn_wc_status_added && scope.item.copied &&
        strcmp(offline, info->incomingDescription) != 0) {
        // Authz failures can leave the generic description intact even after get_details
        // succeeds. Require evidence of new detail as well as the explicit no-move option.
        offerConflictChoice(choices, MSvnKeepDirectory, svn_client_conflict_option_incoming_delete_ignore, options);
    }
    if (info->incomingChange == svn_wc_conflict_action_add && oldKind == svn_node_none && info->propertyCount == 0 &&
        newKind == svn_node_dir && info->repository && info->newVersion.path &&
        SVN_IS_VALID_REVNUM(info->newVersion.revision) &&
        ((info->localChange == svn_wc_conflict_reason_added && scope.item.node_status == svn_wc_status_replaced) ||
         (info->localChange == svn_wc_conflict_reason_unversioned && scope.item.node_status == svn_wc_status_deleted))) {
        offerConflictChoice(choices, MSvnMergeDirectories, svn_client_conflict_option_incoming_added_dir_merge, options);
        if (!choices->options[MSvnMergeDirectories]) return NULL;
        struct IncomingDirectory incoming = {path, library_apr_array_make(pool, 16, sizeof(const char *)), NULL};
        const char *url = library_svn_path_url_add_component2(info->repository, info->newVersion.path, pool);
        const svn_opt_revision_t revision = readRevision(info->newVersion.revision);
        SVN_ERR(library_svn_client_list4(url, &revision, &revision, NULL, svn_depth_infinity, SVN_DIRENT_KIND,
            FALSE, FALSE, inspectIncomingChild, &incoming, context, pool));
        if (incoming.overlap) {
            info->overlapPath = incoming.overlap;
            choices->options[MSvnMergeDirectories] = NULL;
            info->actions &= ~(UINT32_C(1) << MSvnMergeDirectories);
        }
        choices->incomingChildren = incoming.paths;
        info->incomingChildren = (const char *const *)incoming.paths->elts;
        info->incomingChildCount = incoming.paths->nelts;
    }
    return NULL;
}

static svn_error_t *conflictChanged(void) {
    return library_svn_error_create(SVN_ERR_WC_PATH_UNEXPECTED_STATUS, NULL,
                                     "The conflict has changed. Review the current status and try again.");
}

static bool conflictVersionsEqual(const MSvnConflictVersion *a, const MSvnConflictVersion *b) {
    return a->revision == b->revision && a->kind == b->kind &&
        (a->path && b->path ? strcmp(a->path, b->path) == 0 : a->path == b->path);
}

static svn_error_t *checkTreeAfterRepositoryRead(const char *path, const MSvnConflictInfo *info,
                                                svn_client_ctx_t *context, apr_pool_t *pool) {
    struct ConflictStatus scope = {.target = path, .scanChildren = true};
    SVN_ERR(scanConflictStatus(&scope, context, pool));
    if (scope.unsafe || !scope.item.conflicted || scope.item.node_status != info->nodeStatus ||
        scope.item.revision != info->revision || conflictDiskKind(path) != info->diskKind) return conflictChanged();
    svn_client_conflict_t *current = NULL;
    svn_boolean_t tree = FALSE;
    SVN_ERR(library_svn_client_conflict_get(&current, path, context, pool, pool));
    SVN_ERR(library_svn_client_conflict_get_conflicted(NULL, NULL, &tree, current, pool, pool));
    if (!tree || library_svn_client_conflict_get_operation(current) != info->operation ||
        library_svn_client_conflict_get_incoming_change(current) != info->incomingChange ||
        library_svn_client_conflict_get_local_change(current) != info->localChange ||
        library_svn_client_conflict_tree_get_victim_node_kind(current) != info->nodeKind) return conflictChanged();
    MSvnConflictVersion old, new;
    svn_node_kind_t oldKind, newKind;
    SVN_ERR(library_svn_client_conflict_get_incoming_old_repos_location(&old.path, &old.revision, &oldKind, current, pool, pool));
    SVN_ERR(library_svn_client_conflict_get_incoming_new_repos_location(&new.path, &new.revision, &newKind, current, pool, pool));
    old.kind = oldKind;
    new.kind = newKind;
    return conflictVersionsEqual(&old, &info->oldVersion) && conflictVersionsEqual(&new, &info->newVersion) ? NULL : conflictChanged();
}

static svn_error_t *restoreMergedDirectoryChildren(const char *path, const apr_array_header_t *children,
                                                     svn_client_ctx_t *context, apr_pool_t *pool) {
    apr_pool_t *scratch = library_svn_pool_create_ex(pool, NULL);
    svn_error_t *error = NULL;
    for (int index = 0; index < children->nelts && !error; index++) {
        library_apr_pool_clear(scratch);
        const char *child = library_svn_dirent_join(path, APR_ARRAY_IDX(children, index, const char *), scratch);
        if (!conflictPathIsSafe(path, child, scratch)) { error = conflictChanged(); break; }
        struct ConflictStatus status = {.target = child};
        error = scanConflictStatus(&status, context, scratch);
        if (error || status.unsafe || status.item.conflicted || !status.item.versioned) {
            if (!error) error = conflictChanged();
            break;
        }
        if (conflictDiskKind(child) == svn_node_none && status.item.node_status == svn_wc_status_missing) {
            apr_array_header_t *paths = library_apr_array_make(scratch, 1, sizeof(const char *));
            *(const char **)library_apr_array_push(paths) = child;
            error = library_svn_client_revert4(paths, svn_depth_empty, NULL, FALSE, FALSE, TRUE, context, scratch);
        }
    }
    library_apr_pool_destroy(scratch);
    return error;
}
#endif

int MSvnVisitConflict(const char *root, const char *path, int details, MSvnConflictAction action,
                      const char *property, MSvnAuthentication authentication, MSvnReadCancellation cancellation,
                      int (*receive)(void *, const MSvnConflictInfo *), void *baton,
                      char *message, size_t messageSize) {
    if (!loadLibrary(message, messageSize)) return -1;
#if __has_include(<subversion-1/svn_client.h>) && __has_include(<apr.h>)
    apr_pool_t *pool = library_svn_pool_create_ex(NULL, NULL);
    root = library_svn_dirent_canonicalize(root, pool);
    path = library_svn_dirent_canonicalize(path, pool);
    svn_client_ctx_t *context = NULL;
    struct ConflictChoices choices = {0};
    MSvnConflictInfo *info = &choices.info;
    svn_error_t *error = createContext(&context, pool);
    const char *actualRoot = NULL;
    if (!error && !conflictPathIsSafe(root, path, pool)) error = conflictChanged();
    if (!error) error = library_svn_client_get_wc_root(&actualRoot, path, context, pool, pool);
    if (!error && strcmp(root, actualRoot) != 0) error = conflictChanged();
    struct ConflictStatus status = {.target = path};
    if (!error) error = scanConflictStatus(&status, context, pool);
    if (!error) {
        // A file under a switched directory may not itself carry the switched flag.
        for (const char *parent = path; !status.unsafe && strcmp(parent, root) != 0;) {
            parent = library_svn_dirent_dirname(parent, pool);
            if (strcmp(parent, root) == 0) break;
            struct ConflictStatus ancestor = {.target = parent};
            error = scanConflictStatus(&ancestor, context, pool);
            if (error) break;
            status.unsafe = ancestor.unsafe;
        }
    }
    svn_client_conflict_t *conflict = NULL;
    apr_array_header_t *properties = NULL;
    if (!error) error = library_svn_client_conflict_get(&conflict, path, context, pool, pool);
    if (!error) error = library_svn_client_conflict_get_conflicted(&info->text, &properties, &info->tree, conflict, pool, pool);
    if (!error) {
        info->diskKind = conflictDiskKind(path);
        info->nodeKind = status.item.kind;
        info->nodeStatus = status.item.node_status;
        info->revision = status.item.revision;
        info->canWrite = status.item.conflicted && !status.unsafe;
        configureAuthentication(context, &authentication, pool);
        context->cancel_func = cancelRepositoryRead;
        context->cancel_baton = &cancellation;
        error = cancelRepositoryRead(&cancellation);
    }
    if (!error) error = describeConflictContent(&choices, conflict, properties, path, context, pool);
    if (!error && ((info->text && info->tree) || (info->propertyCount && (info->text || info->tree)))) {
        // The singular conflict getters can select the text descriptor before
        // the others. Read the WC descriptors for type-specific paths and metadata.
        struct ConflictMetadata metadata = {info, pool};
        error = library_svn_client_info4(path, NULL, NULL, svn_depth_empty, FALSE, TRUE, FALSE, NULL,
                                         receiveConflictMetadata, &metadata, context, pool);
    }
    if (!error && info->tree && !info->text) error = describeConflictTree(&choices, conflict, path, details != 0, context, pool);
    svn_client_conflict_option_t *option = NULL;
    if (!error && action != MSvnInspectConflict) {
        if (action >= MSvnKeepProperty && action <= MSvnTakeBaseFile) option = choices.options[action];
        if (!option) error = conflictChanged();
        if (!error && (action == MSvnKeepProperty || action == MSvnTakeProperty)) {
            bool found = false;
            for (size_t i = 0; property && *property && i < info->propertyCount; i++) {
                if (strcmp(property, info->properties[i].name) != 0) continue;
                found = true;
                if (action == MSvnKeepProperty) {
                    // Mine-full restores the recorded value from when the
                    // conflict arose. Keep the exact current value instead.
                    MSvnPropertyValue working = info->properties[i].working;
                    const svn_string_t *value = working.present ? library_svn_string_ncreate(working.bytes, working.size, pool) : NULL;
                    library_svn_client_conflict_option_set_merged_propval(option, value);
                }
                break;
            }
            if (!found) error = conflictChanged();
        }
    }
    if (!error && (action == MSvnKeepDirectory || action == MSvnMergeDirectories))
        error = checkTreeAfterRepositoryRead(path, info, context, pool);
    if (!error) error = cancelRepositoryRead(&cancellation);
    if (!error && receive(baton, info)) error = conflictChanged();
    if (!error && option) {
        switch (action) {
            case MSvnKeepProperty: case MSvnTakeProperty:
                error = library_svn_client_conflict_prop_resolve(conflict, property, option, context, pool);
                break;
            case MSvnFinishText: case MSvnKeepFile: case MSvnTakeFile: case MSvnTakeBaseFile:
                error = library_svn_client_conflict_text_resolve(conflict, option, context, pool);
                break;
            case MSvnKeepDirectory: case MSvnMergeDirectories:
                error = library_svn_client_conflict_tree_resolve(conflict, option, context, pool);
                if (!error && action == MSvnMergeDirectories && info->localChange == svn_wc_conflict_reason_unversioned)
                    error = restoreMergedDirectoryChildren(path, choices.incomingChildren, context, pool);
                break;
            default: break;
        }
    }
    const int result = error ? -1 : 0;
    if (error) reportError(error, message, messageSize);
    library_apr_pool_destroy(pool);
    return result;
#else
    return -1;
#endif
}
#endif
