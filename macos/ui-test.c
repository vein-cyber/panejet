#include <Carbon/Carbon.h>
#include <CoreGraphics/CGSession.h>
#include <err.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <signal.h>
#include <spawn.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/wait.h>
#include <unistd.h>

#define ABC_ID CFSTR("com.apple.keylayout.ABC")
#define UI_TARGET "GhosttyUITests"

extern char **environ;

static volatile sig_atomic_t interruption;
static volatile sig_atomic_t child_group;

static void forward_signal(int signo) {
    int saved_errno = errno;
    if (!interruption) interruption = signo;
    if (child_group) kill(-child_group, signo);
    errno = saved_errno;
}

static sigset_t handle_interruptions(void) {
    const int signals[] = { SIGHUP, SIGINT, SIGQUIT, SIGTERM };
    struct sigaction action = { .sa_handler = forward_signal };
    sigemptyset(&action.sa_mask);
    for (size_t i = 0; i < sizeof(signals) / sizeof(signals[0]); i++) {
        sigaddset(&action.sa_mask, signals[i]);
    }
    for (size_t i = 0; i < sizeof(signals) / sizeof(signals[0]); i++) {
        if (sigaction(signals[i], &action, NULL) == -1) err(1, "sigaction");
    }
    return action.sa_mask;
}

static void require_console_session(void) {
    CFDictionaryRef session = CGSessionCopyCurrentDictionary();
    if (!session) errx(1, "Run this command in the logged-in macOS graphical session.");
    CFNumberRef session_uid = CFDictionaryGetValue(session, kCGSessionUserIDKey);
    int uid = -1;
    if (session_uid) CFNumberGetValue(session_uid, kCFNumberIntType, &uid);
    bool active = CFDictionaryGetValue(session, kCGSessionOnConsoleKey) == kCFBooleanTrue &&
        CFDictionaryGetValue(session, kCGSessionLoginDoneKey) == kCFBooleanTrue;
    CFRelease(session);
    if (!active || uid != (int)getuid()) {
        errx(1, "Run this command as the active macOS graphical login user.");
    }
}

