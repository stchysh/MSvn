#ifndef MSvn_SVNCheckout_h
#define MSvn_SVNCheckout_h

#include <stddef.h>
#include <stdint.h>

// Positive supplies malloc-allocated strings, zero skips the realm, negative cancels.
typedef int (*MSvnCredentialProvider)(void *baton, const char *realm, char **username, char **password);
typedef struct {
    MSvnCredentialProvider provide;
    void *baton;
} MSvnAuthentication;

typedef enum {
    MSvnOperationSucceeded,
    MSvnOperationConflicts,
    MSvnOperationFailed
} MSvnOperationStatus;

typedef enum {
    MSvnFailureNone, MSvnFailureOther, MSvnFailureWorkingCopyLocked, MSvnFailureDatabaseBusy, MSvnFailureOutOfDate
} MSvnFailureKind;

typedef struct {
    MSvnOperationStatus status;
    long revision;
    MSvnFailureKind failure;
} MSvnOperationResult;

MSvnOperationResult MSvnCheckout(const char *source, const char *destination, MSvnAuthentication authentication,
                                 char *message, size_t messageSize);

// The caller frees both URLs on success.
int MSvnWorkingCopyLocation(const char *target, char **url, char **root, char *message, size_t messageSize);

typedef struct {
    int (*isCancelled)(void *baton);
    void *baton;
} MSvnReadCancellation;

typedef struct {
    long revision;
    const char *author;
    int64_t dateMicroseconds;
    const char *message;
} MSvnLogEntry;

typedef struct {
    const char *path;
    char action;
    const char *copyFromPath;
    long copyFromRevision;
    int directory;
} MSvnLogChange;

typedef struct {
    const char *name;
    int isDirectory;
    long revision;
    const char *author;
    int64_t dateMicroseconds;
    int64_t size;
} MSvnRepositoryEntry;

// A negative revision represents HEAD. Receiver pointers are valid only during the callback.
int MSvnReadLog(const char *url, long peg, long start, int limit, int stopAtCopy, MSvnAuthentication authentication,
                MSvnReadCancellation cancellation,
                void (*receiveEntry)(void *, const MSvnLogEntry *),
                void (*receiveChange)(void *, const MSvnLogChange *), void *baton,
                char *message, size_t messageSize);
int MSvnListRepository(const char *url, long revision, MSvnAuthentication authentication,
                       MSvnReadCancellation cancellation, void (*receive)(void *, const MSvnRepositoryEntry *),
                       void *baton, char *message, size_t messageSize);
// Returns allocated bytes on success. The caller frees them.
char *MSvnReadRepositoryFile(const char *url, long peg, long revision, size_t limit, size_t *size,
                             MSvnAuthentication authentication, MSvnReadCancellation cancellation,
                             char *message, size_t messageSize);
long MSvnWorkingBaseRevision(const char *path);
int MSvnDownloadRepositoryFile(const char *url, long peg, long revision, const char *destination,
                                MSvnAuthentication authentication, MSvnReadCancellation cancellation,
                                char *message, size_t messageSize);
int MSvnDownloadBaseFile(const char *path, const char *destination, char *message, size_t messageSize);
int MSvnExportBaseDirectory(const char *path, const char *destination, char *message, size_t messageSize);
int MSvnReadBlame(const char *url, long peg, long revision, MSvnAuthentication authentication,
                  MSvnReadCancellation cancellation,
                  int (*receive)(void *, int64_t, long, const char *, const char *, size_t), void *baton,
                  char *message, size_t messageSize);

typedef enum {
    MSvnPathClean, MSvnPathModified, MSvnPathAdded, MSvnPathDeleted, MSvnPathReplaced,
    MSvnPathUnversioned, MSvnPathMissing, MSvnPathConflicted, MSvnPathBlocked,
    MSvnPathMerged, MSvnPathSkipped, MSvnPathIgnored
} MSvnPathState;

typedef struct {
    const char *path;
    MSvnPathState local;
    MSvnPathState remote;
    int directory;
    int versioned;
    int propertyChanged;
    int textChanged;
    int external;
    const char *changelist;
} MSvnWorkingStatus;

int MSvnWorkingStatusRead(const char *path, int recursive, int remote, MSvnAuthentication authentication,
                          int (*receive)(void *, const MSvnWorkingStatus *), void *baton,
                          char *message, size_t messageSize);
int MSvnExpandedWorkingStatusRead(const char *path, int recursive,
                                  int (*receive)(void *, const MSvnWorkingStatus *), void *baton,
                                  char *message, size_t messageSize);
int MSvnHasRevertibleChanges(const char *path);
int MSvnClaimWorkingWrite(const char *lockPath);
int MSvnWorkingWriteIsActive(const char *lockPath);
int MSvnWorkingRevert(const char *path, MSvnPathState expected, int recursive, int metadataOnly,
                      char *message, size_t messageSize);
typedef struct {
    int recoverStatus;
    int fixTimestamps;
    int vacuumPristines;
    int breakLocks;
} MSvnCleanupOptions;

MSvnFailureKind MSvnWorkingCleanup(const char *root, MSvnCleanupOptions options, char *message, size_t messageSize);
int MSvnListWorkingExternals(const char *root, void (*receive)(void *, const char *), void *baton,
                             char *message, size_t messageSize);