static int lock_input_source(void) {
    // Darwin gives each user a private temporary directory shared by worktrees.
    char directory[PATH_MAX];
    size_t size = confstr(_CS_DARWIN_USER_TEMP_DIR, directory, sizeof(directory));
    if (!size || size > sizeof(directory)) errx(1, "Cannot locate the macOS user temporary directory.");
    int dir = open(directory, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (dir == -1) err(1, "Open macOS user temporary directory");
    int lock = openat(dir, "panejet-ui-test-input-source.lock",
        O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (lock == -1) err(1, "Open PaneJet UI test input-source lock");
    close(dir);
    if (flock(lock, LOCK_EX | LOCK_NB) == -1) {
        if (errno == EWOULDBLOCK) errx(1, "Another PaneJet UI test is using the input source. Retry when it finishes.");
        err(1, "Lock PaneJet UI test input source");
    }
    // Keep the lock file in place so all invocations lock the same inode.
    return lock;
}

static CFStringRef source_id(TISInputSourceRef source) {
    return source ? TISGetInputSourceProperty(source, kTISPropertyInputSourceID) : NULL;
}

static bool is_current(CFStringRef expected) {
    // Allow HIToolbox to process selection changes made while the test ran.
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0, false);
    TISInputSourceRef current = TISCopyCurrentKeyboardInputSource();
    CFStringRef actual = source_id(current);
    bool matches = actual && CFEqual(actual, expected);
    if (current) CFRelease(current);
    return matches;
}

static bool select_and_verify(TISInputSourceRef source, const char *operation) {
    CFStringRef expected = source_id(source);
    if (is_current(expected)) return true;

    OSStatus status = TISSelectInputSource(source);
    if (status == noErr) {
        for (int attempt = 0; attempt < 20; attempt++) {
            if (is_current(expected)) return true;
            usleep(50000);
        }
        if (is_current(expected)) return true;
    }

    char id[512] = "<unknown>";
    CFStringGetCString(expected, id, sizeof(id), kCFStringEncodingUTF8);
    warnx("Could not %s input source %s (TISSelectInputSource status %d, selection unverified).",
        operation, id, (int)status);
    return false;
}

static int run_command(char *const argv[], const sigset_t *signals) {
    // Block signals during launch so the handler always has the child group ID.
    sigset_t previous_mask;
    if (sigprocmask(SIG_BLOCK, signals, &previous_mask) == -1) {
        warn("Block signals for test launch");
        return 1;
    }
    if (interruption) {
        sigprocmask(SIG_SETMASK, &previous_mask, NULL);
        return 128 + interruption;
    }

    pid_t pid;
    posix_spawnattr_t attributes;
    int error = posix_spawnattr_init(&attributes);
    if (!error) {
        error = posix_spawnattr_setflags(&attributes,
            POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK);
        if (!error) error = posix_spawnattr_setpgroup(&attributes, 0);
        if (!error) error = posix_spawnattr_setsigdefault(&attributes, signals);
        if (!error) error = posix_spawnattr_setsigmask(&attributes, &previous_mask);
        if (!error) error = posix_spawn(&pid, argv[0], NULL, &attributes, argv, environ);
        posix_spawnattr_destroy(&attributes);
    }
    if (!error) child_group = pid;
    sigprocmask(SIG_SETMASK, &previous_mask, NULL);
    if (error) {
        warnx("Launch %s: %s", argv[0], strerror(error));
        return 1;
    }

    int status;
    pid_t finished;
    do {
        finished = waitpid(pid, &status, 0);
    } while (finished == -1 && errno == EINTR);
    child_group = 0;
    if (finished == -1) {
        warn("Wait for %s", argv[0]);
        return 1;
    }
    return WIFEXITED(status) ? WEXITSTATUS(status) : 128 + WTERMSIG(status);
}

static int with_abc(char *const argv[]) {
    require_console_session();
    sigset_t signals = handle_interruptions();
    int lock = lock_input_source();

    TISInputSourceRef original = TISCopyCurrentKeyboardInputSource();
    if (!source_id(original)) errx(1, "Could not identify the current macOS keyboard input source.");

    const void *key = kTISPropertyInputSourceID;
    const void *value = ABC_ID;
    CFDictionaryRef filter = CFDictionaryCreate(NULL, &key, &value, 1,
        &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFArrayRef sources = TISCreateInputSourceList(filter, false);
    CFRelease(filter);
    if (!sources || !CFArrayGetCount(sources)) {
        errx(1, "Apple ABC (com.apple.keylayout.ABC) is unavailable among enabled input sources. UI tests did not start.");
    }

    int status = 1;
    if (!interruption) {
        TISInputSourceRef abc = (TISInputSourceRef)CFArrayGetValueAtIndex(sources, 0);
        if (select_and_verify(abc, "select")) {
            status = run_command(argv, &signals);
        } else {
            warnx("UI tests did not start.");
        }
        // Attempt restoration even if the ABC selection changed the source
        // but could not be verified. Preserve the test process's exit status.
        select_and_verify(original, "restore the original");
    } else {
        status = 128 + interruption;
    }

    CFRelease(sources);
    CFRelease(original);
    close(lock);
    return status;
}

static void usage(void) {
    puts("Usage: panejet-ui-test [test|test-without-building] [xcodebuild options]");
    puts("       panejet-ui-test --current-input-source");
    puts("Defaults to GhosttyUITests in macos/Ghostty.xcodeproj from the checkout root.");
    puts("Use -only-testing:GhosttyUITests/Class/testMethod to select a test.");
}

static int print_current_source(void) {
    require_console_session();
    TISInputSourceRef current = TISCopyCurrentKeyboardInputSource();
    CFStringRef identifier = source_id(current);
    char id[512];
    if (!identifier || !CFStringGetCString(identifier, id, sizeof(id), kCFStringEncodingUTF8)) {
        errx(1, "Could not identify the current macOS keyboard input source.");
    }
    puts(id);
    CFRelease(current);
    return 0;
}

static bool flag(const char *option, const char *name) {
    size_t length = strlen(name);
    return !strncmp(option, name, length) && (option[length] == '\0' || option[length] == '=');
}

int main(int argc, char **argv) {
    if (argc == 2 && !strcmp(argv[1], "--help")) {
        usage();
        return 0;
    }
    if (argc == 2 && !strcmp(argv[1], "--current-input-source")) return print_current_source();

    int first = 1;
    char *action = "test";
    if (argc > 1 && (!strcmp(argv[1], "test") || !strcmp(argv[1], "test-without-building"))) {
        action = argv[first++];
    }

    bool project_set = false, xctestrun_set = false, scheme_set = false;
    bool destination_set = false, parallel_set = false, filter_set = false;
    for (int i = first; i < argc; i++) {
        const char *option = argv[i];
        project_set |= flag(option, "-project") || flag(option, "-workspace");
        xctestrun_set |= flag(option, "-xctestrun");
        scheme_set |= flag(option, "-scheme");
        destination_set |= flag(option, "-destination");
        parallel_set |= flag(option, "-parallel-testing-enabled");
        if (flag(option, "-only-testing")) {
            errx(2, "Use -only-testing:" UI_TARGET "[/Class[/method]] for local UI tests.");
        }
        if (!strncmp(option, "-only-testing:", sizeof("-only-testing:") - 1)) {
            const char *target = option + sizeof("-only-testing:") - 1;
            size_t length = sizeof(UI_TARGET) - 1;
            if (strncmp(target, UI_TARGET, length) || (target[length] && target[length] != '/')) {
                errx(2, "Only " UI_TARGET " tests can run through this command.");
            }
            filter_set = true;
        }
    }

    char *command[argc + 12];
    size_t n = 0;
    command[n++] = "/usr/bin/xcodebuild";
    if (!project_set && !xctestrun_set) {
        char *project = "macos/Ghostty.xcodeproj";
        if (access(project, F_OK) == -1) project = "Ghostty.xcodeproj";
        if (access(project, F_OK) == -1) {
            errx(2, "Run from the PaneJet checkout root or macos directory, or pass -project or -xctestrun.");
        }
        command[n++] = "-project";
        command[n++] = project;
    }
    if (!scheme_set && !xctestrun_set) {
        command[n++] = "-scheme";
        command[n++] = "Ghostty";
    }
    if (!destination_set) {
        command[n++] = "-destination";
        command[n++] = "platform=macOS";
    }
    if (!parallel_set) {
        command[n++] = "-parallel-testing-enabled";
        command[n++] = "NO";
    }
    if (!filter_set) command[n++] = "-only-testing:" UI_TARGET;
    for (int i = first; i < argc; i++) command[n++] = argv[i];
    command[n++] = action;
    command[n] = NULL;
    if (setenv("TEST_RUNNER_PANEJET_LOCAL_UI_TEST", "1", 1) == -1) {
        err(1, "Set the local UI test runner environment");
    }
    return with_abc(command);
}