typedef enum {
    MSvnToolUpdateRevision, MSvnToolCopy, MSvnToolSwitch, MSvnToolMerge,
    MSvnToolLock, MSvnToolUnlock, MSvnToolChangelist, MSvnToolCreatePatch, MSvnToolApplyPatch
} MSvnToolKind;

typedef struct {
    MSvnToolKind kind;
    const char *workingPath;
    const char *source;
    const char *destination;
    const char *comment;
    long firstRevision;
    long lastRevision;
    int preview;
    const char *const *selected;
    int selectedCount;
} MSvnToolCommand;

MSvnOperationResult MSvnExecuteTool(MSvnToolCommand command, MSvnAuthentication authentication,
                                    void (*notify)(void *, const char *, MSvnPathState), void *baton,
                                    char *message, size_t messageSize);
int MSvnReadRepositoryLock(const char *path, const char *url, MSvnAuthentication authentication,
                           char *owner, size_t ownerSize, int *heldLocally, char *message, size_t messageSize);

MSvnOperationResult MSvnUpdate(const char *target, MSvnAuthentication authentication,
                               void (*notify)(void *, const char *, MSvnPathState), void *baton,
                               char *message, size_t messageSize);
// Read-only commit check. The caller frees the path. NULL means no stale path was confirmed.
char *MSvnOutOfDateCommitPath(const char *target, MSvnAuthentication authentication, MSvnReadCancellation cancellation);
MSvnOperationResult MSvnCommit(const char *const *paths, const MSvnPathState *states, int count,
                               const char *logMessage, MSvnAuthentication authentication,
                               void (*notify)(void *, const char *, MSvnPathState), void *baton,
                               char *message, size_t messageSize);

int MSvnReadStatus(const char *path, void (*receive)(void *, const char *, MSvnPathState, int),
                   void *baton, char *message, size_t messageSize);
MSvnFailureKind MSvnPreparePath(const char *path, MSvnPathState expectedState, char *message, size_t messageSize);
MSvnFailureKind MSvnAddPaths(const char *root, const char *const *paths, const int *directories,
                             int count, int autoProperties, int *added, int *failedIndex,
                             char *message, size_t messageSize);

typedef enum {
    MSvnItemUnavailable, MSvnItemUnversioned, MSvnItemIgnored, MSvnItemVersioned,
    MSvnItemAdded, MSvnItemScheduledDeletion, MSvnItemBlocked
} MSvnItemState;

typedef struct {
    const char *bytes;
    size_t size;
    int present;
} MSvnPropertyValue;

int MSvnReadItemState(const char *path, MSvnItemState *state, char *message, size_t messageSize);
int MSvnReadProperties(const char *path, void (*receive)(void *, const char *, const char *, MSvnPropertyValue),
                       void *baton, char *message, size_t messageSize);
int MSvnIgnorePatternMatches(const char *pattern, const char *name);

// keepLocalTarget optionally schedules removal of an item after the ignore property has been set.
int MSvnChangeProperty(const char *path, const char *name, MSvnPropertyValue expected, MSvnPropertyValue value,
                       const char *keepLocalTarget, char *message, size_t messageSize);

// Returns an allocated UTF-8 preview. The caller frees it.
char *MSvnDiffPath(const char *path, int *truncated, char *message, size_t messageSize);

// Reads local SVN BASE without contacting the server. The caller frees the result.
char *MSvnReadBase(const char *path, size_t *size, char *message, size_t messageSize);

typedef void (*MSvnDiffBlockReceiver)(void *baton, long left, long leftCount, long right, long rightCount);
int MSvnCompareText(const char *left, size_t leftSize, const char *right, size_t rightSize, int ignoreWhitespace,
                    MSvnDiffBlockReceiver receive, void *baton);

// The caller frees the two optional paths on success.
int MSvnTextConflictPaths(const char *path, char **mine, char **incoming, char *message, size_t messageSize);
int MSvnResolveTextConflict(const char *path, char *message, size_t messageSize);

typedef enum {
    MSvnInspectConflict,
    MSvnKeepProperty, MSvnTakeProperty,
    MSvnFinishText, MSvnKeepFile, MSvnTakeFile,
    MSvnKeepDirectory, MSvnMergeDirectories, MSvnTakeBaseFile
} MSvnConflictAction;

typedef struct {
    const char *name;
    MSvnPropertyValue base, working, previous, incoming;
} MSvnConflictedProperty;

typedef struct {
    const char *path;
    long revision;
    int kind;
} MSvnConflictVersion;

typedef struct {
    int text, binary, tree, canWrite, diskKind, nodeKind;
    int operation, incomingChange, localChange;
    int nodeStatus;
    long revision;
    uint32_t actions;
    const char *mime, *baseFile, *mineFile, *oldFile, *incomingFile, *rejectFile;
    const char *localDescription, *incomingDescription, *repository, *overlapPath;
    MSvnConflictVersion oldVersion, newVersion;
    const MSvnConflictedProperty *properties;
    size_t propertyCount;
    const char *const *incomingChildren;
    size_t incomingChildCount;
} MSvnConflictInfo;

// The receiver sees freshly read options and values immediately before a write.
// Its pointers are borrowed. Return nonzero to leave the conflict untouched.
int MSvnVisitConflict(const char *root, const char *path, int details, MSvnConflictAction action,
                      const char *property, MSvnAuthentication authentication, MSvnReadCancellation cancellation,
                      int (*receive)(void *, const MSvnConflictInfo *), void *baton,
                      char *message, size_t messageSize);

#endif
